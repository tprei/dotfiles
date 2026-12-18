from __future__ import annotations

from collections.abc import Mapping, Sequence
from pathlib import Path

RULES_PATH = Path(__file__).resolve().parent.parent / "ticket-rules.md"


def ticket_rules() -> str:
    return RULES_PATH.read_text(encoding="utf-8").strip()


def planning(
    issue_title: str,
    description: str | None,
    source_comment: str | None,
    repos: Mapping[str, tuple[str, str, bool]],
    files: Sequence[Path],
    transcripts: Sequence[tuple[str, str]],
    project: str,
) -> str:
    repo_lines = [
        f"- {key}: {path} (branch {branch}, offload: {'yes' if offload else 'no'})"
        for key, (path, branch, offload) in repos.items()
    ]
    sections = [
        ticket_rules(),
        f"Project: {project}\nTicket: {issue_title}",
        _section("Ticket description", description),
        _section("Comment that started the session", source_comment),
        "Repos:\n" + "\n".join(repo_lines),
        _attachments(files, transcripts),
    ]
    return "\n\n".join(section for section in sections if section)


def approved(branches: Mapping[str, str], offload_keys: Sequence[str]) -> str:
    lines = ["The user said go. Implement the approved plan now.", "Branches:"]
    lines.extend(f"- {key}: {name}" for key, name in branches.items())
    if offload_keys:
        lines.append("Run tests, builds, and checks with `off run <task>` in: " + ", ".join(offload_keys) + ".")
    lines.append("Open one PR per repo with `gh pr create`. Put every PR URL in the final reply and end it with [linear:done].")
    return "\n".join(lines)


def reply(body: str, files: Sequence[Path], transcripts: Sequence[tuple[str, str]]) -> str:
    sections = [f"User reply:\n{body.strip() or '(no text)'}", _attachments(files, transcripts)]
    return "\n\n".join(section for section in sections if section)


def _section(title: str, text: str | None) -> str:
    if text is None or not text.strip():
        return ""
    return f"{title}:\n{text.strip()}"


def _attachments(files: Sequence[Path], transcripts: Sequence[tuple[str, str]]) -> str:
    parts: list[str] = []
    if files:
        parts.append("Attached files:\n" + "\n".join(f"- {path}" for path in files))
    if transcripts:
        parts.append("Voice note transcripts:\n" + "\n".join(f"- {name}: {text}" for name, text in transcripts))
    return "\n\n".join(parts)
