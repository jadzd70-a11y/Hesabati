#!/usr/bin/env python3
# -*- coding: utf-8 -*-
"""فحص محلي لنسخة Hesabati المشفّرة (.hsbenc) — بلا شبكة، بلا pip، بلا كتابة ملفات.

الاستخدام:
    python3 verify_hsbenc_backup.py "path/to/backup.hsbenc"
    python3 verify_hsbenc_backup.py "path/to/backup.hsbenc" --json

- يطلب كلمة المرور عبر getpass (لا تظهر على الشاشة، ولا تُحفظ، ولا تُطبع).
- يفكّ التشفير في الذاكرة فقط (ChaCha20-Poly1305 + PBKDF2-SHA256) ويفتح القاعدة
  في الذاكرة (Python 3.11+). في 3.10 وأقدم: ملف مؤقت يُحذف فوراً بعد الفحص.
- يطبع: الترويسة، SHA-256، نتيجة السلامة، عدد السجلات، والأرصدة المحسوبة.
- لا يعدّل أي شيء، ولا يتصل بأي شبكة، ولا يكتب أي ملف دائم.

الصيغة (من lib/data/backup_crypto.dart):
    magic "HSBTENC1" (8) | ver 0x01 (1) | iter uint32 BE (4) | salt (16) | nonce (12)
    body = ciphertext || tag(16)   ChaCha20-Poly1305, AAD = الترويسة كاملة
    key  = PBKDF2-HMAC-SHA256(UTF8(password), salt, iter) -> 32 bytes
"""

import hashlib
import hmac
import json
import os
import sqlite3
import struct
import sys
import tempfile
from getpass import getpass

MAGIC = b"HSBTENC1"
VERSION = 1
SALT_LEN = 16
NONCE_LEN = 12
TAG_LEN = 16
KEY_LEN = 32
HEADER_LEN = len(MAGIC) + 1 + 4 + SALT_LEN + NONCE_LEN  # 41

LEDGER_TABLES = [
    "shop_days", "shop_expenses", "shop_goods",
    "home_income", "home_expenses", "home_purchases", "home_goods",
    "transfers", "openings", "meta", "audit_log",
]

# --------------------------------------------------------------------------
# ChaCha20 (RFC 8439) + Poly1305 (RFC 8439) — تنفيذ قياسي بلا أي مكتبة خارجية
# --------------------------------------------------------------------------
_M32 = 0xFFFFFFFF


def _rotl(v, c):
    return ((v << c) & _M32) | (v >> (32 - c))


def _quarter(s, a, b, c, d):
    s[a] = (s[a] + s[b]) & _M32
    s[d] = _rotl(s[d] ^ s[a], 16)
    s[c] = (s[c] + s[d]) & _M32
    s[b] = _rotl(s[b] ^ s[c], 12)
    s[a] = (s[a] + s[b]) & _M32
    s[d] = _rotl(s[d] ^ s[a], 8)
    s[c] = (s[c] + s[d]) & _M32
    s[b] = _rotl(s[b] ^ s[c], 7)


def _chacha_block(key, counter, nonce):
    state = list(struct.unpack("<4I", b"expand 32-byte k"))
    state += list(struct.unpack("<8I", key))
    state.append(counter & _M32)
    state += list(struct.unpack("<3I", nonce))
    working = list(state)
    for _ in range(10):
        _quarter(working, 0, 4, 8, 12)
        _quarter(working, 1, 5, 9, 13)
        _quarter(working, 2, 6, 10, 14)
        _quarter(working, 3, 7, 11, 15)
        _quarter(working, 0, 5, 10, 15)
        _quarter(working, 1, 6, 11, 12)
        _quarter(working, 2, 7, 8, 13)
        _quarter(working, 3, 4, 9, 14)
    out = [(working[i] + state[i]) & _M32 for i in range(16)]
    return struct.pack("<16I", *out)


def _chacha20_xor(key, nonce, counter, data):
    out = bytearray(len(data))
    for offset in range(0, len(data), 64):
        stream = _chacha_block(key, counter, nonce)
        chunk = data[offset:offset + 64]
        for i, byte in enumerate(chunk):
            out[offset + i] = byte ^ stream[i]
        counter = (counter + 1) & _M32
    return bytes(out)


def _poly1305_tag(one_time_key, message):
    """Poly1305 (RFC 8439 §2.5) — الوسم على الرسالة كما هي."""
    r = int.from_bytes(one_time_key[:16], "little") & 0x0FFFFFFC0FFFFFFC0FFFFFFC0FFFFFFF
    s = int.from_bytes(one_time_key[16:32], "little")
    p = (1 << 130) - 5
    acc = 0
    for i in range(0, len(message), 16):
        block = message[i:i + 16]
        value = int.from_bytes(block, "little") + (1 << (8 * len(block)))
        acc = ((acc + value) * r) % p
    return ((acc + s) & ((1 << 128) - 1)).to_bytes(16, "little")


def aead_open(key, nonce, sealed, aad):
    """يفكّ ChaCha20-Poly1305 ويعيد None إذا كان الوسم غير صالح."""
    if len(sealed) < TAG_LEN:
        return None
    ciphertext, tag = sealed[:-TAG_LEN], sealed[-TAG_LEN:]
    one_time_key = _chacha_block(key, 0, nonce)[:32]

    def pad16(data):
        return data + b"\x00" * ((16 - len(data) % 16) % 16)

    mac_data = (
        pad16(aad)
        + pad16(ciphertext)
        + len(aad).to_bytes(8, "little")
        + len(ciphertext).to_bytes(8, "little")
    )
    expected = _poly1305_tag(one_time_key, mac_data)
    if not hmac.compare_digest(tag, expected):
        return None
    return _chacha20_xor(key, nonce, 1, ciphertext)


# --------------------------------------------------------------------------
# قراءة الملف وفكّه
# --------------------------------------------------------------------------
def parse_header(blob):
    if len(blob) < HEADER_LEN + TAG_LEN:
        raise ValueError("الملف أقصر من أن يكون نسخة مشفّرة صالحة")
    if blob[:8] != MAGIC:
        raise ValueError("هذا الملف ليس نسخة احتياطية مشفّرة (الترويسة HSBTENC1 غير موجودة)")
    ver = blob[8]
    if ver != VERSION:
        raise ValueError(f"إصدار تشفير غير معروف: {ver}")
    iterations = struct.unpack(">I", blob[9:13])[0]
    if iterations < 1000:
        raise ValueError(f"معامل تكرار غير صالح: {iterations}")
    salt = blob[13:13 + SALT_LEN]
    off = 13 + SALT_LEN
    nonce = blob[off:off + NONCE_LEN]
    off += NONCE_LEN
    return {
        "version": ver,
        "iterations": iterations,
        "salt": salt,
        "nonce": nonce,
        "aad": blob[:off],
        "body": blob[off:],
    }


def decrypt(header, password):
    key = hashlib.pbkdf2_hmac(
        "sha256", password.encode("utf-8"), header["salt"], header["iterations"], KEY_LEN
    )
    return aead_open(key, header["nonce"], header["body"], header["aad"])


# --------------------------------------------------------------------------
# فحص قاعدة SQLite
# --------------------------------------------------------------------------
def open_sqlite(plain):
    """يفتح بايتات القاعدة في الذاكرة إن أمكن (3.11+)، وإلا بملف مؤقت يُحذف فوراً."""
    if hasattr(sqlite3.Connection, "deserialize"):
        conn = sqlite3.connect(":memory:")
        conn.deserialize(plain)
        return conn, None
    tmpdir = tempfile.mkdtemp(prefix="hesabati_verify_")
    path = os.path.join(tmpdir, "check.db")
    fd = os.open(path, os.O_WRONLY | os.O_CREAT | os.O_EXCL, 0o600)
    with os.fdopen(fd, "wb") as handle:
        handle.write(plain)
    conn = sqlite3.connect(path)
    return conn, (path, tmpdir)


def close_sqlite(conn, temp):
    try:
        conn.close()
    finally:
        if temp is not None:
            path, tmpdir = temp
            for suffix in ("", "-wal", "-shm", "-journal"):
                try:
                    os.unlink(path + suffix)
                except OSError:
                    pass
            try:
                os.rmdir(tmpdir)
            except OSError:
                pass


def _one(conn, sql, args=()):
    row = conn.execute(sql, args).fetchone()
    return row[0] if row else None


def inspect(conn):
    report = {"tables": {}, "missing_tables": []}
    names = [r[0] for r in conn.execute(
        "SELECT name FROM sqlite_master WHERE type='table' AND name NOT LIKE 'sqlite_%' ORDER BY name"
    )]
    report["all_tables"] = names
    report["missing_tables"] = [t for t in LEDGER_TABLES if t not in names]
    report["user_version"] = _one(conn, "PRAGMA user_version")
    report["integrity_check"] = _one(conn, "PRAGMA integrity_check")
    report["quick_check"] = _one(conn, "PRAGMA quick_check")

    for table in names:
        try:
            report["tables"][table] = _one(conn, f'SELECT COUNT(*) FROM "{table}"')
        except sqlite3.DatabaseError:
            report["tables"][table] = None

    def table_exists(name):
        return name in names

    def total(table, where="", args=()):
        if not table_exists(table):
            return 0.0
        sql = f'SELECT COALESCE(SUM(amount), 0) FROM "{table}"'
        if where:
            sql += f" WHERE {where}"
        return float(_one(conn, sql, args) or 0)

    def transfers_total(kinds):
        if not table_exists("transfers"):
            return 0.0
        marks = ",".join("?" for _ in kinds)
        return float(_one(
            conn,
            f"SELECT COALESCE(SUM(amount), 0) FROM transfers WHERE kind IN ({marks})",
            tuple(kinds),
        ) or 0)

    def opening(box):
        if not table_exists("openings"):
            return 0.0
        value = _one(conn, "SELECT amount FROM openings WHERE box = ? LIMIT 1", (box,))
        return float(value or 0)

    report["openings"] = {
        box: opening(box) for box in ("shop", "home", "bank", "savings")
    }

    if table_exists("transfers"):
        report["transfers_by_kind"] = {
            kind: {"count": count, "sum": amount}
            for kind, count, amount in conn.execute(
                "SELECT kind, COUNT(*), COALESCE(SUM(amount), 0) FROM transfers GROUP BY kind ORDER BY kind"
            )
        }
    else:
        report["transfers_by_kind"] = {}

    # أرصدة بنفس معادلات lib/data/ledger_repository.dart
    report["balances"] = {
        "home": opening("home")
        + transfers_total(["shop_to_home"])
        + total("home_income")
        - total("home_expenses")
        - total("home_purchases")
        - total("home_goods")
        - transfers_total(["home_to_bank"])
        + transfers_total(["bank_to_home"])
        - transfers_total(["home_to_savings"])
        + transfers_total(["savings_to_home"]),
        "bank": opening("bank")
        + transfers_total(["home_to_bank"])
        - transfers_total(["bank_to_home", "bank_to_goods", "bank_to_expenses"])
        + transfers_total(["pending_settle"]),
        "savings": opening("savings")
        + transfers_total(["home_to_savings"])
        - transfers_total(["savings_to_home"]),
        "pending": transfers_total(["pending_in"]) - transfers_total(["pending_settle"]),
    }

    # المحل: آخر يوم مسجّل (نفس shopBalance)
    if table_exists("shop_days"):
        row = conn.execute(
            "SELECT date, lacis, worker, daily_profit FROM shop_days ORDER BY date DESC LIMIT 1"
        ).fetchone()
        if row:
            date, lacis, worker, cash = row
            report["shop_latest_day"] = {
                "date": date,
                "lacis": float(lacis or 0),
                "worker": float(worker or 0),
                "cash_today": float(cash or 0),
                "expenses": total("shop_expenses", "date = ?", (date,)),
                "goods": total("shop_goods", "date = ?", (date,)),
            }
        else:
            report["shop_latest_day"] = None
        report["shop_days_count"] = _one(conn, "SELECT COUNT(*) FROM shop_days")
        report["last_dates"] = [
            r[0] for r in conn.execute("SELECT date FROM shop_days ORDER BY date DESC LIMIT 5")
        ]
    else:
        report["shop_latest_day"] = None
    return report


# --------------------------------------------------------------------------
def main(argv):
    if len(argv) < 2:
        print("الاستخدام: python3 verify_hsbenc_backup.py <backup.hsbenc> [--json]")
        return 2
    path = argv[1]
    as_json = "--json" in argv[2:]

    def say(*args):
        if not as_json:
            print(*args)

    if not os.path.isfile(path):
        print(f"لا يوجد ملف بهذا المسار: {path}")
        return 2

    with open(path, "rb") as handle:
        blob = handle.read()

    say("== الملف ==")
    say(f"الاسم   : {os.path.basename(path)}")
    say(f"الحجم   : {len(blob):,} بايت")
    say(f"SHA-256 : {hashlib.sha256(blob).hexdigest()}")
    say(f"أول 8 بايت: {blob[:8]!r}")

    try:
        header = parse_header(blob)
    except ValueError as exc:
        print(f"\nفشل: {exc}", file=sys.stderr)
        return 1

    say("\n== الترويسة ==")
    say(f"الإصدار        : {header['version']}")
    say(f"تكرارات PBKDF2 : {header['iterations']:,}")
    say(f"salt           : {len(header['salt'])} بايت")
    say(f"nonce          : {len(header['nonce'])} بايت")
    say(f"طول الحمولة    : {len(header['body']):,} بايت (منها {TAG_LEN} وسم)")

    password = getpass("كلمة مرور النسخة (لن تظهر ولن تُحفظ): ")
    if not password:
        print("لم تُدخل كلمة مرور.")
        return 2

    plain = decrypt(header, password)
    if plain is None:
        print("\nالنتيجة: كلمة المرور غير صحيحة أو الملف تالف — لم يُغيَّر شيء.", file=sys.stderr)
        return 1

    say("\n== بعد الفكّ ==")
    say(f"الحجم الصريح   : {len(plain):,} بايت")
    say(f"أول 16 بايت    : {plain[:16]!r}")
    if plain[:16] != b"SQLite format 3\x00":
        say("تنبيه: المحتوى المفكوك ليس قاعدة SQLite (قد تكون نسخة JSON).")
        if plain[:1] == b"{":
            try:
                data = json.loads(plain.decode("utf-8"))
                say(f"نسخة JSON: app={data.get('app')} · جداول={len(data.get('tables') or {})}")
            except Exception:
                pass
        return 0

    conn, temp = open_sqlite(plain)
    try:
        report = inspect(conn)
    finally:
        close_sqlite(conn, temp)

    if as_json:
        print(json.dumps(report, ensure_ascii=False, indent=2))
        return 0

    say("\n== سلامة القاعدة ==")
    say(f"integrity_check : {report['integrity_check']}")
    say(f"quick_check     : {report['quick_check']}")
    say(f"user_version    : {report['user_version']}")
    if report["missing_tables"]:
        say(f"جداول ناقصة     : {', '.join(report['missing_tables'])}")
    else:
        say("الجداول         : كل جداول الدفتر موجودة")

    say("\n== عدد السجلات ==")
    for name, count in report["tables"].items():
        say(f"{name:<16}: {count}")

    say("\n== الافتتاحيات ==")
    for box, amount in report["openings"].items():
        say(f"{box:<8}: {amount:,.2f}")

    say("\n== التحويلات حسب النوع ==")
    for kind, info in report["transfers_by_kind"].items():
        say(f"{kind:<16}: عدد {info['count']:>4} · مجموع {info['sum']:,.2f}")

    say("\n== الأرصدة المحسوبة ==")
    for box, amount in report["balances"].items():
        say(f"{box:<8}: {amount:,.2f}")

    day = report.get("shop_latest_day")
    if day:
        say("\n== آخر يوم في المحل ==")
        say(f"التاريخ   : {day['date']}")
        say(f"لاكيس     : {day['lacis']:,.2f}")
        say(f"العامل    : {day['worker']:,.2f}")
        say(f"الكاش     : {day['cash_today']:,.2f}")
        say(f"مصاريف    : {day['expenses']:,.2f}")
        say(f"سلع       : {day['goods']:,.2f}")
    say("\nملاحظة: هذه الأرقام محسوبة من قاعدة النسخة نفسها، وقارنها بشاشة التطبيق.")
    return 0


if __name__ == "__main__":
    sys.exit(main(sys.argv))
