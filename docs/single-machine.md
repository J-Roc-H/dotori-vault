# One PC, two AI runtimes

Use DOTORI even without a second computer or cloud folder. This exercise creates only
synthetic files, publishes one skill and a shared rule into fake runtime directories, and
checks the outputs. It does not install hooks or start either AI runtime.

## Get the files

On Windows, download **Code → Download ZIP** from the repository, extract it, and open
PowerShell in the folder containing the tool directory. Alternatively clone the repository
with Git:

~~~powershell
git clone https://github.com/J-Roc-H/dotori-vault.git
cd dotori-vault
~~~

Use the ZIP path instead if Git is not installed. Keep one shell open. If script execution
is blocked, inspect the downloaded scripts and start a separate process with
`powershell -NoProfile -ExecutionPolicy Bypass` (process only). Do not change system-wide
execution policy.

## 1. Create disposable sources and targets

~~~powershell
if (-not (Test-Path .\tool\scripts\sync-ai-shared.ps1)) { throw 'Open the extracted repository first.' }
$demo = Join-Path $env:TEMP ('dotori-one-' + [guid]::NewGuid().ToString('N'))
$v = "$demo\vault"
$c = "$demo\claude"
$x = "$demo\codex"
New-Item -ItemType Directory -Force "$c\skills", "$x", "$v\skills\demo-check", "$v\source", "$demo\mirror" | Out-Null
@'
---
name: demo-check
description: Check a demo output file.
---
Read the output before reporting a result.
'@ | Set-Content "$v\skills\demo-check\SKILL.md" -Encoding UTF8
'# Working with this person
- Check the output first.' | Set-Content "$v\user-rules.md" -Encoding UTF8
'# Codex only
{{USER_RULES}}' | Set-Content "$v\source\codex-AGENTS.md" -Encoding UTF8
$import = '@' + ($v -replace '\\','/') + '/user-rules.md'
("# Claude only" + [Environment]::NewLine + $import) | Set-Content "$v\source\claude-CLAUDE.md" -Encoding UTF8
$common = @{
  VaultRoot = $v; ClaudeHome = $c; ClaudeRoot = "$demo\claude-root"
  CodexHome = $x; AntigravityHome = "$demo\antigravity"
  MirrorRoot = "$demo\mirror"; MachineKey = 'DEMO-ONE'
}
~~~

## 2. Publish and look at the files

~~~powershell
.\tool\scripts\sync-ai-shared.ps1 -Mode Report @common
.\tool\scripts\sync-ai-shared.ps1 -Mode SealSkill -VaultRoot $v -SkillName demo-check
.\tool\scripts\sync-ai-shared.ps1 -Mode Initialize @common
Get-FileHash "$v\skills\demo-check\SKILL.md", "$c\skills\demo-check\SKILL.md", "$x\skills\demo-check\SKILL.md"
Get-Content "$c\CLAUDE.md", "$x\AGENTS.md"
~~~

Expect three identical skill hashes, a Claude import pointing at the common file, and the
common rule embedded in Codex's rules. Hook checks will warn because the fake runtime
settings do not exist; that is deliberate.

## 3. Change one source and publish again

~~~powershell
Add-Content "$v\user-rules.md" '- Review before changing any file.'
Add-Content "$v\skills\demo-check\SKILL.md" 'Compare the result against the source.'
.\tool\scripts\sync-ai-shared.ps1 -Mode SealSkill -VaultRoot $v -SkillName demo-check
.\tool\scripts\sync-ai-shared.ps1 -Mode Sync @common
Get-FileHash "$v\skills\demo-check\SKILL.md", "$c\skills\demo-check\SKILL.md", "$x\skills\demo-check\SKILL.md"
Get-Content "$v\user-rules.md", "$c\CLAUDE.md", "$x\AGENTS.md"
~~~

The updated skills should match. Codex receives the new rule in its published file;
Claude's router continues to point at the updated shared file. This checks file
publication, not whether a real agent consumed the rule or enforced its behavior.

When finished, remove only the newly generated demo directory:

~~~powershell
Remove-Item -LiteralPath $demo -Recurse -Force
~~~

## Bringing your own rules

Before real installation, read and back up local CLAUDE.md, AGENTS.md, your skills and
agent definitions to a local, non-synced location. Close agent sessions while migrating.
Review the full seed and memory scope first: Initialize can bring existing Claude assets
and native memory into the vault. An approved folder is not approval of every file.

1. Start from the [Report step](../README.md#install-on-your-own-machine), without making changes.
2. Put genuinely common, approved instructions in the vault's user-rules.md.
3. Copy only the Claude-specific parts of your existing CLAUDE.md into
   source/claude-CLAUDE.md and add an import of the vault's user-rules.md (see
   [routing](routing.md)). Preserve any project-specific reference paths.
4. Copy Codex-specific parts of AGENTS.md into source/codex-AGENTS.md and add
   the literal placeholder {{USER_RULES}} on its own line.
5. Copy reviewed skills into skills/<skill-name>/SKILL.md with their supporting files.
   Seal every skill on the author PC using `-Mode SealSkill -VaultRoot <vault> -SkillName <skill-name>` before Sync.
   An identical unsealed copy can be adopted; a differing unsealed or locally changed
   copy is held for manual review. Valid sealed copies can be updated after verification.
   See [sealed skills](hardening.md#2-sealed-skills). Do not assume native memory or agent
   permissions translate across runtimes.
6. Follow the install steps and compare the published files with your backups before
   approving any hook. If you do not want a shared rule source, leave that source absent;
   DOTORI leaves the corresponding local rule file alone.

Treat published rule files as outputs: edit the source, not the output. There is no
automatic safe merge of arbitrary local rules files. If you need a policy-enforced
allowlist or content revocation, do not put sensitive native stores in a shared vault
until that requirement is verified.

Next: [two-machine conflict demo](quickstart.md) or [memory boundaries](memory.md).
