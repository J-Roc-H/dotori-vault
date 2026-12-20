# Two simulated PCs, on a path you can delete

The point of this page is to let you watch DOTORI work **without touching your real setup**.
Everything below happens inside one scratch folder. Delete it at the end and your machine is
exactly as it was.

You need Windows and PowerShell 5.1. Fake runtime directories are enough for this demo;
it does not launch the agent runtimes. For just one PC, start with the [short demo](single-machine.md).

Download and extract the repository with GitHub's **Code → Download ZIP**, or clone it
with Git. Open PowerShell in the extracted repository (the folder containing `tool`).
If local execution policy blocks scripts, the existing installer examples use a separate
PowerShell process with `powershell -NoProfile -ExecutionPolicy Bypass` (process only;
review the downloaded scripts first). Keep the same shell open through all steps. If you stop partway, start again in a new scratch
folder rather than repeating Initialize on a partially edited demo.

---

## 1. Look before anything runs (1 minute)

```powershell
$demo = Join-Path $env:TEMP ('dotori-demo-' + [guid]::NewGuid().ToString('N'))
if (-not (Test-Path .\tool\sync-ai-shared.ps1)) { throw 'Open PowerShell in the extracted repository first.' }
powershell -NoProfile -ExecutionPolicy Bypass -File .\tool\sync-ai-shared.ps1 `
  -Mode Report -VaultRoot "$demo\vault" `
  -MirrorRoot "$demo\local"
```

This writes nothing. It tells you which runtimes it found, where things would go, and —
the part worth reading — which settings files it would edit and the exact hook line it
would add.

Note what it says about your **real** `settings.json`. You have not agreed to anything yet.

---

## 2. Build a scratch machine (2 minutes)

Rather than pointing at your real runtime folders, make fake ones. Every path is a
parameter, so nothing here is a special test mode — it is the ordinary install, aimed
somewhere disposable.

```powershell
$a    = "$demo\machine-a"
mkdir "$a\claude\agents", "$a\claude\skills", "$a\claude\projects\demo\memory", `
      "$a\codex", "$a\antigravity", "$a\local", "$demo\vault" -Force | Out-Null
```

Give it one portable agent and one synthetic memory. Explicitly allow the temporary Claude memory store:

```powershell
'{"claude":true,"codex":false,"retired":[]}' | Set-Content "$demo\vault\memory-policy.json" -Encoding UTF8
@'
---
name: demo-reviewer
description: Checks a draft against the project standards before it ships.
---

You verify. You do not implement.
'@ | Set-Content "$a\claude\agents\demo-reviewer.md" -Encoding UTF8

@'
---
name: demo-lesson
description: Check the output folder before theorising about an output bug
metadata:
  node_type: memory
  type: feedback
  status: active
  agent: demo
  modified: 2026-01-20T14:30:00.000Z
---

Open the real output folder before forming a hypothesis.
'@ | Set-Content "$a\claude\projects\demo\memory\demo-lesson.md" -Encoding UTF8
```

---

## 3. Install into the scratch tree (1 minute)

```powershell
$common = @{
  VaultRoot = "$demo\vault"; ClaudeHome = "$a\claude"; ClaudeRoot = "$a\claude-root"
  CodexHome = "$a\codex";    AntigravityHome = "$a\antigravity"
  MirrorRoot = "$a\local";   MachineKey = 'DEMO-A'
}
.\tool\scripts\sync-ai-shared.ps1 -Mode Initialize @common
```

No hook is installed, because there is no `settings.json` in the scratch runtime folder —
and the script refuses to fabricate one. That is the designed behaviour, and it warns
rather than pretending it succeeded.

**Look at what happened:**

```powershell
Get-Content "$demo\vault\sync\sync-log-DEMO-A.md"
Get-Content "$a\codex\agents\demo-reviewer.toml"
```

The agent you wrote as Markdown has been converted to the format the other runtime expects,
with description and instructions intact. Add `tools: Read, Glob` to a Claude definition
and DOTORI will hold Codex publication, because a Claude tool allowlist cannot be translated
into an equivalent enforceable Codex restriction.

---

## 4. Add a second machine (3 minutes)

This is the case the whole design exists for. Same vault, different everything else.

```powershell
$b = "$demo\machine-b"
mkdir "$b\claude\agents", "$b\claude\skills", "$b\claude\projects\demo\memory", `
      "$b\codex", "$b\antigravity", "$b\local" -Force | Out-Null

$commonB = @{
  VaultRoot = "$demo\vault"; ClaudeHome = "$b\claude"; ClaudeRoot = "$b\claude-root"
  CodexHome = "$b\codex";    AntigravityHome = "$b\antigravity"
  MirrorRoot = "$b\local";   MachineKey = 'DEMO-B'
}
.\tool\scripts\sync-ai-shared.ps1 -Mode Initialize @commonB

Get-ChildItem "$b\claude\projects\demo\memory"
```

Machine B now has the memory machine A wrote, and its own agent copy — without either
machine reading the other's sync state.

---

## 5. Watch it refuse to guess (2 minutes)

Edit the same memory differently on both machines, then sync both:

```powershell
Add-Content "$a\claude\projects\demo\memory\demo-lesson.md" "`nEdited on A."
Add-Content "$b\claude\projects\demo\memory\demo-lesson.md" "`nEdited on B."

.\tool\scripts\sync-ai-shared.ps1 -Mode Sync @common
.\tool\scripts\sync-ai-shared.ps1 -Mode Sync @commonB

Get-Content "$demo\vault\sync\sync-log-DEMO-B.md"
```

The log reports a conflict and lists the path. **Neither file was modified.** It will stay
that way until you resolve it — no automatic merge, no last-writer-wins.

## 6. Resolve and verify (2 minutes)

Stop editing both copies while deciding. For this synthetic file only, keep both versions
in the scratch directory outside the vault, then explicitly compose the agreed text.
Never overwrite a real memory without reviewing and backing up both copies.

```powershell
$localB = "$b\claude\projects\demo\memory\demo-lesson.md"
$shared = "$demo\vault\memory\claude-handoff\demo-lesson.md"
Copy-Item $localB "$demo\before-resolution-B.md"
Copy-Item $shared "$demo\before-resolution-shared.md"
Get-Content "$demo\before-resolution-shared.md", "$demo\before-resolution-B.md"
$merged = (Get-Content -LiteralPath $shared -Raw) + "`r`nEdited on B."
[IO.File]::WriteAllText($localB, $merged, [Text.Encoding]::UTF8)
Copy-Item $localB $shared -Force
.\tool\scripts\sync-ai-shared.ps1 -Mode Sync @commonB
.\tool\scripts\sync-ai-shared.ps1 -Mode Sync @common
.\tool\scripts\sync-ai-shared.ps1 -Mode Sync @commonB
Get-FileHash $localB, $shared, "$a\claude\projects\demo\memory\demo-lesson.md"
Get-Content "$demo\vault\sync\sync-log-DEMO-B.md"
```

Expect identical hashes for the three memory files and no conflict for `demo-lesson.md`.
If they differ, stop; keep the backup copies. No automatic merge is performed. In a real
multi-PC vault, first pause further edits and ensure the transport has finished replicating
before syncing the peers again. See [Sync](sync.md#resolving-a-real-conflict).

Try the collision guard too, which prevents two machines from quietly sharing an identity:

```powershell
$collision = $commonB.Clone()
$collision.MachineKey = 'DEMO-A'
.\tool\scripts\sync-ai-shared.ps1 -Mode Sync @collision
```

It stops with an error instead of adopting machine A's baseline.

---

## 7. Delete it (10 seconds)

```powershell
Remove-Item -LiteralPath $demo -Recurse -Force
```

Nothing outside that folder was touched. No hooks were installed, no settings file edited,
nothing left in your real vault or runtime folders.

---

## What you just saw

| | |
|---|---|
| One source, many runtimes | Markdown agent converted to another runtime's format automatically |
| Two machines, one folder | Memory crossed over without either reading the other's state |
| Conflicts stop, they do not merge | The one case where guessing loses work |
| Identity is checked, not assumed | Two machines cannot silently share one key |

If you want this for real, go back to [the install steps](../README.md#install-on-your-own-machine) — starting
with `-Mode Report`, same as here, but pointed at your actual folders.

**It is worth doing this on a single machine even if you only have one.** Two agent
runtimes sharing one set of skills and agent definitions is most of the value, and it does
not need a second computer.
