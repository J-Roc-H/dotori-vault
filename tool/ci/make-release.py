"""Describe the current commit for tool/dotori-update.ps1: commit id and file hashes.

Hashes come from the committed blobs, which is what installations download, not from the
working tree, whose line endings depend on the machine.
"""
import hashlib
import json
import subprocess
import sys

FILES = [
    "tool/sync-ai-shared.ps1",
    "tool/scripts/sync-ai-shared.ps1",
    "tool/dotori-update.ps1",
    "vault_ai/skills/wrapup/SKILL.md",
    "vault_ai/skills/wrapup/_dotori-bundle.json",
]


def git(*args):
    return subprocess.run(["git", *args], check=True, stdout=subprocess.PIPE).stdout


def describe():
    commit = git("rev-parse", "HEAD").decode().strip()
    files = [{"path": f, "sha256": hashlib.sha256(git("cat-file", "blob", "HEAD:" + f)).hexdigest()} for f in FILES]
    return {"schema": 1, "commit": commit, "files": files}


if __name__ == "__main__":
    with open(sys.argv[1], "w", encoding="utf-8", newline="\n") as out:
        json.dump(describe(), out, indent=2)
        out.write("\n")
