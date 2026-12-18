import copy
import importlib
import json
import sys
import tempfile
import unittest
from pathlib import Path

PACKAGE_ROOT = Path(__file__).resolve().parents[1] / ".local" / "share" / "linear-agents"
sys.path.insert(0, str(PACKAGE_ROOT))

config = importlib.import_module("linear_agents.config")

BASE = {
    "team_key": "ENG",
    "boxes": {
        "mini": {"max_sessions": 2, "memory_max": "4G", "whisper_model": "ggml-small.bin", "hub_url": "https://hub.example:8445"},
    },
    "allowed_user_ids": ["user-1"],
    "projects": {
        "api": {"boxes": ["mini"], "loopback_ports": [], "repos": {"main": {"repo": "owner/api", "offload": False}}},
    },
    "fallback_delay_s": 60,
}


class ConfigTest(unittest.TestCase):
    def load(self, hub_url: str) -> str:
        data = copy.deepcopy(BASE)
        data["boxes"]["mini"]["hub_url"] = hub_url
        with tempfile.TemporaryDirectory() as folder:
            path = Path(folder) / "projects.json"
            path.write_text(json.dumps(data), encoding="utf-8")
            loaded: str = config.load_config(path).boxes["mini"].hub_url
            return loaded

    def test_repo_projects_file_loads_with_the_tailnet_hub_address(self) -> None:
        loaded = config.load_config(PACKAGE_ROOT / "projects.json")
        self.assertEqual(loaded.boxes["mini"].hub_url, "http://100.115.222.79:8445")
        self.assertEqual(loaded.boxes["openclaw"].hub_url, "http://127.0.0.1:3391")

    def test_plain_http_is_accepted_only_for_loopback_and_tailnet_addresses(self) -> None:
        self.assertEqual(self.load("http://127.0.0.1:3391"), "http://127.0.0.1:3391")
        self.assertEqual(self.load("http://100.64.0.1:8445/"), "http://100.64.0.1:8445")
        self.assertEqual(self.load("https://hub.example:8445"), "https://hub.example:8445")
        for url in ("http://192.168.1.10:8445", "http://100.128.0.1:8445", "http://hub.example:8445", "ftp://127.0.0.1:21"):
            with self.subTest(url=url), self.assertRaises(config.ConfigError):
                self.load(url)


if __name__ == "__main__":
    unittest.main()
