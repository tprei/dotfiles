import ipaddress
import json
import re
import urllib.parse
from collections.abc import Mapping
from dataclasses import dataclass
from pathlib import Path
from types import MappingProxyType

SESSION_UUID = re.compile(r"[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}")
_REPO = re.compile(r"[A-Za-z0-9_.-]+/[A-Za-z0-9_.-]+")
_REPO_KEY = re.compile(r"[a-z][a-z0-9-]{0,31}")
_BOX = re.compile(r"[a-z][a-z0-9-]{0,31}")
_MEMORY = re.compile(r"[1-9][0-9]{0,5}[MG]")
_TEAM_KEY = re.compile(r"[A-Z][A-Z0-9]{0,9}")
_TAILNET = ipaddress.ip_network("100.64.0.0/10")

_TOP_KEYS = frozenset({"team_key", "boxes", "allowed_user_ids", "projects", "fallback_delay_s"})
_BOX_KEYS = frozenset({"max_sessions", "memory_max", "whisper_model", "hub_url"})
_PROJECT_KEYS = frozenset({"boxes", "loopback_ports", "repos"})
_REPO_KEYS = frozenset({"repo", "offload"})
_HUB_CREDENTIAL_KEYS = frozenset({"webhook_secret", "client_id", "client_secret", "box_tokens"})
_WORKER_CREDENTIAL_KEYS = frozenset({"client_id", "client_secret", "box_token", "organization_id"})
OFFLOAD_ONLY_BOX = "openclaw"


class ConfigError(Exception):
    """Invalid projects.json or credentials file."""


@dataclass(frozen=True)
class BoxSpec:
    name: str
    max_sessions: int
    memory_max: str
    whisper_model: str
    hub_url: str


@dataclass(frozen=True)
class RepoSpec:
    key: str
    repo: str
    offload: bool

    @property
    def name(self) -> str:
        return self.repo.split("/", 1)[1]


@dataclass(frozen=True)
class ProjectSpec:
    name: str
    boxes: tuple[str, ...]
    loopback_ports: tuple[int, ...]
    repos: tuple[RepoSpec, ...]


@dataclass(frozen=True)
class AgentsConfig:
    team_key: str
    boxes: Mapping[str, BoxSpec]
    allowed_user_ids: frozenset[str]
    projects: Mapping[str, ProjectSpec]
    fallback_delay_s: int

    def ticket_pattern(self) -> re.Pattern[str]:
        return re.compile(re.escape(self.team_key) + r"-[0-9]{1,6}")


@dataclass(frozen=True)
class HubCredentials:
    webhook_secret: str
    client_id: str
    client_secret: str
    box_tokens: Mapping[str, str]


@dataclass(frozen=True)
class WorkerCredentials:
    client_id: str
    client_secret: str
    box_token: str
    organization_id: str


def load_config(path: Path) -> AgentsConfig:
    return parse_config(_read_json(path))


def load_hub_credentials(path: Path) -> HubCredentials:
    data = _read_json(path)
    _check_keys(data, "", _HUB_CREDENTIAL_KEYS, required=_HUB_CREDENTIAL_KEYS)
    tokens = _mapping(data, "", "box_tokens")
    box_tokens = {box: _nonempty(tokens, "box_tokens", box) for box in tokens}
    if not box_tokens:
        raise ConfigError("box_tokens: list at least one box")
    return HubCredentials(
        webhook_secret=_nonempty(data, "", "webhook_secret"),
        client_id=_nonempty(data, "", "client_id"),
        client_secret=_nonempty(data, "", "client_secret"),
        box_tokens=MappingProxyType(box_tokens),
    )


def load_worker_credentials(path: Path) -> WorkerCredentials:
    data = _read_json(path)
    _check_keys(data, "", _WORKER_CREDENTIAL_KEYS, required=_WORKER_CREDENTIAL_KEYS)
    return WorkerCredentials(
        client_id=_nonempty(data, "", "client_id"),
        client_secret=_nonempty(data, "", "client_secret"),
        box_token=_nonempty(data, "", "box_token"),
        organization_id=_nonempty(data, "", "organization_id"),
    )


def parse_config(data: Mapping[str, object]) -> AgentsConfig:
    _check_keys(data, "", _TOP_KEYS, required=_TOP_KEYS)
    team_key = _matching(data, "", "team_key", _TEAM_KEY)

    boxes_table = _mapping(data, "", "boxes")
    boxes = {name: _box(name, body) for name, body in boxes_table.items()}
    if not boxes:
        raise ConfigError("boxes: define at least one box")

    allowed = data.get("allowed_user_ids")
    if not isinstance(allowed, list) or not allowed:
        raise ConfigError("allowed_user_ids: list at least one Linear user id")
    allowed_ids: set[str] = set()
    for index, value in enumerate(allowed):
        if not isinstance(value, str) or not value:
            raise ConfigError(f"allowed_user_ids[{index}]: must be a non-empty string")
        allowed_ids.add(value)

    projects_table = _mapping(data, "", "projects")
    projects = {name: _project(name, body, boxes) for name, body in projects_table.items()}
    if not projects:
        raise ConfigError("projects: define at least one project")

    delay = data.get("fallback_delay_s")
    if isinstance(delay, bool) or not isinstance(delay, int) or not 0 <= delay <= 3600:
        raise ConfigError("fallback_delay_s: must be an integer from 0 to 3600")

    return AgentsConfig(
        team_key=team_key,
        boxes=MappingProxyType(boxes),
        allowed_user_ids=frozenset(allowed_ids),
        projects=MappingProxyType(projects),
        fallback_delay_s=delay,
    )


def _private_or_tls(url: str) -> bool:
    parts = urllib.parse.urlsplit(url)
    if parts.scheme == "https":
        return bool(parts.hostname)
    if parts.scheme != "http" or parts.hostname is None:
        return False
    try:
        address = ipaddress.ip_address(parts.hostname)
    except ValueError:
        return False
    return address.is_loopback or address in _TAILNET


def _box(name: str, body: object) -> BoxSpec:
    where = f"boxes.{name}"
    if _BOX.fullmatch(name) is None:
        raise ConfigError(f"{where}: box names are lowercase letters, digits and dashes")
    table = _as_mapping(body, where)
    _check_keys(table, where, _BOX_KEYS, required=_BOX_KEYS)
    max_sessions = table.get("max_sessions")
    if isinstance(max_sessions, bool) or not isinstance(max_sessions, int) or not 1 <= max_sessions <= 16:
        raise ConfigError(f"{where}.max_sessions: must be an integer from 1 to 16")
    hub_url = _nonempty(table, where, "hub_url")
    if not _private_or_tls(hub_url):
        raise ConfigError(f"{where}.hub_url: must be https://, or http:// to 127.0.0.1 or a tailnet address (100.64.0.0/10)")
    return BoxSpec(
        name=name,
        max_sessions=max_sessions,
        memory_max=_matching(table, where, "memory_max", _MEMORY),
        whisper_model=_nonempty(table, where, "whisper_model"),
        hub_url=hub_url.rstrip("/"),
    )


def _project(name: str, body: object, boxes: Mapping[str, BoxSpec]) -> ProjectSpec:
    where = f"projects.{name}"
    if not name or name != name.strip():
        raise ConfigError(f"{where}: project names must be non-empty without outer spaces")
    table = _as_mapping(body, where)
    _check_keys(table, where, _PROJECT_KEYS, required=_PROJECT_KEYS)

    box_list = table.get("boxes")
    if not isinstance(box_list, list) or not box_list:
        raise ConfigError(f"{where}.boxes: list at least one box")
    if len(set(map(str, box_list))) != len(box_list):
        raise ConfigError(f"{where}.boxes: duplicate box")
    for box in box_list:
        if not isinstance(box, str) or box not in boxes:
            raise ConfigError(f"{where}.boxes: {box!r} is not defined under boxes")

    ports = table.get("loopback_ports")
    if not isinstance(ports, list):
        raise ConfigError(f"{where}.loopback_ports: must be a list of ports")
    for port in ports:
        if isinstance(port, bool) or not isinstance(port, int) or not 1 <= port <= 65535:
            raise ConfigError(f"{where}.loopback_ports: {port!r} is not a TCP port")

    repos_table = _mapping(table, where, "repos")
    repos = tuple(_repo(where, key, value) for key, value in repos_table.items())
    if not repos:
        raise ConfigError(f"{where}.repos: list at least one repo")
    if OFFLOAD_ONLY_BOX in box_list and not all(repo.offload for repo in repos):
        raise ConfigError(f"{where}.boxes: {OFFLOAD_ONLY_BOX} runs only projects whose repos all offload")

    return ProjectSpec(
        name=name,
        boxes=tuple(box_list),
        loopback_ports=tuple(ports),
        repos=repos,
    )


def _repo(where: str, key: str, body: object) -> RepoSpec:
    path = f"{where}.repos.{key}"
    if _REPO_KEY.fullmatch(key) is None:
        raise ConfigError(f"{path}: repo keys are lowercase letters, digits and dashes")
    table = _as_mapping(body, path)
    _check_keys(table, path, _REPO_KEYS, required=_REPO_KEYS)
    offload = table.get("offload")
    if not isinstance(offload, bool):
        raise ConfigError(f"{path}.offload: must be true or false")
    return RepoSpec(key=key, repo=_matching(table, path, "repo", _REPO), offload=offload)


def _read_json(path: Path) -> Mapping[str, object]:
    try:
        data = json.loads(path.read_text(encoding="utf-8"))
    except FileNotFoundError as error:
        raise ConfigError(f"no file at {path}") from error
    except json.JSONDecodeError as error:
        raise ConfigError(f"{path}: {error}") from error
    return _as_mapping(data, str(path))


def _as_mapping(value: object, where: str) -> Mapping[str, object]:
    if not isinstance(value, dict) or not all(isinstance(key, str) for key in value):
        raise ConfigError(f"{where or 'top level'}: must be a JSON object")
    return value


def _mapping(table: Mapping[str, object], where: str, key: str) -> Mapping[str, object]:
    return _as_mapping(table.get(key), _join(where, key))


def _check_keys(
    table: Mapping[str, object], where: str, allowed: frozenset[str], *, required: frozenset[str]
) -> None:
    unknown = sorted(set(table) - allowed)
    if unknown:
        raise ConfigError(f"{where or 'top level'}: unknown keys {', '.join(unknown)}")
    missing = sorted(required - set(table))
    if missing:
        raise ConfigError(f"{where or 'top level'}: missing keys {', '.join(missing)}")


def _nonempty(table: Mapping[str, object], where: str, key: str) -> str:
    value = table.get(key)
    if not isinstance(value, str) or not value:
        raise ConfigError(f"{_join(where, key)}: must be a non-empty string")
    return value


def _matching(table: Mapping[str, object], where: str, key: str, pattern: re.Pattern[str]) -> str:
    value = _nonempty(table, where, key)
    if pattern.fullmatch(value) is None:
        raise ConfigError(f"{_join(where, key)}: {value!r} does not match {pattern.pattern}")
    return value


def _join(where: str, key: str) -> str:
    return f"{where}.{key}" if where else key
