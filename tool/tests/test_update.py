"""tool/dotori-update.ps1 against a local folder laid out like the published source.

Every path is redirected into a temporary folder; no task is registered.
Run: python -X utf8 tool/tests/test_update.py   (Windows, about a minute)
"""
import hashlib
import json
import os
import subprocess
import sys
import tempfile
import unittest
from concurrent.futures import ThreadPoolExecutor
from pathlib import Path

REPO = Path(__file__).resolve().parents[2]
sys.path.insert(0, str(REPO / "tool/ci"))
FILES = __import__("make-release").FILES
CORE = "tool/scripts/sync-ai-shared.ps1"


class Update(unittest.TestCase):
    def setUp(self):
        self._t = tempfile.TemporaryDirectory(ignore_cleanup_errors=True)
        r = Path(self._t.name)
        self.source, self.home, self.vault = r / "source", r / "home", r / "my vault"
        self.mirror = self.home / ".ai-shared-sync"
        for d in (self.source / "release", self.home / ".claude", self.home / ".codex", self.home / "AppData/Local"):
            d.mkdir(parents=True)
        self.settings = self.home / ".claude/settings.json"
        self.settings.write_text("{}")
        self.publish("a")

    def tearDown(self):
        self._t.cleanup()

    def publish(self, letter, change=None):
        commit, files = letter * 40, []
        for f in FILES:
            data = (REPO / f).read_bytes()
            if change and f in change:
                data = change[f](data)
            target = self.source / commit / f
            target.parent.mkdir(parents=True, exist_ok=True)
            target.write_bytes(data)
            files.append({"path": f, "sha256": hashlib.sha256(data).hexdigest()})
        (self.source / "release/release.json").write_text(json.dumps({"schema": 1, "commit": commit, "files": files}))

    def run_update(self, *args, script=REPO / "tool/dotori-update.ps1"):
        env = dict(os.environ, USERPROFILE=str(self.home), LOCALAPPDATA=str(self.home / "AppData/Local"), DOTORI_REHEARSAL="1")
        p = subprocess.run(["powershell", "-NoProfile", "-ExecutionPolicy", "Bypass", "-File", str(script), *args],
                           capture_output=True, stdin=subprocess.DEVNULL, env=env, timeout=170)
        return p.returncode, (p.stdout + p.stderr).decode("utf-8", "replace")

    def install(self, *more):
        rc, out = self.run_update("-VaultRoot", str(self.vault), "-Source", str(self.source), *more)
        self.assertEqual(rc, 0, out)
        return out

    def scheduled(self):
        """Exactly what the task runs: the local copy, with nothing but -Scheduled."""
        rc, out = self.run_update("-Scheduled", script=self.mirror / "dotori-update.ps1")
        return rc, out, json.loads((self.mirror / "dotori-update.json").read_text(encoding="utf-8"))

    @staticmethod
    def marked(data):
        return data + b"\r\n# newer\r\n"

    @staticmethod
    def broken(data):
        return data.replace(b"$ErrorActionPreference = 'Stop'", b"$ErrorActionPreference = 'Stop'; throw 'BROKEN'", 1)

    def test_one_command_installs_and_a_quiet_check_changes_nothing(self):
        out = self.install()
        self.assertIn("keeps itself current", out)
        self.assertTrue((self.vault / "scripts/sync-ai-shared.ps1").exists())
        self.assertIn("dotori-local-runner.ps1", self.settings.read_text(encoding="utf-8"))
        self.assertTrue((self.home / ".claude/skills/wrapup/SKILL.md").exists())
        before = self.settings.read_bytes()
        rc, out, s = self.scheduled()
        self.assertEqual((rc, out, s["result"]), (0, "", "current"))
        self.assertEqual(self.settings.read_bytes(), before)

    def test_new_version_arrives_without_anyone_doing_anything(self):
        self.install()
        settings = self.settings.read_bytes()
        self.publish("b", {CORE: self.marked, "tool/dotori-update.ps1": self.marked})
        rc, out, s = self.scheduled()
        self.assertEqual((rc, out, s["result"], s["commit"]), (0, "", "updated", "b" * 40))
        for f in (self.vault / "scripts/sync-ai-shared.ps1", self.mirror / "dotori-local-core.ps1", self.mirror / "dotori-update.ps1"):
            self.assertIn("# newer", f.read_text(encoding="utf-8-sig"), f)
        self.assertEqual(self.settings.read_bytes(), settings)

    def test_broken_version_is_refused_and_the_old_one_stays(self):
        self.install()
        core = (self.vault / "scripts/sync-ai-shared.ps1").read_bytes()
        local = (self.mirror / "dotori-local-core.ps1").read_bytes()
        self.publish("c", {CORE: self.broken})
        rc, out, s = self.scheduled()
        self.assertEqual((rc, s["result"], s["rejected"], s["commit"]), (1, "failed", "c" * 40, "a" * 40))
        self.assertEqual((self.vault / "scripts/sync-ai-shared.ps1").read_bytes(), core)
        self.assertEqual((self.mirror / "dotori-local-core.ps1").read_bytes(), local)
        rc, out, s = self.scheduled()
        self.assertEqual((rc, s["result"]), (0, "kept-previous"))
        self.publish("d", {CORE: self.marked})
        rc, out, s = self.scheduled()
        self.assertEqual((rc, s["result"], s["commit"], s["rejected"]), (0, "updated", "d" * 40, ""))

    def test_version_that_fails_only_on_the_real_vault_is_rolled_back(self):
        self.install()
        kept = {f: f.read_bytes() for f in (self.vault / "scripts/sync-ai-shared.ps1", self.mirror / "dotori-local-core.ps1", self.mirror / "dotori-local-runner.ps1")}
        self.publish("e", {CORE: lambda d: d + b"\r\nif ($MachineKey -ne 'REHEARSAL') { throw 'ONLY HERE' }\r\n"})
        rc, out, s = self.scheduled()
        self.assertEqual((rc, s["result"], s["rejected"], s["commit"]), (1, "failed", "e" * 40, "a" * 40))
        for f, data in kept.items():
            self.assertEqual(f.read_bytes(), data, f)

    def test_file_that_does_not_match_its_hash_is_refused(self):
        self.install()
        self.publish("f", {CORE: self.marked})
        (self.source / ("f" * 40) / CORE).write_bytes(b"something else")
        rc, out, s = self.scheduled()
        self.assertEqual((rc, s["result"], s["commit"]), (1, "failed", "a" * 40))
        self.assertNotIn(b"something else", (self.vault / "scripts/sync-ai-shared.ps1").read_bytes())

    def test_choices_made_at_install_survive_updates(self):
        self.install("-NoHooks", "-SharedOnly")
        mine = self.vault / "skills/wrapup/SKILL.md"
        mine.write_text(mine.read_text(encoding="utf-8") + "\nmine\n", encoding="utf-8")
        self.publish("b", {CORE: self.marked})
        rc, out, s = self.scheduled()
        self.assertEqual((rc, s["result"]), (0, "updated"))
        self.assertEqual(self.settings.read_text(), "{}")
        self.assertIn("mine", mine.read_text(encoding="utf-8"))

    def test_automatic_updates_can_be_declined(self):
        self.assertIn("Automatic updates are off", self.install("-NoAutoUpdate"))
        self.publish("b", {CORE: self.marked})
        rc, out, s = self.scheduled()
        self.assertEqual((rc, out, s["commit"]), (0, "", "a" * 40))
        self.install()
        self.assertIn("# newer", (self.vault / "scripts/sync-ai-shared.ps1").read_text(encoding="utf-8-sig"))
        self.assertFalse(json.loads((self.mirror / "dotori-update.json").read_text(encoding="utf-8"))["auto"])


def main():
    names = ["Update." + n for n in unittest.defaultTestLoader.getTestCaseNames(Update)]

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
