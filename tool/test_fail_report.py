#!/usr/bin/env python3
"""يقرأ مخرجات `flutter test --reporter json` ويطبع ملخّص الفشل فقط.

لا يطبع أي أسرار: أسماء الاختبارات ونصوص الأخطاء فقط، وبحدّ أقصى محدود.
الاستخدام: python3 tool/test_fail_report.py test.json
"""
import json
import sys

MAX_CHARS = 3000


def main() -> int:
    path = sys.argv[1] if len(sys.argv) > 1 else ''
    names: dict[int, str] = {}
    errors: list[str] = []
    prints: list[str] = []
    failed: list[str] = []
    passed = 0
    total_failure = False

    try:
        handle = open(path, 'r', encoding='utf-8', errors='replace')
    except OSError as exc:
        print(f'cannot read report: {exc}')
        return 0

    with handle:
        for raw in handle:
            line = raw.strip()
            if not line.startswith('{'):
                continue
            try:
                event = json.loads(line)
            except ValueError:
                continue
            kind = event.get('type')
            if kind == 'testStart':
                test = event.get('test') or {}
                if not test.get('name', '').startswith('loading '):
                    names[test.get('id')] = test.get('name', '?')
            elif kind == 'error':
                test_id = event.get('testID')
                name = names.get(test_id, f'#{test_id}')
                errors.append(f'FAIL {name}\n  {event.get("error", "").strip()}')
            elif kind == 'print':
                message = (event.get('message') or '').rstrip()
                if message:
                    prints.append(message)
            elif kind == 'testDone':
                test_id = event.get('testID')
                result = event.get('result')
                if event.get('hidden'):
                    continue
                if result == 'success':
                    passed += 1
                elif result in ('failure', 'error'):
                    failed.append(names.get(test_id, f'#{test_id}'))
            elif kind == 'done':
                total_failure = not event.get('success', True)

    out = []
    for block in errors:
        out.append(block)
    unique_failed = [n for n in dict.fromkeys(failed)]
    if unique_failed:
        out.append('FAILED TESTS:')
        out.extend(f'  - {n}' for n in unique_failed)
    if prints and total_failure:
        out.append('OUTPUT (tail):')
        out.extend(prints[-60:])
    out.append(f'SUMMARY: passed={passed} failed={len(unique_failed)} '
               f'suite_success={not total_failure}')
    text = '\n'.join(out)
    print(text[:MAX_CHARS])
    return 0


if __name__ == '__main__':
    raise SystemExit(main())
