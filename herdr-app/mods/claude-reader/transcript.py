import glob
import json
import os
import re
import sys

MAX_TEXT = 200_000
MAX_SUMMARY = 160
SUMMARY_KEYS = ("description", "command", "file_path", "path", "pattern", "query", "url", "skill", "prompt", "notebook_path")
COMMAND_NAME = re.compile(r"<command-name>(.*?)</command-name>", re.S)
COMMAND_ARGS = re.compile(r"<command-args>(.*?)</command-args>", re.S)
LOCAL_STDOUT = re.compile(r"<local-command-stdout>(.*?)</local-command-stdout>", re.S)
REMINDER = re.compile(r"<system-reminder>.*?</system-reminder>", re.S)
BASH_INPUT = re.compile(r"<bash-input>(.*?)</bash-input>", re.S)
BASH_STDOUT = re.compile(r"<bash-stdout>(.*?)</bash-stdout>", re.S)
TASK_SUMMARY = re.compile(r"<summary>(.*?)</summary>", re.S)
TEAMMATE = re.compile(r"<teammate-message\b([^>]*)>(.*?)(?:</teammate-message>|$)", re.S)
ATTRIBUTE = re.compile(r'(\w+)="([^"]*)"')
MAX_NOTE = 2_000
QUIET_TEAMMATE_TYPES = ("idle_notification",)
LINKED_TYPES = ("user", "assistant", "system", "attachment")
MAX_DETAIL_LINES = 40
MAX_DETAIL_CHARS = 4_000
MAX_DIFF_LINES = 400
COMMAND_NAMES = {"read": "Read", "search": "Search", "list_files": "List"}
CODEX_SESSIONS = "~/.codex/sessions"
CODEX_CANDIDATES = 30
SKIP_PREFIXES = ("<local-command-caveat>", "<local-command-stderr>", "Caveat:")


def clip(text, limit=MAX_TEXT):
    return text if len(text) <= limit else text[:limit] + "\n\n… (truncated)"


def one_line(value):
    text = " ".join(str(value).split())
    return text if len(text) <= MAX_SUMMARY else text[: MAX_SUMMARY - 1] + "…"


def tool_summary(tool_input):
    if not isinstance(tool_input, dict):
        return ""
    for key in SUMMARY_KEYS:
        value = tool_input.get(key)
        if isinstance(value, str) and value.strip():
            return one_line(value)
    for value in tool_input.values():
        if isinstance(value, str) and value.strip():
            return one_line(value)
    return ""


def teammate_body(body):
    body = body.strip()
    try:
        data = json.loads(body)
    except ValueError:
        return body.split("\n")[0]
    if isinstance(data, dict):
        if data.get("type") in QUIET_TEAMMATE_TYPES:
            return None
        return str(data.get("summary") or data.get("type") or "")
    return body.split("\n")[0]


def user_text(text):
    text = REMINDER.sub("", text).strip()
    if not text or text.startswith(SKIP_PREFIXES):
        return None
    name = COMMAND_NAME.search(text)
    if name:
        args = COMMAND_ARGS.search(text)
        command = name.group(1).strip()
        rest = args.group(1).strip() if args else ""
        return ("user", f"{command} {rest}".strip())
    stdout = LOCAL_STDOUT.search(text) or BASH_STDOUT.search(text)
    if stdout:
        body = stdout.group(1).strip()
        return ("note", clip(body, MAX_NOTE)) if body else None
    bash = BASH_INPUT.search(text)
    if bash:
        return ("user", f"! {bash.group(1).strip()}")
    if text.startswith("<task-notification>"):
        summary = TASK_SUMMARY.search(text)
        return ("note", one_line(summary.group(1) if summary else "Background task finished"))
    teammate = TEAMMATE.search(text)
    if teammate:
        attrs = dict(ATTRIBUTE.findall(teammate.group(1)))
        about = attrs.get("summary") or teammate_body(teammate.group(2))
        if about is None:
            return None
        return ("note", one_line(f"Message from {attrs.get('teammate_id', 'a teammate')}: {about}"))
    if text.startswith("[Request interrupted"):
        return ("note", text)
    return ("user", text)


def entries_from(obj):
    if not isinstance(obj, dict) or obj.get("isSidechain") is True:
        return []
    kind = obj.get("type")
    uuid = str(obj.get("uuid") or "")
    ts = obj.get("timestamp")
    message = obj.get("message")
    content = message.get("content") if isinstance(message, dict) else None
    out = []
    if kind == "user":
        if obj.get("isMeta") is True:
            return []
        parts = []
        if isinstance(content, str):
            parts.append(content)
        elif isinstance(content, list):
            for block in content:
                if not isinstance(block, dict):
                    continue
                if block.get("type") == "text" and isinstance(block.get("text"), str):
                    parts.append(block["text"])
                elif block.get("type") == "image":
                    parts.append("[image]")
        for index, part in enumerate(parts):
            found = user_text(part)
            if found:
                out.append({"k": found[0], "id": f"{uuid}:{index}", "ts": ts, "text": clip(found[1])})
    elif kind == "assistant" and isinstance(content, list):
        for index, block in enumerate(content):
            if not isinstance(block, dict):
                continue
            block_type = block.get("type")
            if block_type == "text" and isinstance(block.get("text"), str) and block["text"].strip():
                out.append({"k": "text", "id": f"{uuid}:{index}", "ts": ts, "text": clip(block["text"])})
            elif block_type == "tool_use":
                out.append({
                    "k": "tool",
                    "id": f"{uuid}:{index}",
                    "ts": ts,
                    "name": str(block.get("name") or "tool"),
                    "summary": tool_summary(block.get("input")),
                })
    elif kind == "system" and obj.get("subtype") == "compact_boundary":
        out.append({"k": "note", "id": f"{uuid}:0", "ts": ts, "text": "Conversation compacted"})
    return out


def link_from(obj):
    if not isinstance(obj, dict) or obj.get("isSidechain") is True or obj.get("type") not in LINKED_TYPES:
        return None
    uuid = obj.get("uuid")
    if not isinstance(uuid, str) or not uuid:
        return None
    parent = obj.get("parentUuid")
    return [uuid, parent if isinstance(parent, str) else None]


def clip_lines(text, lines=MAX_DETAIL_LINES, chars=MAX_DETAIL_CHARS):
    text = str(text or "").rstrip()
    if not text:
        return ""
    kept = text[:chars].split("\n")
    more = len(text.split("\n")) - min(len(kept), lines)
    kept = kept[:lines]
    if more > 0:
        kept.append(f"… {more} more lines")
    elif len(text) > chars:
        kept.append("…")
    return "\n".join(kept)


def content_text(content, kinds):
    if not isinstance(content, list):
        return ""
    parts = []
    for block in content:
        if not isinstance(block, dict):
            continue
        if block.get("type") in kinds and isinstance(block.get("text"), str):
            parts.append(block["text"])
        elif str(block.get("type", "")).lower() in ("image", "localimage", "input_image"):
            parts.append("[image]")
    return "\n\n".join(part for part in parts if part.strip())


def command_text(command):
    if isinstance(command, list) and command:
        if len(command) >= 3 and command[1] in ("-lc", "-c"):
            return str(command[-1])
        return " ".join(str(part) for part in command)
    return str(command or "")


def command_tool(item):
    parsed = item.get("parsed_cmd") if isinstance(item.get("parsed_cmd"), list) else []
    kinds = {p.get("type") for p in parsed if isinstance(p, dict)}
    name, text = "Run", command_text(item.get("command"))
    if len(parsed) == 1 and isinstance(parsed[0], dict) and kinds <= set(COMMAND_NAMES):
        name = COMMAND_NAMES[parsed[0].get("type")]
        text = parsed[0].get("path") if name == "Read" and parsed[0].get("path") else parsed[0].get("cmd") or text
    exit_code = item.get("exit_code")
    if isinstance(exit_code, int) and exit_code != 0:
        text = f"{text} (exit {exit_code})"
    return name, text, clip_lines(item.get("aggregated_output"))


def mcp_detail(result):
    if isinstance(result, dict):
        content = result.get("content")
        if isinstance(content, list):
            return clip_lines("\n".join(str(c.get("text", "")) for c in content if isinstance(c, dict)))
        return clip_lines(json.dumps(result))
    return clip_lines(result)


def change_markdown(changes):
    if not isinstance(changes, dict):
        return ""
    fences = []
    for path, change in changes.items():
        if not isinstance(change, dict):
            continue
        kind = change.get("type")
        if isinstance(change.get("unified_diff"), str):
            body = change["unified_diff"]
        elif isinstance(change.get("content"), str):
            sign = "-" if kind == "delete" else "+"
            body = "\n".join(sign + line for line in change["content"].split("\n"))
        else:
            body = ""
        target = change.get("move_path")
        header = f"# {path} -> {target}" if isinstance(target, str) and target else f"# {path}"
        lines = body.rstrip("\n").split("\n")
        if len(lines) > MAX_DIFF_LINES:
            lines = lines[:MAX_DIFF_LINES] + [f"... {len(lines) - MAX_DIFF_LINES} more lines"]
        fences.append("```diff\n" + header + ("\n" + "\n".join(lines) if body.strip() else "") + "\n```")
    return "\n\n".join(fences)


def codex_entries(obj):
    if not isinstance(obj, dict) or obj.get("type") != "event_msg":
        return []
    payload = obj.get("payload")
    if not isinstance(payload, dict) or payload.get("type") != "item_completed":
        return []
    item = payload.get("item")
    if not isinstance(item, dict) or not item.get("id"):
        return []
    kind = item.get("type")
    base = {"id": f"{item['id']}:0", "ts": obj.get("timestamp")}
    if kind == "UserMessage":
        text = content_text(item.get("content"), ("text", "Text", "input_text"))
        return [{**base, "k": "user", "text": clip(text)}] if text.strip() else []
    if kind == "AgentMessage":
        text = content_text(item.get("content"), ("Text", "text", "output_text"))
        return [{**base, "k": "text", "text": clip(text)}] if text.strip() else []
    if kind == "CommandExecution":
        name, text, detail = command_tool(item)
        return [{**base, "k": "tool", "name": name, "summary": one_line(text), "detail": detail}]
    if kind == "McpToolCall":
        name = ".".join(str(part) for part in (item.get("server"), item.get("tool")) if part) or "mcp"
        arguments = item.get("arguments")
        summary = one_line(arguments if isinstance(arguments, str) else json.dumps(arguments)) if arguments else ""
        return [{**base, "k": "tool", "name": name, "summary": summary, "detail": mcp_detail(item.get("result"))}]
    if kind == "FileChange":
        text = change_markdown(item.get("changes"))
        return [{**base, "k": "text", "text": clip(text)}] if text else []
    if kind == "CollabAgentToolCall":
        return [{**base, "k": "tool", "name": "Agent", "summary": one_line(item.get("tool") or "")}]
    if kind == "SubAgentActivity":
        return [{**base, "k": "note", "text": one_line(f"Subagent {item.get('agent_path') or ''} {item.get('kind') or ''}")}]
    return []


def read(path, offset, fmt="claude"):
    parse = codex_entries if fmt == "codex" else entries_from
    size = os.path.getsize(path)
    if offset > size:
        offset = 0
    with open(path, "rb") as handle:
        handle.seek(offset)
        data = handle.read()
    end = data.rfind(b"\n") + 1
    entries = []
    links = []
    for raw in data[:end].splitlines():
        if not raw.strip():
            continue
        try:
            obj = json.loads(raw)
        except ValueError:
            continue
        try:
            link = link_from(obj) if fmt != "codex" else None
            if link:
                links.append(link)
            entries.extend(parse(obj))
        except Exception:
            continue
    return {"path": path, "offset": offset + end, "reset": offset == 0, "entries": entries, "links": links}


def project_dir(cwd):
    return os.path.join(os.path.expanduser("~/.claude/projects"), re.sub(r"[/.]", "-", cwd))


def latest(cwd):
    files = glob.glob(os.path.join(project_dir(cwd), "*.jsonl"))
    if not files:
        return {"path": None, "dir": project_dir(cwd)}
    return {"path": max(files, key=os.path.getmtime), "dir": project_dir(cwd)}


def is_subagent(meta):
    if not isinstance(meta, dict):
        return False
    source = meta.get("source")
    return meta.get("thread_source") == "subagent" or (isinstance(source, dict) and "subagent" in source)


def rollout_meta(path):
    try:
        with open(path, "rb") as handle:
            first = json.loads(handle.readline())
    except (OSError, ValueError):
        return None
    if not isinstance(first, dict) or first.get("type") != "session_meta":
        return None
    return first.get("payload") if isinstance(first.get("payload"), dict) else None


def latest_codex(cwd):
    root = os.path.expanduser(CODEX_SESSIONS)
    files = sorted(glob.glob(os.path.join(root, "*", "*", "*", "rollout-*.jsonl")), key=os.path.getmtime, reverse=True)
    for path in files[:CODEX_CANDIDATES]:
        meta = rollout_meta(path)
        if meta and meta.get("cwd") == cwd and not is_subagent(meta):
            return {"path": path, "dir": root}
    return {"path": None, "dir": root}


def main(argv):
    try:
        if len(argv) >= 3 and argv[0] == "read":
            result = read(argv[1], int(argv[2]), argv[3] if len(argv) >= 4 else "claude")
        elif len(argv) >= 2 and argv[0] == "latest":
            result = latest(argv[1])
        elif len(argv) >= 2 and argv[0] == "latest-codex":
            result = latest_codex(argv[1])
        else:
            result = {"error": "usage: read <path> <offset> [claude|codex] | latest <cwd> | latest-codex <cwd>"}
    except OSError as error:
        result = {"error": str(error)}
    sys.stdout.write(json.dumps(result, separators=(",", ":")))


if __name__ == "__main__":
    main(sys.argv[1:])
