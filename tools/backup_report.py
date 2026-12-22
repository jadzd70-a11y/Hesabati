#!/usr/bin/env python3
# -*- coding: utf-8 -*-
"""تقرير أعداد وبصمات للنسخ الاحتياطية — بلا مبالغ، بلا شبكة، بلا كتابة ملفات.

الغرض: مقارنة نسخة احتياطية بالوضع الحالي **بأعداد السجلات وبصمات غير قابلة
للعكس**، دون إخراج أي مبلغ أو ملاحظة أو نص مالي في التقرير القابل للمشاركة.

الاستخدام:
    # تقرير من ملف نسخة (مشفّر .hsbenc أو صريح .db/.json)
    python3 backup_report.py report --file "backup.hsbenc"            # يطبع تقريراً مقروءاً
    python3 backup_report.py report --file "backup.hsbenc" --json     # JSON قابل للنسخ

    # مقارنة تقريرين
    python3 backup_report.py compare current.json backup.json

ما يحتويه التقرير لكل جدول من جداول الدفتر الـ11:
    count        عدد السجلات
    rows_sha256  بصمة SHA-256 لكل الصفوف (مرتّبة) بعد **إخفاء** الأعمدة المالية
    money_sha256 بصمة SHA-256 لمجموع(مبالغ) الجدول مرتّبة — تُكشف أي تغيير مالي
                 دون إظهار أي رقم
    + salt عشوائي لكل تقرير يُطبع داخله، لأن البصمات تُحسب به.
      (الإخفاء بقيمة ثابتة يجعل البصمة قابلة للمقارنة، والملح يمنع التخمين المسبق.)

لا يقرأ أي مفتاح أو كلمة مرور من الملفات، ولا يطبع كلمة المرور، ولا يكتب شيئاً
على القرص. فكّ التشفير يستخدم نفس كود `verify_hsbenc_backup.py`.
"""

import hashlib
import json
import os
import secrets
import sqlite3
import sys

from verify_hsbenc_backup import (  # نفس المجلد
    LEDGER_TABLES,
    close_sqlite,
    decrypt,
    open_sqlite,
    parse_header,
)

MONEY_COLUMNS = {"amount", "lacis", "worker", "daily_profit"}


# --------------------------------------------------------------------------
def _sha(text):
    return hashlib.sha256(text.encode("utf-8")).hexdigest()


def _canonical(value):
    if value is None:
        return "∅"
    if isinstance(value, float):
        return f"{value:.6f}".rstrip("0").rstrip(".")
    return str(value)


def _table_report(salt, table, rows):
    """يحسب count + بصمة الصفوف (بلا مبالغ) + بصمة المبالغ لجدول واحد."""
    masked_lines = []
    money_lines = []
    for row in rows:
        parts = []
        for column in sorted(row.keys()):
            if column in MONEY_COLUMNS:
                parts.append(f"{column}=*")
                money_lines.append(_canonical(row[column]))
            else:
                parts.append(f"{column}={_canonical(row[column])}")
        masked_lines.append("|".join(parts))
    masked_lines.sort()
    money_lines.sort()
    return {
        "count": len(rows),
        "rows_sha256": _sha(salt + "|rows|" + table + "|" + "\n".join(masked_lines)),
        "money_sha256": _sha(salt + "|money|" + table + "|" + "\n".join(money_lines)),
    }


def _rows_from_sqlite(conn):
    existing = {
        r[0]
        for r in conn.execute(
            "SELECT name FROM sqlite_master WHERE type='table'"
        )
    }
    tables = {}
    for table in LEDGER_TABLES:
        if table not in existing:
            tables[table] = []
            continue
        cursor = conn.execute(f'SELECT * FROM "{table}"')
        columns = [d[0] for d in cursor.description]
        tables[table] = [dict(zip(columns, row)) for row in cursor.fetchall()]
    return tables


def _rows_from_json(payload):
    tables = payload.get("tables") if isinstance(payload, dict) else None
    if not isinstance(tables, dict):
        raise ValueError("ملف JSON لا يحتوي كائن tables")
    out = {}
    for table in LEDGER_TABLES:
        rows = tables.get(table)
        out[table] = rows if isinstance(rows, list) else []
    return out


def build_report(path, password_override=None, salt_override=None):
    with open(path, "rb") as handle:
        blob = handle.read()

    source = "plain"
    if blob[:8] == b"HSBTENC1":
        header = parse_header(blob)
        password = password_override
        if password is None:
            from getpass import getpass

            password = getpass("كلمة مرور النسخة (لن تظهر ولن تُحفظ): ")
        plain = decrypt(header, password)
        if plain is None:
            raise ValueError("كلمة المرور غير صحيحة أو الملف تالف")
        source = "hsbenc"
    else:
        plain = blob

    salt = salt_override or secrets.token_hex(16)
    report = {
        "file": os.path.basename(path),
        "file_sha256": hashlib.sha256(blob).hexdigest(),
        "file_size": len(blob),
        "encrypted": source == "hsbenc",
        "salt": salt,
        "kind": None,
        "tables": {},
    }

    if plain[:16] == b"SQLite format 3\x00":
        report["kind"] = "sqlite"
        conn, temp = open_sqlite(plain)
        try:
            tables = _rows_from_sqlite(conn)
        finally:
            close_sqlite(conn, temp)
    elif plain.lstrip()[:1] == b"{":
        report["kind"] = "json"
        payload = json.loads(plain.decode("utf-8"))
        report["app"] = payload.get("app")
        report["exported_at"] = payload.get("exportedAt")
        tables = _rows_from_json(payload)
    else:
        raise ValueError("المحتوى ليس SQLite ولا JSON معروفاً")

    for table in LEDGER_TABLES:
        report["tables"][table] = _table_report(salt, table, tables[table])

    report["total_rows"] = sum(v["count"] for v in report["tables"].values())
    return report


# --------------------------------------------------------------------------
def _print_human(report):
    print("== تقرير أعداد وبصمات (بلا مبالغ) ==")
    print(f"الملف     : {report['file']}")
    print(f"الحجم     : {report['file_size']:,} بايت")
    print(f"SHA-256   : {report['file_sha256']}")
    print(f"النوع     : {report['kind']} · مشفّر: {'نعم' if report['encrypted'] else 'لا'}")
    print(f"الملح     : {report['salt']}")
    print()
    print(f"{'الجدول':<16}{'عدد':>6}  {'بصمة الصفوف':<18}{'بصمة المبالغ':<18}")
    for table in LEDGER_TABLES:
        entry = report["tables"][table]
        print(
            f"{table:<16}{entry['count']:>6}  "
            f"{entry['rows_sha256'][:16]:<18}{entry['money_sha256'][:16]:<18}"
        )
    print(f"\nالمجموع: {report['total_rows']} سجلاً")
    print("\nملاحظة: البصمات تُحسب بملح هذا التقرير. لمقارنة تقريرين مولّدين")
    print("        في وقتين مختلفين، ولّد الثاني بـ: --salt-from <تقرير المرجع>")


def compare(current_path, reference_path):
    with open(current_path, encoding="utf-8") as handle:
        current = json.load(handle)
    with open(reference_path, encoding="utf-8") as handle:
        reference = json.load(handle)

    if not isinstance(current.get("tables"), dict) or not isinstance(
        reference.get("tables"), dict
    ):
        raise ValueError("أحد الملفين ليس تقريراً صادراً عن هذا السكربت")

    print("== مقارنة تقريرين ==")
    print(f"المرجع : {reference.get('file', '(بلا اسم)')} ({reference.get('kind', '?')})")
    print(f"الحالي : {current.get('file', '(بلا اسم)')} ({current.get('kind', '?')})")
    same_salt = current.get("salt") == reference.get("salt")
    print(f"نفس الملح: {'نعم' if same_salt else 'لا — البصمات غير قابلة للمقارنة، الأعداد فقط'}")
    print()

    diffs = []
    rows = []
    for table in LEDGER_TABLES:
        cur = current["tables"].get(table, {})
        ref = reference["tables"].get(table, {})
        dc = cur.get("count", 0) - ref.get("count", 0)
        rows_match = same_salt and cur.get("rows_sha256") == ref.get("rows_sha256")
        money_match = same_salt and cur.get("money_sha256") == ref.get("money_sha256")
        rows.append((table, ref.get("count", 0), cur.get("count", 0), dc, rows_match, money_match))
        if dc != 0:
            diffs.append(f"{table}: {dc:+d}")

    print(f"{'الجدول':<16}{'المرجع':>8}{'الآن':>8}{'الفرق':>8}  {'الصفوف':<8}{'المبالغ':<8}")
    for table, ref_count, cur_count, dc, rows_match, money_match in rows:
        flag = "=" if rows_match else "≠"
        money = "=" if money_match else "≠"
        print(f"{table:<16}{ref_count:>8}{cur_count:>8}{dc:>+8}  {flag:<8}{money:<8}")

    print()
    if diffs:
        print("فروق الأعداد: " + " · ".join(diffs))
    else:
        print("لا فروق في الأعداد.")

    expected = {"audit_log": 1}
    unexpected = [
        item
        for item in diffs
        if item.split(":")[0] not in expected
    ]
    if "audit_log" in [d.split(":")[0] for d in diffs]:
        print("audit_log +1 متوقع: سطر حدث الاسترجاع يُضاف بعد الاستبدال.")
    if unexpected:
        print("⚠️ فروق تحتاج تفسيراً: " + " · ".join(unexpected))
    return 0 if not unexpected else 1


def main(argv):
    if len(argv) < 2:
        print(__doc__)
        return 2
    command = argv[1]
    if command == "report":
        if "--file" not in argv:
            print("الاستخدام: backup_report.py report --file <path> [--json]")
            return 2
        path = argv[argv.index("--file") + 1]
        salt_override = None
        if "--salt" in argv:
            salt_override = argv[argv.index("--salt") + 1]
        if "--salt-from" in argv:
            with open(argv[argv.index("--salt-from") + 1], encoding="utf-8") as handle:
                salt_override = json.load(handle)["salt"]
        report = build_report(path, salt_override=salt_override)
        if "--json" in argv:
            print(json.dumps(report, ensure_ascii=False, indent=2))
        else:
            _print_human(report)
        return 0
    if command == "compare":
        if len(argv) < 4:
            print("الاستخدام: backup_report.py compare current.json reference.json")
            return 2
        return compare(argv[2], argv[3])
    print(__doc__)
    return 2


if __name__ == "__main__":
    try:
        sys.exit(main(sys.argv))
    except (ValueError, OSError) as error:
        print(f"خطأ: {error}", file=sys.stderr)
        sys.exit(1)
