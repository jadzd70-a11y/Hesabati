"""يطبع تفاصيل فشل اختبارات Flutter من مخرجات `--reporter json` (بلا أسرار)."""
import json
import re
import sys


def main(path: str) -> int:
    msgs = []
    try:
        handle = open(path, encoding="utf-8", errors="replace")
    except OSError:
        return 0
    with handle:
        for line in handle:
            try:
                ev = json.loads(line)
            except Exception:
                continue
            if ev.get("type") == "error":
                msg = re.sub(r"\s+", " ", str(ev.get("error", "")))
                msg = re.sub(r"/home/runner/work/\S+", "<file>", msg)
                msgs.append(msg[:900])
    if msgs:
        print("### Failure detail")
        print("```")
        for m in msgs[-8:]:
            print(m)
        print("```")
    return 0


if __name__ == "__main__":
    sys.exit(main(sys.argv[1] if len(sys.argv) > 1 else "live.json"))
