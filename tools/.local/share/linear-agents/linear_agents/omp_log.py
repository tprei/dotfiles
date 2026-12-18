import json
import re
from collections.abc import Mapping
from dataclasses import dataclass

SUMMARY_LIMIT = 120
_TERMINAL_REASONS = frozenset({"stop", "error"})
_HASHLINE_HEADER = re.compile(r"\[([^\]#\n]+)")


@dataclass(frozen=True)
class ToolCall:
    name: str
    summary: str


@dataclass(frozen=True)
class TurnEnd:
    text: str
    stop_reason: str
    error: str | None


LogEvent = ToolCall | TurnEnd


def decode_line(line: str) -> list[LogEvent]:
    try:
        record = json.loads(line)
    except (ValueError, RecursionError):
        return []
    message = _assistant_message(record)
    if message is None:
        return []
    content = _items(message.get("content"))
    events: list[LogEvent] = []
    for item in content:
        call = _tool_call(item)
        if call is not None:
            events.append(call)
    stop_reason = message.get("stopReason")
    if isinstance(stop_reason, str) and stop_reason in _TERMINAL_REASONS:
        events.append(
            TurnEnd(text=_text(content), stop_reason=stop_reason, error=_error(message, stop_reason))
        )
    return events


def _assistant_message(record: object) -> Mapping[str, object] | None:
    if not isinstance(record, dict) or record.get("type") != "message":
        return None
    message = record.get("message")
    if not isinstance(message, dict) or message.get("role") != "assistant":
        return None
    return message


def _tool_call(item: object) -> ToolCall | None:
    if not isinstance(item, dict) or item.get("type") != "toolCall":
        return None
    name = item.get("name")
    if not isinstance(name, str):
        return None
    return ToolCall(name=name, summary=_summary(name, _arguments(item)))


def _arguments(item: Mapping[str, object]) -> Mapping[str, object]:
    for key in ("arguments", "input"):
        value = item.get(key)
        if isinstance(value, dict):
            return value
    return {}


def _summary(name: str, arguments: Mapping[str, object]) -> str:
    if name == "bash":
        return _first_line(_string(arguments.get("command")))
    if name == "edit":
        return _edit_path(arguments)
    if name == "write":
        return _string(arguments.get("path"))
    if name == "task":
        return ", ".join(_task_agents(arguments))
    return ""


def _first_line(command: str) -> str:
    return command.strip().partition("\n")[0][:SUMMARY_LIMIT]


def _edit_path(arguments: Mapping[str, object]) -> str:
    path = arguments.get("path")
    if isinstance(path, str):
        return path
    header = _HASHLINE_HEADER.match(_string(arguments.get("input")))
    return header.group(1) if header is not None else ""


def _task_agents(arguments: Mapping[str, object]) -> list[str]:
    agents: list[str] = []
    for task in _items(arguments.get("tasks")):
        if isinstance(task, dict):
            agent = task.get("agent")
            if isinstance(agent, str):
                agents.append(agent)
    return agents


def _text(content: list[object]) -> str:
    texts: list[str] = []
    for item in content:
        if isinstance(item, dict) and item.get("type") == "text":
            value = item.get("text")
            if isinstance(value, str):
                texts.append(value)
    return "\n".join(texts)


def _error(message: Mapping[str, object], stop_reason: str) -> str | None:
    value = message.get("errorMessage")
    if stop_reason == "error" and isinstance(value, str):
        return value
    return None


def _string(value: object) -> str:
    return value if isinstance(value, str) else ""


def _items(value: object) -> list[object]:
    return value if isinstance(value, list) else []
