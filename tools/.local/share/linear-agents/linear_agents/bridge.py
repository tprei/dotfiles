import logging
import mimetypes
import re
from collections import Counter
from collections.abc import Callable, Mapping, Sequence
from dataclasses import dataclass, field
from typing import Protocol, runtime_checkable

from .omp_log import LogEvent, ToolCall, TurnEnd

DEFAULT_CONTENT_TYPE = "application/octet-stream"
ARCHIVED_MARKER = "archived"
RESULT_LIMIT = 20
STATE_NEEDS_INPUT = "Needs input"
STATE_IN_REVIEW = "In Review"
ACTIVITY_TYPES = {"question": "elicitation", "done": "response", "blocked": "error", "progress": "thought"}
SENTINELS = {"[linear:question]": "question", "[linear:done]": "done", "[linear:blocked]": "blocked"}
ACTION_VERBS = {"bash": "Ran", "edit": "Edited", "write": "Edited", "task": "Delegated"}
PR_URL = re.compile(r"https://github\.com/([A-Za-z0-9_.-]+/[A-Za-z0-9_.-]+)/pull/([0-9]+)")
LOGGER = logging.getLogger(__name__)


@dataclass(frozen=True)
class TicketRef:
    identifier: str
    issue_id: str
    team_id: str
    session_id: str


@dataclass(frozen=True)
class OutputImage:
    name: str
    data: bytes


@dataclass(frozen=True)
class TurnOutcome:
    sentinel: str
    pr_urls: tuple[str, ...]


class BridgeLinear(Protocol):
    def create_activity(self, session_id: str, content: Mapping[str, str]) -> None: ...

    def add_session_urls(self, session_id: str, urls: Sequence[tuple[str, str]]) -> None: ...

    def set_issue_state(self, issue_id: str, team_id: str, state_name: str) -> None: ...

    def unarchive_issue(self, issue_id: str) -> None: ...

    def upload(self, filename: str, content_type: str, data: bytes) -> str: ...


@runtime_checkable
class LinearFailure(Protocol):
    status: int
    retryable: bool
    body: str


@dataclass
class _Pending:
    ticket: TicketRef
    since: float
    calls: list[ToolCall]


@dataclass
class _Turn:
    end: TurnEnd
    uploads: dict[str, str] = field(default_factory=dict)
    body: str | None = None
    urls_added: bool = False
    activity_posted: bool = False


class Bridge:
    def __init__(
        self, linear: BridgeLinear, *, clock: Callable[[], float], coalesce_s: float = 30.0
    ) -> None:
        self._linear = linear
        self._clock = clock
        self._coalesce_s = coalesce_s
        self._pending: dict[str, _Pending] = {}
        self._turns: dict[str, _Turn] = {}

    def feed(
        self,
        ticket: TicketRef,
        events: Sequence[LogEvent],
        images: Callable[[], list[OutputImage]],
        known_prs: frozenset[str],
    ) -> TurnOutcome | None:
        outcome: TurnOutcome | None = None
        replayed = self._replayed(ticket.session_id, events)
        for event in events:
            if isinstance(event, ToolCall):
                if not replayed:
                    self._buffer(ticket, event)
            else:
                outcome = self._end_turn(ticket, event, images, known_prs)
        self._flush_expired(ticket.session_id)
        return outcome

    def flush_due(self) -> None:
        for session_id in list(self._pending):
            self._flush_expired(session_id)

    def _replayed(self, session_id: str, events: Sequence[LogEvent]) -> bool:
        turn = self._turns.get(session_id)
        return turn is not None and any(event == turn.end for event in events)

    def _turn(self, session_id: str, end: TurnEnd) -> _Turn:
        turn = self._turns.get(session_id)
        if turn is None or turn.end != end:
            turn = _Turn(end)
            self._turns[session_id] = turn
        return turn

    def flush_ticket(self, ticket: TicketRef) -> None:
        self._post_actions(ticket.session_id)

    def _buffer(self, ticket: TicketRef, call: ToolCall) -> None:
        pending = self._pending.get(ticket.session_id)
        if pending is None:
            pending = _Pending(ticket=ticket, since=self._clock(), calls=[])
            self._pending[ticket.session_id] = pending
        pending.calls.append(call)

    def _flush_expired(self, session_id: str) -> None:
        pending = self._pending.get(session_id)
        if pending is None or self._clock() - pending.since < self._coalesce_s:
            return
        try:
            self._post_actions(session_id)
        except Exception as error:
            if not _retryable(error):
                raise
            LOGGER.warning(
                "keeping %d action(s) for %s until the next flush: %s",
                len(pending.calls),
                session_id,
                error,
            )

    def _post_actions(self, session_id: str) -> None:
        pending = self._pending.get(session_id)
        if pending is None:
            return
        content = _action_content(pending.calls)
        try:
            self._write(pending.ticket, lambda: self._linear.create_activity(session_id, content))
        except Exception as error:
            if not isinstance(error, LinearFailure) or error.retryable:
                raise
            LOGGER.warning(
                "dropping %d action(s) for %s after a non-retryable failure: %s",
                len(pending.calls),
                session_id,
                error.body,
            )
        del self._pending[session_id]

    def _end_turn(
        self,
        ticket: TicketRef,
        end: TurnEnd,
        images: Callable[[], list[OutputImage]],
        known_prs: frozenset[str],
    ) -> TurnOutcome:
        turn = self._turn(ticket.session_id, end)
        try:
            self._post_actions(ticket.session_id)
            if end.stop_reason == "error":
                outcome = self._post_error(ticket, turn)
            else:
                outcome = self._post_turn(ticket, turn, images, known_prs)
        except Exception as error:
            if not _retryable(error):
                del self._turns[ticket.session_id]
            raise
        del self._turns[ticket.session_id]
        return outcome

    def _post_error(self, ticket: TicketRef, turn: _Turn) -> TurnOutcome:
        detail = turn.end.error or "no error message"
        content = {"type": "error", "body": f"omp stopped with an error: {detail}"}
        if not turn.activity_posted:
            self._write(ticket, lambda: self._linear.create_activity(ticket.session_id, content))
            turn.activity_posted = True
        self._write(
            ticket,
            lambda: self._linear.set_issue_state(ticket.issue_id, ticket.team_id, STATE_NEEDS_INPUT),
        )
        return TurnOutcome("error", ())

    def _post_turn(
        self,
        ticket: TicketRef,
        turn: _Turn,
        images: Callable[[], list[OutputImage]],
        known_prs: frozenset[str],
    ) -> TurnOutcome:
        text, sentinel = _split_sentinel(turn.end.text)
        links = _pr_links(turn.end.text)
        fresh = [(label, url) for label, url in links if url not in known_prs]
        body = self._body(turn, text, images)
        if fresh and not turn.urls_added:
            self._write(ticket, lambda: self._linear.add_session_urls(ticket.session_id, fresh))
            turn.urls_added = True
        if not turn.activity_posted:
            content = {"type": ACTIVITY_TYPES[sentinel], "body": body}
            self._write(ticket, lambda: self._linear.create_activity(ticket.session_id, content))
            turn.activity_posted = True
        if sentinel != "progress":
            state = STATE_IN_REVIEW if sentinel == "done" and (links or known_prs) else STATE_NEEDS_INPUT
            self._write(
                ticket,
                lambda: self._linear.set_issue_state(ticket.issue_id, ticket.team_id, state),
            )
        return TurnOutcome(sentinel, tuple(url for _, url in links))

    def _body(self, turn: _Turn, text: str, images: Callable[[], list[OutputImage]]) -> str:
        if turn.body is None:
            parts = [text]
            for image in images():
                url = turn.uploads.get(image.name)
                if url is None:
                    content_type = mimetypes.guess_type(image.name)[0] or DEFAULT_CONTENT_TYPE
                    url = self._linear.upload(image.name, content_type, image.data)
                    turn.uploads[image.name] = url
                parts.append(f"![{image.name}]({url})")
            turn.body = "\n\n".join(part for part in parts if part)
        return turn.body

    def _write(self, ticket: TicketRef, call: Callable[[], None]) -> None:
        try:
            call()
        except Exception as error:
            if not _archived(error):
                raise
            self._linear.unarchive_issue(ticket.issue_id)
            call()


def _archived(error: BaseException) -> bool:
    return isinstance(error, LinearFailure) and ARCHIVED_MARKER in error.body.lower()


def _retryable(error: BaseException) -> bool:
    return isinstance(error, LinearFailure) and error.retryable


def _split_sentinel(text: str) -> tuple[str, str]:
    head, _, last = text.rstrip().rpartition("\n")
    sentinel = SENTINELS.get(last.rstrip())
    if sentinel is None:
        return text, "progress"
    return head.rstrip(), sentinel


def _pr_links(text: str) -> list[tuple[str, str]]:
    links: dict[str, str] = {}
    for match in PR_URL.finditer(text):
        links.setdefault(match.group(0), f"PR {match.group(1)}#{match.group(2)}")
    return [(label, url) for url, label in links.items()]


def _action_content(calls: Sequence[ToolCall]) -> dict[str, str]:
    if len(calls) == 1:
        call = calls[0]
        return {"type": "action", "action": _verb(call), "parameter": _parameter(call)}
    verbs = Counter(_verb(call) for call in calls)
    return {
        "type": "action",
        "action": "Worked",
        "parameter": ", ".join(f"{verb} {count}" for verb, count in verbs.items()),
        "result": "\n".join(f"- {_verb(call)} {_parameter(call)}" for call in calls[-RESULT_LIMIT:]),
    }


def _verb(call: ToolCall) -> str:
    return ACTION_VERBS.get(call.name, "Used")


def _parameter(call: ToolCall) -> str:
    return call.summary or call.name
