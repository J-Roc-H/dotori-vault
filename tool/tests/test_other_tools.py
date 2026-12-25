"""AI tools other than Claude Code, Codex and Antigravity, connected by a row, not by code.

Everything runs in a temporary folder. Run: python -X utf8 tool/tests/test_other_tools.py
"""
import ctypes
import json
import os
import shutil
import subprocess
import sys
import tempfile
import unittest
from concurrent.futures import ThreadPoolExecutor
from pathlib import Path

REPO = Path(__file__).resolve().parents[2]


def short(path):
    """The 8.3 spelling Windows itself uses for TEMP under longer account names."""
    buffer = ctypes.create_unicode_buffer(1024)
    ctypes.windll.kernel32.GetShortPathNameW(str(path), buffer, 1024)
    return Path(buffer.value or path)


class Tools(unittest.TestCase):
    def setUp(self):
        self._t = tempfile.TemporaryDirectory(ignore_cleanup_errors=True)
        r = Path(self._t.name)
        self.home, self.vault = r / "home", r / "vault"
        (self.home / ".claude").mkdir(parents=True)
        (self.home / ".claude/settings.json").write_text("{}")
        (self.vault / "scripts").mkdir(parents=True)
        shutil.copy(REPO / "tool/scripts/sync-ai-shared.ps1", self.vault / "scripts")
        shutil.copytree(REPO / "vault_ai/skills/wrapup", self.vault / "skills/wrapup")
        self.run_core("Initialize")
        (self.vault / "source").mkdir(exist_ok=True)
        (self.vault / "source/common-AGENTS.md").write_text("# Rules\nshared line\n\n{{USER_RULES}}\n", encoding="utf-8")

    def tearDown(self):
        self._t.cleanup()

    def run_core(self, mode="Sync"):
        env = dict(os.environ, USERPROFILE=str(self.home), LOCALAPPDATA=str(self.home / "local"))
        for k in ("GROK_HOME", "KIMI_CODE_HOME"):
            env.pop(k, None)
        p = subprocess.run(["powershell", "-NoProfile", "-ExecutionPolicy", "Bypass", "-File", str(self.vault / "scripts/sync-ai-shared.ps1"),
                            "-Mode", mode, "-VaultRoot", str(self.vault), "-NoHooks"], capture_output=True, stdin=subprocess.DEVNULL, env=env, timeout=170)
        out = (p.stdout + p.stderr).decode("utf-8", "replace")
        self.assertEqual(p.returncode, 0, out)
        return out

    def log(self):
        return "\n".join(p.read_text(encoding="utf-8-sig") for p in (self.vault / "sync").glob("sync-log-*.md"))

    def text(self, path):
        return (self.home / path).read_text(encoding="utf-8")

    def test_listed_tools_are_connected_without_duplicate_skills(self):
        for d in (".cursor", ".grok", ".kimi-code"):
            (self.home / d).mkdir()
        self.run_core()
        for f in (".agents/AGENTS.md", ".grok/rules/dotori.md"):
            self.assertIn("shared line", self.text(f))
            self.assertIn("Working", (self.vault / "user-rules.md").read_text(encoding="utf-8"))
            self.assertNotIn("{{USER_RULES", self.text(f))
        self.assertTrue((self.home / ".kimi-code/skills/wrapup/SKILL.md").exists())
        self.assertFalse((self.home / ".cursor/skills").exists())
        self.assertFalse((self.home / ".grok/skills").exists())
        self.assertFalse((self.home / ".qwen").exists())
        command = json.loads(self.text(".cursor/hooks.json"))["hooks"]["sessionStart"][0]["command"]
        p = subprocess.run(["powershell", "-NoProfile", "-Command", "'{}' | " + command], capture_output=True)
        self.assertIn("shared line", json.loads(p.stdout)["additional_context"])

    def test_short_path_names_work(self):
        (self.home / ".kimi-code").mkdir()
        deep = self.home.parent / "a longer folder name"
        deep.mkdir()
        self.home, self.vault = (Path(shutil.move(p, deep / p.name)) for p in (self.home, self.vault))
        if "~" not in str(short(deep)):
            self.skipTest("8.3 names are off on this drive")
        self.home, self.vault = short(deep) / "home", short(deep) / "vault"
        (self.home / ".claude/skills/wrapup/SKILL.md").unlink(missing_ok=True)
        shutil.rmtree(self.home / ".claude/skills", ignore_errors=True)
        out = self.run_core()
        self.assertNotIn("Held skill bundle", out)
        self.assertTrue((self.home / ".claude/skills/wrapup/SKILL.md").exists())
        self.assertTrue((self.home / ".kimi-code/skills/wrapup/SKILL.md").exists())

    def test_without_a_rules_source_nothing_is_written_as_rules(self):
        (self.vault / "source/common-AGENTS.md").unlink()
        (self.home / ".cursor").mkdir()
        self.run_core()
        self.assertFalse((self.home / ".agents").exists())
        self.assertEqual(list((self.home / ".cursor").iterdir()), [])

    def test_own_rules_text_is_kept(self):
        f = self.home / ".config/opencode/AGENTS.md"
        f.parent.mkdir(parents=True)
        f.write_text("mine\n")
        self.run_core()
        self.run_core()
        t = f.read_text(encoding="utf-8")
        self.assertTrue(t.startswith("mine\n"))
        self.assertEqual(t.count("shared line"), 1)

    def test_unknown_tool_is_connected_reported_and_then_listed(self):
        (self.home / ".newbot/skills").mkdir(parents=True)
        (self.home / ".plain").mkdir()
        self.run_core()
        self.assertTrue((self.home / ".newbot/skills/wrapup/SKILL.md").exists())
        self.assertIn("[CHECK] ~/.newbot looks like an AI tool", self.log())
        self.assertEqual(list((self.home / ".plain").iterdir()), [])
        (self.vault / "config").mkdir(exist_ok=True)
        (self.vault / "config/runtimes.json").write_text(json.dumps({"schema": 1, "runtimes": [
            {"id": "newbot", "home": "~/.newbot", "rules": "BOT.md", "skills": "skills"}, {"id": "bad", "home": "~/../x", "rules": "y.md"}]}))
        self.run_core()
        self.assertNotIn("looks like an AI tool", self.log())
        self.assertIn("shared line", self.text(".newbot/BOT.md"))
        self.assertIn('row "bad"', self.log())
        self.assertEqual(list(self.home.parent.rglob("y.md")), [])

    def test_broken_file_of_one_tool_is_left_alone(self):
        for d in (".cursor", ".grok"):
            (self.home / d).mkdir()
        (self.home / ".cursor/hooks.json").write_text("{ broken")
        self.run_core()
        self.assertEqual(self.text(".cursor/hooks.json"), "{ broken")
        self.assertIn("AI tool not connected - cursor", self.log())
        self.assertTrue((self.home / ".grok/rules/dotori.md").exists())


def main():
    names = ["Tools." + n for n in unittest.defaultTestLoader.getTestCaseNames(Tools)]

    def one(name):
        p = subprocess.run([sys.executable, "-X", "utf8", __file__, name], capture_output=True, text=True, encoding="utf-8")
        return name, p.returncode, p.stderr
    with ThreadPoolExecutor(4) as pool:
        results = list(pool.map(one, names))
    for name, rc, err in results:
        print("ok  " if rc == 0 else "FAIL", name)
        if rc:
            print(err)
            if os.environ.get("GITHUB_ACTIONS"):  # readable on the run page without opening the log
                print("::error title=" + name + "::" + err[-1500:].replace("%", "%25").replace("\r", "").replace("\n", "%0A"))
    return 1 if any(r[1] for r in results) else 0


if __name__ == "__main__":
    if len(sys.argv) > 1:
        unittest.main()
    sys.exit(main())
