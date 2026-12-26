from __future__ import annotations

import argparse
import json
import os
import shlex
import signal
import subprocess
import sys
from collections.abc import Sequence
from dataclasses import replace
from datetime import UTC, datetime, timedelta
from pathlib import Path

from offload.config import (
    ConfigError,
    OffloadConfig,
    TaskSpec,
    load_config,
    parse_timeout,
    read_sprites_up_to_gb,
)
from offload.heavy import refusal
from offload.identity import base_key, host_slug, repo_slug, worker_prefix
from offload.local import (
    QueueTimeout,
    exit_code,
    local_slot,
    memory_gb,
    raise_interrupt,
    runs_tasks_here,
    small_machine,
)
from offload.policy import (
    LOCKED_PRIVILEGES,
    memory_policy,
    policy_hash,
    run_network_rules,
    setup_network_rules,
)
from offload.runner import (
    EXIT_INTERRUPTED,
    EXIT_OFF_ERROR,
    OffError,
    destroy_workers,
    host_workers,
    repo_workers,
    reset_worker,
    run_task,
    sync_files,
)
from offload.sprites import SpriteError, Sprites
from offload.state import read_cache, read_records
from offload.tern import watch

CPU_HOUR_USD = 0.0385
GB_HOUR_USD = 0.021875
# Not 2: make, pytest, tsc and eslint all exit 2 on real failures, which an agent would then wrongly rerun locally.
EXIT_REFUSED = 64
EXIT_QUEUE_TIMEOUT = 75


def main(argv: Sequence[str]) -> int:
    head, extra = _split_extra(list(argv))
    parser = _parser()
    args = parser.parse_args(head)
    if extra is not None and args.command not in {"run", "exec", "local"}:
        parser.error("'--' is only accepted by run, exec and local")
    if args.command in {"exec", "local"} and not extra:
        parser.error(f"{args.command} needs a command after --")
    try:
        return _dispatch(args, extra or [])
    except QueueTimeout as error:
        print(f"off: {error}", file=sys.stderr)
        return EXIT_QUEUE_TIMEOUT
    except (ConfigError, OffError, SpriteError, OSError) as error:
        print(f"off: error: {error}", file=sys.stderr)
        return EXIT_OFF_ERROR


def _parser() -> argparse.ArgumentParser:
    parser = argparse.ArgumentParser(prog="off", description="Run a repo's declared tasks on Sprite workers.")
    commands = parser.add_subparsers(dest="command", required=True)
    plan = commands.add_parser("plan", help="show the resolved plan (local only)")
    plan.add_argument("task", nargs="?")
    run = commands.add_parser("run", help="run a task; arguments after -- go to the task")
    run.add_argument("task")
    _add_verbose(run)
    execute = commands.add_parser("exec", help="run a command on a Sprite worker; arguments after -- are the command")
    execute.add_argument("--timeout", type=_timeout_arg, default="30m")
    _add_verbose(execute)
    local = commands.add_parser(
        "local", help="run a command here; on a small machine, one at a time and only with memory to spare"
    )
    local.add_argument("--wait", type=_timeout_arg, default="30m", help="how long to wait for a turn")
    commands.add_parser("runs-here", help="exit 0 if this repo's checks can run freely on this machine, for git hooks")
    commands.add_parser("status", help="list this host's workers")
    down = commands.add_parser("down", help="destroy this repo's workers")
    down.add_argument("--all", action="store_true", help="destroy every worker on this host")
    viewer = commands.add_parser("watch", help="follow a run's log until the shard finishes")
    viewer.add_argument("run_id")
    viewer.add_argument("--shard", type=int, default=1)
    viewer.add_argument("--viewer", action="store_true", help=argparse.SUPPRESS)
    usage = commands.add_parser("usage", help="Sprite usage and estimated cost of off workers")
    usage.add_argument("--days", type=int, default=7)
    reset = commands.add_parser("_reset")
    reset.add_argument("name")
    reset.add_argument("checkpoint")
    reset.add_argument("--root", type=Path, required=True)
    return parser


def _add_verbose(command: argparse.ArgumentParser) -> None:
    command.add_argument(
        "-v",
        "--verbose",
        action="store_true",
        help="stream all output; the default prints the result, any errors and the full log's path",
    )


def _split_extra(argv: list[str]) -> tuple[list[str], list[str] | None]:
    if "--" not in argv:
        return argv, None
    index = argv.index("--")
    return argv[:index], argv[index + 1 :]


def _dispatch(args: argparse.Namespace, extra: list[str]) -> int:
    command: str = args.command
    if command == "plan":
        return _plan(args.task)
    if command == "run":
        return _run(args.task, extra, verbose=args.verbose)
    if command == "exec":
        return _exec(args.timeout, extra, verbose=args.verbose)
    if command == "local":
        return _local(args.wait, extra)
    if command == "runs-here":
        return 1 if small_machine(_memory_limit()) else 0
    if command == "_reset":
        return _reset(args.name, args.checkpoint, args.root)
    if command == "status":
        return _status()
    if command == "watch":
        code = watch(args.run_id, args.shard)
        return 0 if args.viewer else code
    if command == "usage":
        return _usage(args.days)
    return _down(args.all)


def _run(name: str, extra: list[str], *, verbose: bool) -> int:
    config = load_config(_repo_root())
    task = _task(config, name)
    if runs_tasks_here(config.sprites_up_to_gb):
        task = replace(task, where="local", env={"OFF_SHARD": "1", "OFF_SHARDS": "1", **task.env})
    return run_task(config, task, extra, launcher=Path(sys.argv[0]).resolve(), verbose=verbose)


def _timeout_arg(text: str) -> int:
    try:
        return parse_timeout(text)
    except ConfigError as error:
        raise argparse.ArgumentTypeError(str(error)) from error


def _exec(timeout: int, argv: list[str], *, verbose: bool) -> int:
    command = argv[0] if len(argv) == 1 else shlex.join(argv)
    reason = refusal(command)
    if reason is not None:
        print(
            f"off: refusing to offload {command!r}: {reason}; "
            "run it locally, or declare it as a task in offload.toml",
            file=sys.stderr,
        )
        return EXIT_REFUSED
    config = load_config(_repo_root())
    spec = TaskSpec(
        name="exec",
        run=command,
        parallel=(),
        timeout_s=timeout,
        where="sprite",
        shards=1,
        artifacts=(),
        env={},
    )
    return run_task(config, spec, [], launcher=Path(sys.argv[0]).resolve(), verbose=verbose)


def _local(wait_s: int, argv: list[str]) -> int:
    command = argv[0] if len(argv) == 1 else shlex.join(argv)
    previous = signal.signal(signal.SIGTERM, raise_interrupt)
    try:
        with local_slot(wait_s, _memory_limit()) as slot_env:
            shell = ["nice", "-n", "10", "bash", "-c", command]
            return exit_code(shell, cwd=Path.cwd(), env={**os.environ, **slot_env})
    except KeyboardInterrupt:
        return EXIT_INTERRUPTED
    finally:
        signal.signal(signal.SIGTERM, previous)


def _reset(name: str, checkpoint: str, root: Path) -> int:
    reset_worker(Sprites(), name, checkpoint, root)
    return 0


def _usage(days: int) -> int:
    if days < 1:
        raise OffError("--days must be at least 1")
    start = datetime.now(UTC) - timedelta(days=days)
    query = f"/v1/usage?start={start.strftime('%Y-%m-%dT%H:%M:%SZ')}&group_by=sprite"
    payload = json.loads(Sprites().org_api(query))
    prefix = f"/{worker_prefix(host_slug(), None)}"
    totals: dict[str, tuple[float, float]] = {}
    for bucket in payload["usage"]:
        ref = str(bucket.get("sprite_ref", ""))
        if prefix not in f"/{ref}":
            continue
        name = ref.rsplit("/", 1)[-1]
        cpu, mem = totals.get(name, (0.0, 0.0))
        totals[name] = (cpu + float(bucket["cpu_time_sec"]), mem + float(bucket["reserved_memory_byte_sec"]))
    rows: list[Sequence[str]] = []
    total_cost = 0.0
    for name, (cpu_s, mem_bs) in sorted(totals.items()):
        cost = cpu_s / 3600 * CPU_HOUR_USD + mem_bs / 1024**3 / 3600 * GB_HOUR_USD
        total_cost += cost
        rows.append((name, f"{cpu_s / 3600:.3f}", f"{mem_bs / 1024**3 / 3600:.3f}", f"${cost:.4f}"))
    since = start.timestamp()
    runs = [r for r in read_records() if datetime.fromisoformat(str(r["ts"])).timestamp() >= since]
    busy_s = sum(float(str(r.get("duration_s", 0))) for r in runs)
    print(f"last {days} day(s){' (partial data)' if payload.get('partial') else ''}")
    if rows:
        _print_table(("worker", "cpu-h", "gb-h", "cost"), rows)
        print(f"total ${total_cost:.4f} compute (storage not included)")
    else:
        print("no per-worker usage recorded by Fly in this window yet (its usage data lags)")
    print(f"{len(runs)} run(s) from this machine, {busy_s / 60:.1f} min of wall time")
    return 0


def _run_column(task: TaskSpec) -> str:
    if task.parallel:
        return "parallel: " + ", ".join(label for label, _ in task.parallel)
    return task.run


def _plan(name: str | None) -> int:
    config = load_config(_repo_root())
    tasks = [_task(config, name)] if name is not None else list(config.tasks.values())
    host = host_slug()
    repo = repo_slug(config.root)
    files = sync_files(config)
    size = sum((config.root / path).lstat().st_size for path in files)
    policies = {
        "setup_network": setup_network_rules(config.worker),
        "run_network": run_network_rules(config.worker),
        "privileges": LOCKED_PRIVILEGES,
        "memory": memory_policy(config.worker.memory_mb),
    }
    env = ", ".join(f"{key} {'set' if key in os.environ else 'MISSING'}" for key in config.env_pass) or "none"
    print(f"config   {config.root / 'offload.toml'}")
    place = "here" if runs_tasks_here(config.sprites_up_to_gb) else "on Sprites"
    limit = "not set" if config.sprites_up_to_gb is None else f"= {config.sprites_up_to_gb}"
    print(f"machine  {memory_gb():.0f} GB of memory, sprites_up_to_gb {limit}: Sprite tasks run {place}")
    print(f"base     {base_key(config)}:{policy_hash(config.worker)}")
    print(f"workers  {worker_prefix(host, repo)}[1-{config.worker.max}]  {config.worker.memory_mb} MiB each")
    print(f"sync     {len(files)} files, {size / 1024**2:.1f} MiB (what git would add; sync excludes applied)")
    print(f"env      {env}")
    print(f"warm     {'; '.join(config.warm) or 'none'}")
    print("policy")
    print(json.dumps(policies, indent=2))
    print()
    _print_table(
        ("task", "where", "shards", "timeout", "run"),
        [(task.name, task.where, str(task.shards), f"{task.timeout_s}s", _run_column(task)) for task in tasks],
    )
    return 0


def _status() -> int:
    sprites = Sprites()
    host = host_slug()
    config = _optional_config()
    prefix = None if config is None else worker_prefix(host, repo_slug(config.root))
    wanted = None if config is None else (base_key(config), policy_hash(config.worker))
    rows: list[Sequence[str]] = []
    for info in sorted(host_workers(sprites, host), key=lambda item: item.name):
        cache = read_cache(info.name)
        in_repo = prefix is not None and info.name.startswith(prefix) and info.name.removeprefix(prefix).isdigit()
        current = None if cache is None else (cache.base_key, cache.policy_hash)
        matched = "-" if not in_repo else ("yes" if current == wanted else "no")
        last_used = (
            "-" if cache is None else datetime.fromtimestamp(cache.last_used, UTC).strftime("%Y-%m-%dT%H:%M:%SZ")
        )
        rows.append((info.name, info.status, "-" if current is None else ":".join(current), matched, last_used))
    if not rows:
        print(f"no workers on host {host}")
        return 0
    _print_table(("name", "status", "base", "match", "last used"), rows)
    return 0


def _down(everything: bool) -> int:
    sprites = Sprites()
    host = host_slug()
    workers = host_workers(sprites, host) if everything else repo_workers(sprites, host, repo_slug(_repo_root()))
    if not workers:
        print("no workers to destroy")
        return 0
    for name in destroy_workers(sprites, [info.name for info in workers]):
        print(f"destroyed {name}")
    return 0


def _task(config: OffloadConfig, name: str) -> TaskSpec:
    task = config.tasks.get(name)
    if task is None:
        known = ", ".join(sorted(config.tasks)) or "none"
        raise OffError(f"unknown task '{name}'; tasks: {known}")
    return task


def _git_root() -> Path | None:
    completed = subprocess.run(
        ["git", "rev-parse", "--show-toplevel"],
        capture_output=True,
        text=True,
        check=False,
        env={**os.environ, "LC_ALL": "C"},
    )
    if completed.returncode == 0:
        return Path(completed.stdout.strip())
    if "not a git repository" in completed.stderr:
        return None
    raise OffError(f"git rev-parse failed: {completed.stderr.strip()}")


def _repo_root() -> Path:
    root = _git_root()
    if root is None:
        raise OffError("not inside a git repository")
    return root


def _optional_config() -> OffloadConfig | None:
    root = _git_root()
    if root is None or not (root / "offload.toml").is_file():
        return None
    return load_config(root)


def _memory_limit() -> int | None:
    """The limit of the repo around the current directory. It must not fail: `off local` works without a config."""
    here = Path.cwd()
    root = next((path for path in (here, *here.parents) if (path / ".git").exists()), None)
    return None if root is None else read_sprites_up_to_gb(root)


def _print_table(header: Sequence[str], rows: Sequence[Sequence[str]]) -> None:
    table = [header, *rows]
    widths = [max(len(row[column]) for row in table) for column in range(len(header))]
    for row in table:
        print("  ".join(cell.ljust(width) for cell, width in zip(row, widths, strict=True)).rstrip())
