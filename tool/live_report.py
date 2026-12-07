"""يحوّل مخرجات flutter test --reporter json إلى تقرير PASS/FAIL/BLOCKED لكل اختبار.

لا يطبع أي سرّ: الأسماء والنتائج فقط.
"""
import json
import sys

path = sys.argv[1] if len(sys.argv) > 1 else 'live.json'
names, errors, results = {}, {}, []
for raw in open(path, encoding='utf-8', errors='replace'):
    line = raw.strip()
    if not line.startswith('{'):
        continue
    try:
        event = json.loads(line)
    except Exception:
        continue
    kind = event.get('type')
    if kind == 'testStart':
        test = event.get('test') or {}
        names[test.get('id')] = test.get('name', '?')
    elif kind == 'error':
        errors.setdefault(event.get('testID'), []).append(event.get('error', ''))
    elif kind == 'testDone':
        name = names.get(event.get('testID'), '?')
        if name.startswith('loading '):
            continue
        if event.get('skipped'):
            results.append((event.get('testID'), name, 'skipped'))
        else:
            results.append((event.get('testID'), name, event.get('result', 'unknown')))

labels = {'success': 'PASS', 'failure': 'FAIL', 'skipped': 'BLOCKED'}
counts = {'PASS': 0, 'FAIL': 0, 'BLOCKED': 0, 'OTHER': 0}
for tid, name, res in results:
    label = labels.get(res, 'OTHER')
    counts[label] = counts.get(label, 0) + 1
    print(f'{label}\t{name}')
    if label == 'FAIL':
        for err in errors.get(tid, [])[:1]:
            first = ' '.join(err.split())[:400]
            print(f'\t\t↳ {first}')

print(f'TOTAL\t{len(results)} PASS={counts["PASS"]} FAIL={counts["FAIL"]} BLOCKED={counts["BLOCKED"]}')
sys.exit(1 if counts['FAIL'] or counts['OTHER'] or counts['PASS'] == 0 else 0)
