from __future__ import annotations

import os
import signal
import subprocess
import sys
import time
from collections.abc import Callable, Iterator, Mapping, Sequence
from contextlib import contextmanager, suppress
from pathlib import Path
from types import FrameType
from typing import IO, Final

from .state import Lease, lock_path

# offload-guard.ts has the same limit.
SMALL_MACHINE_GB: Final = 8
MIN_FREE_PERCENT: Final = 25
POLL_S: Final = 2.0
STOP_GRACE_S: Final = 10
_HOLDS_SLOT: Final = "OFF_HOLDS_LOCAL_SLOT"


class QueueTimeout(Exception):
    pass


def raise_interrupt(_signum: int, _frame: FrameType | None) -> None:
    raise KeyboardInterrupt


def memory_gb() -> float:
    return os.sysconf("SC_PHYS_PAGES") * os.sysconf("SC_PAGE_SIZE") / 1024**3


def small_machine(limit_gb: int | None) -> bool:
    """Whether checks can freeze this machine. A repo's `sprites_up_to_gb` can raise the limit but not lower it."""
    return memory_gb() <= max(SMALL_MACHINE_GB, limit_gb or 0)


def runs_tasks_here(limit_gb: int | None) -> bool:
    """Whether a repo's Sprite tasks run on this machine instead, which only a repo that sets a limit asks for."""
    return limit_gb is not None and memory_gb() > limit_gb


@contextmanager
def local_slot(wait_s: float, limit_gb: int | None) -> Iterator[Mapping[str, str]]:
    """Hold this machine's only slot for heavy work, and yield the environment that tells nested runs so.

    Machines with more memory have no limit.
    """
    if not small_machine(limit_gb) or _HOLDS_SLOT in os.environ:
        yield {}
        return
    lease = Lease(lock_path("local"))
    deadline = time.monotonic() + wait_s
    try:
        _wait_for(lease.try_acquire, "another heavy command to finish", deadline)
        _wait_for(_has_free_memory, f"{MIN_FREE_PERCENT}% free memory", deadline)
        yield {_HOLDS_SLOT: "1"}
    finally:
        lease.release()


def exit_code(
    argv: Sequence[str],
    *,
    cwd: Path,
    env: Mapping[str, str],
    output: IO[bytes] | None = None,
    timeout_s: float | None = None,
) -> int:
    """Run `argv` in its own session and stop everything it started if this process is interrupted or times out."""
    proc = subprocess.Popen(
        argv,
        cwd=cwd,
        env=env,
        start_new_session=True,
        stdout=output,
        stderr=None if output is None else subprocess.STDOUT,
    )
    try:
        return proc.wait(timeout=timeout_s)
    except (subprocess.TimeoutExpired, KeyboardInterrupt):
        _stop(proc, gently=_HOLDS_SLOT in env)
        raise


def _stop(proc: subprocess.Popen[bytes], *, gently: bool) -> None:
    try:
        if gently:
            _stop_gently(proc)
    finally:
        with suppress(ProcessLookupError, PermissionError):
            os.killpg(proc.pid, signal.SIGKILL)
        proc.wait()


def _stop_gently(proc: subprocess.Popen[bytes]) -> None:
    """Give the whole process group time to stop what it started elsewhere, like a container or a nested `off`."""
    deadline = time.monotonic() + STOP_GRACE_S
    with suppress(ProcessLookupError, PermissionError):
        os.killpg(proc.pid, signal.SIGTERM)
        while time.monotonic() < deadline:
            proc.poll()
            os.killpg(proc.pid, 0)
            time.sleep(0.1)


def _wait_for(ready: Callable[[], bool], what: str, deadline: float) -> None:
    if ready():
        return
    print(f"off: waiting for {what}", file=sys.stderr, flush=True)
    while time.monotonic() < deadline:
        time.sleep(POLL_S)
        if ready():
            return
    raise QueueTimeout(f"gave up waiting for {what}; nothing ran")


def _has_free_memory() -> bool:
    if sys.platform != "darwin":
        return True
    level = subprocess.run(
        ["/usr/sbin/sysctl", "-n", "kern.memorystatus_level"], capture_output=True, text=True, check=True
    )
    return int(level.stdout) >= MIN_FREE_PERCENT
