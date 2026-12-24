import re
from collections.abc import Sequence
from typing import Final

_ANSI: Final = re.compile(r"\x1b\[[0-9;?]*[A-Za-z]")
_UPLOAD_NOTE: Final = "Uploaded /tmp/off-"
_LINT_PROBLEM: Final = re.compile(r"^\s+\d+:\d+\s+error\b")
# Lines only a failing check prints. Each is shown with the lines around it, because tools disagree on whether the
# reason comes before or after.
_FAILURE: Final = re.compile(
    r"^\s*(?:FAIL\b|FAILED\b|ERROR: |--- FAIL\b|not ok\b|\(fail\)|[✖✘●]|\[error\] )"
    r"|^E   |\berror TS\d+: |(?::| -) error: |\bpanicked at\b|^panic: |\.\.\. FAILED$|^\s+\d+\) \S"
    r"|^\S+:\d+:\d+: (?!warning|note|info)|^[A-Z]{1,5}\d{3,4} |^In \S+ line \d+:$"
    rf"|{_LINT_PROBLEM.pattern}"
)
# Lines passing tests print too, so they only stand in for a failure when nothing above matched.
_ERROR: Final = re.compile(r"^\w*(?:Error|Exception)\b|^error\b|\serror: ")
_SUMMARY: Final = re.compile(r"^Ran \d+ tests?\b|\b\d+ pass(?:ed)?\b")
_PASS_LINES: Final = 6
_SUMMARIES: Final = 3
_WHOLE_LINES: Final = 80
_TAIL_LINES: Final = 40
_LINES_BEFORE: Final = 8
_LINES_AFTER: Final = 15
_DETAIL_CHARS: Final = 10_000
_LISTED: Final = 30
_LINE_WIDTH: Final = 300


def task_report(output: str, code: int, steps: Sequence[str]) -> list[str]:
    """What a finished task printed that matters: how each step ended, and what a failed one said about it."""
    lines = [line for line in _lines(output) if not line.startswith(_UPLOAD_NOTE)]
    report: list[str] = []
    for step in steps:
        prefix = f"[{step}] "
        own = [line.removeprefix(prefix) for line in lines if line.startswith(prefix)]
        lines = [line for line in lines if not line.startswith(prefix)]
        ended = re.fullmatch(r"exited (\d+)", own[-1]) if own else None
        if ended is None:
            report += [f"[{step}] has no exit code", *_failed(own)]
        elif ended[1] == "0":
            report += [f"[{step}] {ended[0]}", *_passed(own[:-1])]
        else:
            report += [f"[{step}] {ended[0]}", *_failed(own[:-1])]
    if code != 0:
        return [*report, *_failed(lines)]
    return report if steps else _passed(lines)


def error_report(log: str) -> list[str]:
    """The end of a log whose run off itself couldn't finish, setup output included."""
    return _visible(_lines(log))[-_TAIL_LINES:]


def _lines(text: str) -> list[str]:
    return _ANSI.sub("", text).replace("\r\n", "\n").split("\n")


def _visible(lines: list[str]) -> list[str]:
    """The non-empty lines as a terminal would leave them: only what follows the last carriage return."""
    shown = (line.rstrip().rpartition("\r")[2] for line in lines)
    return [line if len(line) <= _LINE_WIDTH else f"{line[:_LINE_WIDTH]}..." for line in shown if line]


def _passed(lines: list[str]) -> list[str]:
    content = _visible(lines)
    summaries = [line for line in content[:-_PASS_LINES] if _SUMMARY.search(line)]
    return [*summaries[-_SUMMARIES:], *content[-_PASS_LINES:]]


def _failed(lines: list[str]) -> list[str]:
    content = _visible(lines)
    if len(content) <= _WHOLE_LINES:
        return content
    failures = [index for index, line in enumerate(content) if _FAILURE.search(line)]
    errors = [index for index, line in enumerate(content) if _ERROR.search(line)]
    # A long diff matches on nearly every line, so the first line of each run goes first.
    matching = set(failures)
    starts = [index for index in failures if matching.isdisjoint((index - 1, index - 2))]
    picked = set(range(len(content) - _TAIL_LINES, len(content)))
    room = _DETAIL_CHARS
    for index in starts or errors:
        around = range(max(0, index - _LINES_BEFORE), min(len(content), index + _LINES_AFTER + 1))
        added = set(around) - picked
        size = sum(len(content[line]) for line in added)
        if size <= room:
            picked |= added
            room -= size
    left = [index for index in dict.fromkeys([*starts, *failures, *errors]) if index not in picked]
    picked |= set(left[:_LISTED])
    picked |= {_lint_file(content, index) for index in failures if index in picked}
    report: list[str] = []
    previous = -1
    for index in sorted(picked):
        if index != previous + 1:
            report.append("...")
        report.append(content[index])
        previous = index
    hidden = len(left) - _LISTED
    return [*report, f"... {hidden} more lines like these in the full log"] if hidden > 0 else report


def _lint_file(lines: list[str], index: int) -> int:
    """ESLint prints a file's path once, above its indented problems; for any other line this is the line itself."""
    if not _LINT_PROBLEM.search(lines[index]):
        return index
    while index > 0 and lines[index][0].isspace():
        index -= 1
    return index
