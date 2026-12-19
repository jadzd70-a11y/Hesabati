#!/usr/bin/env python3
"""يبني/يفحص ملف Digital Asset Links لتطبيق حساباتي (بلا أي تعديل خارجي).

الخلفية: النطاق `jadzd70-a11y.github.io` يُخدَم من مستودع مستقل
(`jadzd70-a11y/jadzd70-a11y.github.io`)،而这个 الملف هنا هو **نسخة التحضير**
فقط. الأداة لا تنشر شيئاً: تُخرج المحتوى النهائي أو تكتب الملفات المحلية.

الاستخدام:
    # 1) عرض الناتج فقط (بلا كتابة) — للمراجعة قبل الموافقة
    python3 tools/make_assetlinks.py --fingerprint "AA:BB:...:FF"

    # 2) الكتابة في النسخة المحلية + تحديث حزمة الـZIP
    python3 tools/make_assetlinks.py --fingerprint "AA:BB:...:FF" --write

    # 3) فحص الملفين المحليين (تطابق + صيغة بصمات)
    python3 tools/make_assetlinks.py --check

قواعد ثابتة:
  * القناة الرسمية `ma.hesabati.app` تُضاف **ولا تُحذف** قناة المعاينة
    (`ma.hesabati.preview`) — النسخة المثبتة على الهاتف ما زالت تعمل بروابطها.
  * البصمة تُشتق من شهادة مفتاح Release الحقيقي فقط؛ لا تُخترع ولا تُوضع قيمة
    مؤقتة، وإلا صار النطاق غير موثّق (Verified App Link) بلا أي تحذير.
"""

from __future__ import annotations

import argparse
import json
import re
import sys
import zipfile
from pathlib import Path

REPO_ROOT = Path(__file__).resolve().parent.parent
STAGING = REPO_ROOT / "docs" / "applinks" / "assetlinks.json"
SITE = REPO_ROOT / "docs" / "applinks" / "site" / ".well-known" / "assetlinks.json"
NOJEKYLL = REPO_ROOT / "docs" / "applinks" / "site" / ".nojekyll"
ZIP_PATH = REPO_ROOT / "docs" / "applinks" / "hesabati-applinks.zip"

RELATION = "delegate_permission/common.handle_all_urls"
DEFAULT_PACKAGE = "ma.hesabati.app"
PREVIEW_PACKAGE = "ma.hesabati.preview"

FINGERPRINT_RE = re.compile(r"^([0-9A-F]{2}:){31}[0-9A-F]{2}$")


def normalize_fingerprint(raw: str) -> str:
    """يقبل `AA:BB:..` أو `aabb..` أو `AA-BB-..` ويُعيد الصيغة القانونية."""
    hexonly = re.sub(r"[^0-9A-Fa-f]", "", raw or "").upper()
    if len(hexonly) != 64:
        raise SystemExit(
            f"::error::البصمة يجب أن تكون 32 بايت (64 خانة ست عشرية)، الطول الحالي {len(hexonly)}."
        )
    colon = ":".join(hexonly[i : i + 2] for i in range(0, 64, 2))
    if not FINGERPRINT_RE.match(colon):
        raise SystemExit("::error::صيغة البصمة غير صحيحة.")
    return colon


def load_entries(path: Path) -> list[dict]:
    if not path.exists():
        return []
    try:
        data = json.loads(path.read_text(encoding="utf-8"))
    except json.JSONDecodeError as exc:
        raise SystemExit(f"::error::{path} ليس JSON صالحاً: {exc}") from exc
    if not isinstance(data, list):
        raise SystemExit(f"::error::{path} يجب أن يكون قائمة.")
    return [e for e in data if isinstance(e, dict)]


def upsert(entries: list[dict], package: str, fingerprint: str) -> list[dict]:
    """يضيف الحزمة أو يحدّث بصمتها، ويحافظ على ترتيب الموجود وبقاء المعاينة."""
    out: list[dict] = []
    replaced = False
    for entry in entries:
        target = entry.get("target") if isinstance(entry.get("target"), dict) else {}
        if target.get("package_name") == package:
            if not replaced:
                entry = {
                    "relation": [RELATION],
                    "target": {
                        "namespace": "android_app",
                        "package_name": package,
                        "sha256_cert_fingerprints": [fingerprint],
                    },
                }
                replaced = True
                out.append(entry)
            continue
        out.append(entry)
    if not replaced:
        out.append(
            {
                "relation": [RELATION],
                "target": {
                    "namespace": "android_app",
                    "package_name": package,
                    "sha256_cert_fingerprints": [fingerprint],
                },
            }
        )
    return out


def validate(entries: list[dict]) -> list[str]:
    problems: list[str] = []
    packages = []
    for entry in entries:
        target = entry.get("target") or {}
        package = target.get("package_name")
        packages.append(package)
        if target.get("namespace") != "android_app":
            problems.append(f"{package}: namespace ليس android_app")
        if RELATION not in (entry.get("relation") or []):
            problems.append(f"{package}: العلاقة المطلوبة ناقصة")
        fps = target.get("sha256_cert_fingerprints") or []
        if not fps:
            problems.append(f"{package}: لا بصمات")
        for fp in fps:
            if not FINGERPRINT_RE.match(str(fp).upper()):
                problems.append(f"{package}: بصمة بصيغة غير صحيحة: {fp}")
    if PREVIEW_PACKAGE not in packages:
        problems.append(f"{PREVIEW_PACKAGE}: يجب أن تبقى (النسخة المثبتة على الهاتف)")
    if len(set(packages)) != len(packages):
        problems.append("حزمة مكرّرة")
    return problems


def build_zip(entries: list[dict]) -> None:
    """يُعيد بناء حزمة الرفع اليدوي — ملفان فقط: assetlinks.json و .nojekyll."""
    payload = (json.dumps(entries, ensure_ascii=False, indent=2) + "\n").encode("utf-8")
    root = "jadzd70-a11y.github.io/"
    with zipfile.ZipFile(ZIP_PATH, "w", zipfile.ZIP_DEFLATED) as zf:
        for name, data in (
            (root + ".well-known/assetlinks.json", payload),
            (root + ".nojekyll", b"\n"),
        ):
            info = zipfile.ZipInfo(name, date_time=(2026, 1, 1, 0, 0, 0))
            info.compress_type = zipfile.ZIP_DEFLATED
            info.external_attr = 0o644 << 16
            zf.writestr(info, data)


def main(argv: list[str]) -> int:
    parser = argparse.ArgumentParser(
        description="يبني/يفحص assetlinks.json لقناتي ma.hesabati.app و ma.hesabati.preview",
        formatter_class=argparse.RawDescriptionHelpFormatter,
    )
    parser.add_argument("--fingerprint", help="بصمة شهادة مفتاح Release الرسمي (SHA-256)")
    parser.add_argument("--package", default=DEFAULT_PACKAGE, help="الحزمة (افتراضي ma.hesabati.app)")
    parser.add_argument("--write", action="store_true", help="اكتب الملفات المحلية + الـZIP")
    parser.add_argument("--check", action="store_true", help="افحص الملفين المحليين فقط")
    args = parser.parse_args(argv)

    if args.check:
        staging = load_entries(STAGING)
        site = load_entries(SITE)
        problems = validate(staging)
        if staging != site or STAGING.read_text(encoding="utf-8") != SITE.read_text(encoding="utf-8"):
            problems.append("النسختان docs/applinks/assetlinks.json و site/... غير متطابقتين")
        if not ZIP_PATH.exists():
            problems.append("حزمة docs/applinks/hesabati-applinks.zip مفقودة")
        for problem in problems:
            print(f"::error::{problem}")
        if problems:
            return 1
        print(f"assetlinks سليمة ({len(staging)} حزمة).")
        return 0

    if not args.fingerprint:
        parser.error("--fingerprint مطلوب (أو استخدم --check)")

    fingerprint = normalize_fingerprint(args.fingerprint)
    entries = upsert(load_entries(STAGING), args.package, fingerprint)

    problems = validate(entries)
    if problems:
        for problem in problems:
            print(f"::error::{problem}")
        return 1

    rendered = json.dumps(entries, ensure_ascii=False, indent=2) + "\n"
    if not args.write:
        print(rendered, end="")
        print("--- لم تُكتب أي ملفات (أضف --write للكتابة المحلية) ---", file=sys.stderr)
        return 0

    STAGING.write_text(rendered, encoding="utf-8")
    SITE.parent.mkdir(parents=True, exist_ok=True)
    SITE.write_text(rendered, encoding="utf-8")
    NOJEKYLL.write_text("\n", encoding="utf-8")
    build_zip(entries)
    print(f"كُتبت: {STAGING.relative_to(REPO_ROOT)}")
    print(f"كُتبت: {SITE.relative_to(REPO_ROOT)}")
    print(f"أُعيد بناء: {ZIP_PATH.relative_to(REPO_ROOT)}")
    print("لم يُنشر أي شيء على الشبكة.")
    return 0


if __name__ == "__main__":
    raise SystemExit(main(sys.argv[1:]))
