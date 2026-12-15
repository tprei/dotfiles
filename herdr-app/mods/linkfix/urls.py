import glob
import json
import os
import re
import sys

TAIL_BYTES = 4 * 1024 * 1024
MAX_URLS = 2000
URL = re.compile(r"https?://[^\s\"'<>\\`]+")


def project_dir(cwd):
    return os.path.join(os.path.expanduser("~/.claude/projects"), re.sub(r"[/.]", "-", cwd))


def latest(cwd):
    files = glob.glob(os.path.join(project_dir(cwd), "*.jsonl"))
    return max(files, key=os.path.getmtime) if files else None


def strings(value):
    if isinstance(value, str):
        yield value
    elif isinstance(value, list):
        for item in value:
            yield from strings(item)
    elif isinstance(value, dict):
        for item in value.values():
            yield from strings(item)


def tail_lines(path):
    with open(path, "rb") as f:
        f.seek(0, os.SEEK_END)
        size = f.tell()
        f.seek(max(0, size - TAIL_BYTES))
        data = f.read()
    lines = data.split(b"\n")
    if size > TAIL_BYTES:
        lines = lines[1:]
    return lines


def urls(path):
    found = {}
    for raw in tail_lines(path):
        try:
            obj = json.loads(raw)
        except ValueError:
            continue
        message = obj.get("message") if isinstance(obj, dict) else None
        for text in strings(message.get("content") if isinstance(message, dict) else None):
            for url in URL.findall(text):
                found.pop(url, None)
                found[url] = True
    return list(found)[-MAX_URLS:]


def main(argv):
    if len(argv) != 3 or argv[0] != "urls":
        print(json.dumps({"error": "usage: urls <transcript path or ''> <cwd>"}))
        return
    path = argv[1] or latest(argv[2])
    if not path or not os.path.isfile(path):
        print(json.dumps({"path": None, "urls": []}))
        return
    print(json.dumps({"path": path, "urls": urls(path)}))


if __name__ == "__main__":
    main(sys.argv[1:])
