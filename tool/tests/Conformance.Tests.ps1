# The conformance check from docs/spec.md section 10, executed rather than described.
#
# Every path the script touches is a parameter, so two machines sharing one vault can be
# simulated in a temp tree: one shared VaultRoot standing in for the cloud folder, and a
# separate ClaudeHome / CodexHome / AntigravityHome / MirrorRoot per machine. Nothing here
# touches the real environment, and -MachineKey supplies the identity that would otherwise
# come from the computer name.
#
# These are end-to-end: the script runs to completion each time and the assertions read
# the log and the files it produced. That is the point - the unit tests in Wave0.Tests.ps1
# pin individual functions, this pins the behaviour two implementations have to agree on.

BeforeAll {
    $global:RealScript = Join-Path (Split-Path -Parent $PSScriptRoot) 'scripts\sync-ai-shared.ps1'

    function global:New-Machine([string]$root, [string]$name) {
        $m = Join-Path $root $name
        foreach ($sub in @('claude\agents', 'claude\skills', 'claude\projects\proj\memory',
                           'codex', 'antigravity', 'mirror', 'claude-root')) {
            New-Item -ItemType Directory -Path (Join-Path $m $sub) -Force | Out-Null
        }
        return [pscustomobject]@{
            Name       = $name
            Key        = $name.ToUpper()
            ClaudeHome = (Join-Path $m 'claude')
            ClaudeRoot = (Join-Path $m 'claude-root')
            CodexHome  = (Join-Path $m 'codex')
            Antigrav   = (Join-Path $m 'antigravity')
            Mirror     = (Join-Path $m 'mirror')
            MemoryDir  = (Join-Path $m 'claude\projects\proj\memory')
        }
    }

    function global:Invoke-Sync($machine, [string]$vault, [string]$mode = 'Sync', [string]$keyOverride) {
        $key = if ($keyOverride) { $keyOverride } else { $machine.Key }
        & $global:RealScript -Mode $mode -VaultRoot $vault `
            -ClaudeRoot $machine.ClaudeRoot -ClaudeHome $machine.ClaudeHome `
            -CodexHome $machine.CodexHome -AntigravityHome $machine.Antigrav `
            -MirrorRoot $machine.Mirror -MachineKey $key `
            -WarningAction SilentlyContinue 3>$null | Out-Null
    }

    # Taking everything after a heading is not a section: it runs to the end of the log and
    # swallows every heading below it, so a name appearing legitimately further down reads
    # as a match here. That is a false pass while a section happens to be last and a false
    # failure the moment one is added after it - which is what the promotion sections did.
    function global:Get-LogSection([string]$log, [string]$heading) {
        $parts = ($log -split ([regex]::Escape('## ' + $heading)))
        if ($parts.Count -lt 2) { return '' }
        return ($parts[1] -split '(?m)^## ')[0]
    }

    function global:Get-SyncLog($machine, [string]$vault) {
        $p = Join-Path $vault ('sync\sync-log-' + $machine.Key + '.md')
        if (-not (Test-Path -LiteralPath $p)) { return '' }
        return [IO.File]::ReadAllText($p)
    }

    function global:New-Memory([string]$dir, [string]$name, [string]$body,
            [string]$status = 'active', [string]$evidence = '[]', [string]$promotedTo = '') {
        # Absence is the whole meaning of "not promoted", so the line is emitted only when
        # there is a destination. Writing an empty promotedTo would be a different claim.
        $promotionLine = $(if ($promotedTo) { "`n  promotedTo: $promotedTo" } else { '' })
        $text = @"
---
name: $name
description: fixture $name
metadata:
  node_type: memory
  type: reference
  status: $status
  agent: test
  evidence: $evidence$promotionLine
  modified: 2026-01-20T14:30:00.000Z
---

$body
"@
        # LF only, no BOM: the encoding-only case needs a known starting point.
        [IO.File]::WriteAllText((Join-Path $dir "$name.md"),
            ($text -replace "`r`n", "`n"), (New-Object System.Text.UTF8Encoding))
    }

    function global:New-Workspace {
        $root = Join-Path ([IO.Path]::GetTempPath()) ('dotori-conf-' + [Guid]::NewGuid().ToString('N'))
        $vault = Join-Path $root 'vault'
        New-Item -ItemType Directory -Path $vault -Force | Out-Null
        [IO.File]::WriteAllText((Join-Path $vault 'memory-policy.json'), '{"claude":true,"codex":true,"retired":[]}')
        $a = New-Machine $root 'machine-a'
        $b = New-Machine $root 'machine-b'
        return [pscustomobject]@{ Root = $root; Vault = $vault; A = $a; B = $b }
    }

    # A 'function global:' does not share the test file's $script: scope, so the list of
    # directories to clean up has to be global too.
    $global:Workspaces = @()
    function global:Register-Workspace($w) { $global:Workspaces += $w.Root; return $w }
}

AfterAll {
    foreach ($r in $global:Workspaces) {
        Remove-Item -LiteralPath $r -Recurse -Force -ErrorAction SilentlyContinue
    }
}

Describe 'Conformance: idempotence' {
    It 'reports nothing to do on the second run' {
        $w = Register-Workspace (New-Workspace)
        New-Memory $w.A.MemoryDir 'mem-one' 'first body'

        Invoke-Sync $w.A $w.Vault 'Initialize'
        Invoke-Sync $w.A $w.Vault 'Sync'

        Get-SyncLog $w.A $w.Vault |
            Should -Match 'Memory: pushed 0 / pulled 0 / normalized 0 / conflicts 0'
    }
}

Describe 'Native memory reconciliation' {
    It 'remembers an explicit primary project for later hook runs' {
        $w = Register-Workspace (New-Workspace)
        New-Memory $w.A.MemoryDir 'primary' 'selected'
        $other = Join-Path $w.A.ClaudeHome 'projects\newer\memory'
        New-Item -ItemType Directory -Path $other -Force | Out-Null
        New-Memory $other 'secondary' 'newer'
        & $global:RealScript -Mode Sync -VaultRoot $w.Vault -ClaudeHome $w.A.ClaudeHome `
            -ClaudeRoot $w.A.ClaudeRoot -CodexHome $w.A.CodexHome -AntigravityHome $w.A.Antigrav `
            -MirrorRoot $w.A.Mirror -MachineKey $w.A.Key -MemoryProject 'proj' -WarningAction SilentlyContinue | Out-Null
        [IO.File]::ReadAllText((Join-Path $w.A.Mirror 'memory-project.txt')) | Should -Be 'proj'
        Invoke-Sync $w.A $w.Vault
        (Get-SyncLog $w.A $w.Vault) | Should -Match 'projects\\proj\\memory \(explicit -MemoryProject\)'
    }

    It 'does not persist a proposed primary project during Report' {
        $w = Register-Workspace (New-Workspace)
        & $global:RealScript -Mode Report -VaultRoot $w.Vault -ClaudeHome $w.A.ClaudeHome `
            -ClaudeRoot $w.A.ClaudeRoot -CodexHome $w.A.CodexHome -AntigravityHome $w.A.Antigrav `
            -MirrorRoot $w.A.Mirror -MachineKey $w.A.Key -MemoryProject 'proj' -WarningAction SilentlyContinue | Out-Null
        (Join-Path $w.A.Mirror 'memory-project.txt') | Should -Not -Exist
    }

    It 'preserves recursive Codex memory and excludes received Claude data and git internals' {
        $w = Register-Workspace (New-Workspace)
        $native = Join-Path $w.A.CodexHome 'memories'
        foreach ($sub in @('rollout_summaries', '.git', 'claude-handoff', 'claude-handoff-archive')) {
            New-Item -ItemType Directory -Path (Join-Path $native $sub) -Force | Out-Null
        }
        [IO.File]::WriteAllText((Join-Path $native 'MEMORY.md'), 'native index')
        [IO.File]::WriteAllText((Join-Path $native 'rollout_summaries\sample.md'), 'native evidence')
        [IO.File]::WriteAllText((Join-Path $native '.git\private.md'), 'not memory')
        [IO.File]::WriteAllText((Join-Path $native 'claude-handoff\received.md'), 'received')
        [IO.File]::WriteAllText((Join-Path $native 'claude-handoff-archive\received.md'), 'received')
        Invoke-Sync $w.A $w.Vault
        $mirror = Join-Path $w.Vault ('memory\codex-handoff\' + $w.A.Key)
        [IO.File]::ReadAllText((Join-Path $mirror 'MEMORY.md')) | Should -Be 'native index'
        [IO.File]::ReadAllText((Join-Path $mirror 'rollout_summaries\sample.md')) | Should -Be 'native evidence'
        (Join-Path $mirror '.git') | Should -Not -Exist
        (Join-Path $mirror 'claude-handoff') | Should -Not -Exist
        (Join-Path $mirror 'claude-handoff-archive') | Should -Not -Exist
        (Get-SyncLog $w.A $w.Vault) | Should -Match 'no-status=0'
        Invoke-Sync $w.B $w.Vault
        (Join-Path $w.B.CodexHome 'memories\rollout_summaries\sample.md') | Should -Not -Exist
    }

    It 'restores a missing native file and propagates a one-sided edit with the explicit machine key' {
        $w = Register-Workspace (New-Workspace)
        $native = Join-Path $w.A.CodexHome 'memories'
        New-Item -ItemType Directory -Path $native -Force | Out-Null
        $local = Join-Path $native 'note.md'
        [IO.File]::WriteAllText($local, 'first')
        Invoke-Sync $w.A $w.Vault
        $mirror = Join-Path $w.Vault ('memory\codex-handoff\' + $w.A.Key + '\note.md')
        [IO.File]::WriteAllText($local, 'second')
        Invoke-Sync $w.A $w.Vault
        [IO.File]::ReadAllText($mirror) | Should -Be 'second'
        Remove-Item -LiteralPath $local -Force
        Invoke-Sync $w.A $w.Vault
        [IO.File]::ReadAllText($local) | Should -Be 'second'
        Invoke-Sync $w.A $w.Vault
        (Get-SyncLog $w.A $w.Vault) | Should -Match 'Codex memory: pushed 0 / pulled 0 / normalized 0 / conflicts 0'
    }

    It 'keeps both native edits and the old baseline after repeated conflicting runs' {
        $w = Register-Workspace (New-Workspace)
        $native = Join-Path $w.A.CodexHome 'memories'
        New-Item -ItemType Directory -Path $native -Force | Out-Null
        $local = Join-Path $native 'note.md'
        [IO.File]::WriteAllText($local, 'base')
        Invoke-Sync $w.A $w.Vault
        $relative = 'memory\codex-handoff\' + $w.A.Key + '\note.md'
        $mirror = Join-Path $w.Vault $relative
        $manifest = Join-Path $w.Vault ('sync\sync-manifest-' + $w.A.Key + '.json')
        $before = ([IO.File]::ReadAllText($manifest) | ConvertFrom-Json).files | Where-Object relative -eq $relative
        [IO.File]::WriteAllText($local, 'local edit')
        [IO.File]::WriteAllText($mirror, 'shared edit')
        1..2 | ForEach-Object { Invoke-Sync $w.A $w.Vault }
        [IO.File]::ReadAllText($local) | Should -Be 'local edit'
        [IO.File]::ReadAllText($mirror) | Should -Be 'shared edit'
        (Get-SyncLog $w.A $w.Vault) | Should -Match 'Conflicts: 1'
        $after = ([IO.File]::ReadAllText($manifest) | ConvertFrom-Json).files | Where-Object relative -eq $relative
        $after.shared | Should -Be $before.shared
        $after.codex | Should -Be $before.codex
    }

    It 'normalizes encoding-only native edits without hiding content edits' {
        $w = Register-Workspace (New-Workspace)
        $native = Join-Path $w.A.CodexHome 'memories'
        New-Item -ItemType Directory -Path $native -Force | Out-Null
        $local = Join-Path $native 'note.md'
        [IO.File]::WriteAllText($local, "same`nbody", (New-Object Text.UTF8Encoding($false)))
        Invoke-Sync $w.A $w.Vault
        $mirror = Join-Path $w.Vault ('memory\codex-handoff\' + $w.A.Key + '\note.md')
        [IO.File]::WriteAllText($local, "same`nnew", (New-Object Text.UTF8Encoding($false)))
        [IO.File]::WriteAllText($mirror, "same`r`nnew", (New-Object Text.UTF8Encoding($true)))
        Invoke-Sync $w.A $w.Vault
        (Get-SyncLog $w.A $w.Vault) | Should -Match 'Codex memory: pushed 0 / pulled 0 / normalized 1 / conflicts 0'
        (Get-FileHash -LiteralPath $local).Hash | Should -Be (Get-FileHash -LiteralPath $mirror).Hash
    }

    It 'archives non-primary Claude projects without flattening their indexes' {
        $w = Register-Workspace (New-Workspace)
        $other = Join-Path $w.A.ClaudeHome 'projects\other\memory'
        New-Item -ItemType Directory -Path $other -Force | Out-Null
        New-Memory $other 'same-name' 'other project'
        New-Memory $w.A.MemoryDir 'same-name' 'primary project'
        [IO.File]::WriteAllText((Join-Path $other 'MEMORY.md'), 'other index')
        [IO.File]::WriteAllText((Join-Path $w.A.MemoryDir 'MEMORY.md'), 'primary index')
        & $global:RealScript -Mode Sync -VaultRoot $w.Vault -ClaudeHome $w.A.ClaudeHome `
            -ClaudeRoot $w.A.ClaudeRoot -CodexHome $w.A.CodexHome -AntigravityHome $w.A.Antigrav `
            -MirrorRoot $w.A.Mirror -MachineKey $w.A.Key -MemoryProject 'proj' -WarningAction SilentlyContinue | Out-Null
        $archive = Join-Path $w.Vault ('memory\claude-handoff-archive\' + $w.A.Key + '\other')
        [IO.File]::ReadAllText((Join-Path $archive 'same-name.md')) | Should -Match 'other project'
        [IO.File]::ReadAllText((Join-Path $archive 'MEMORY.md')) | Should -Be 'other index'
        [IO.File]::ReadAllText((Join-Path $w.Vault 'memory\claude-handoff\same-name.md')) | Should -Match 'primary project'
        (Join-Path $w.Vault 'memory\claude-handoff\MEMORY.md') | Should -Not -Exist
        (Join-Path $w.Vault ('memory\claude-handoff\MEMORY-' + $w.A.Key + '.md')) | Should -Exist
        (Join-Path $w.A.MemoryDir 'other.md') | Should -Not -Exist
    }

    It 'selects the newest memory file rather than the alphabetically first project' {
        $w = Register-Workspace (New-Workspace)
        New-Memory $w.A.MemoryDir 'older' 'old'
        (Get-Item -LiteralPath (Join-Path $w.A.MemoryDir 'older.md')).LastWriteTime = [datetime]'2020-01-01'
        $other = Join-Path $w.A.ClaudeHome 'projects\zz-newer\memory'
        New-Item -ItemType Directory -Path $other -Force | Out-Null
        New-Memory $other 'newer' 'new'
        Invoke-Sync $w.A $w.Vault
        (Get-SyncLog $w.A $w.Vault) | Should -Match 'zz-newer\\memory \(newest memory file\)'
        (Join-Path $w.Vault 'memory\claude-handoff\newer.md') | Should -Exist
    }
}

Describe 'Shared Codex rules publication' {
    It 'backs up existing rules and publishes once from an explicit source' {
        $w = Register-Workspace (New-Workspace)
        $sourceDir = Join-Path $w.Vault 'source'
        New-Item -ItemType Directory -Path $sourceDir -Force | Out-Null
        $source = Join-Path $sourceDir 'codex-AGENTS.md'
        $out = Join-Path $w.A.CodexHome 'AGENTS.md'
        [IO.File]::WriteAllText($source, 'shared rules')
        [IO.File]::WriteAllText($out, 'previous rules')
        Invoke-Sync $w.A $w.Vault
        [IO.File]::ReadAllText($out) | Should -Be 'shared rules'
        $backups = @(Get-ChildItem -LiteralPath (Join-Path $w.A.Mirror 'backups') -Filter AGENTS.md -Recurse)
        $backups.Count | Should -Be 1
        [IO.File]::ReadAllText($backups[0].FullName) | Should -Be 'previous rules'
        (Get-SyncLog $w.A $w.Vault) | Should -Match 'Codex AGENTS.md: republished'
        $stamp = (Get-Item -LiteralPath $out).LastWriteTimeUtc
        Invoke-Sync $w.A $w.Vault
        (Get-Item -LiteralPath $out).LastWriteTimeUtc | Should -Be $stamp
    }

    It 'leaves existing Codex rules alone when there is no shared source' {
        $w = Register-Workspace (New-Workspace)
        $out = Join-Path $w.A.CodexHome 'AGENTS.md'
        [IO.File]::WriteAllText($out, 'my rules')
        Invoke-Sync $w.A $w.Vault
        [IO.File]::ReadAllText($out) | Should -Be 'my rules'
    }

    It 'puts the text of user-rules.md where the source has {{USER_RULES}}' {
        # A line telling a runtime to read user-rules.md was not followed in blind tests;
        # the text it receives at session start was. The body nests under the host section.
        $w = Register-Workspace (New-Workspace)
        $sourceDir = Join-Path $w.Vault 'source'
        New-Item -ItemType Directory -Path $sourceDir -Force | Out-Null
        $utf8 = New-Object System.Text.UTF8Encoding($false)
        [IO.File]::WriteAllText((Join-Path $w.Vault 'user-rules.md'), "# Working with this person`n`n## Questions`n`n- Ask only at real forks.`n", $utf8)
        [IO.File]::WriteAllText((Join-Path $sourceDir 'codex-AGENTS.md'), "# Rules`n`n## Person`n`n> from {{USER_RULES_STAMP}}`n`n{{USER_RULES}}`n", $utf8)
        Invoke-Sync $w.A $w.Vault
        $text = [IO.File]::ReadAllText((Join-Path $w.A.CodexHome 'AGENTS.md'))
        $text | Should -Match '(?m)^### Questions'
        $text | Should -Match 'Ask only at real forks\.'
        $text | Should -Match '> from user-rules\.md \('
        $text | Should -Not -Match '\{\{USER_RULES'
        $text | Should -Not -Match '(?m)^# Working with this person'
    }
}

Describe 'Antigravity rules publication' {
    It 'publishes a global plugin, skips identical content, and backs up on change' {
        $w = Register-Workspace (New-Workspace)
        $sourceDir = Join-Path $w.Vault 'source'
        New-Item -ItemType Directory -Path $sourceDir -Force | Out-Null
        $source = Join-Path $sourceDir 'antigravity-GEMINI.md'
        $plugin = Join-Path $w.A.Antigrav 'plugins\dotori'
        $out = Join-Path $plugin 'rules\AGENTS.md'
        $backupDir = Join-Path $w.A.Mirror 'backups'
        [IO.File]::WriteAllText($source, 'agy rules v1')

        Invoke-Sync $w.A $w.Vault
        (Join-Path $plugin 'plugin.json') | Should -Exist
        [IO.File]::ReadAllText((Join-Path $plugin 'plugin.json')) | Should -Match '"name": "dotori"'
        [IO.File]::ReadAllText($out) | Should -Be 'agy rules v1'
        (Get-SyncLog $w.A $w.Vault) | Should -Match 'Antigravity plugin: published'

        $stamp = (Get-Item -LiteralPath $out).LastWriteTimeUtc
        Invoke-Sync $w.A $w.Vault
        (Get-Item -LiteralPath $out).LastWriteTimeUtc | Should -Be $stamp
        (Get-SyncLog $w.A $w.Vault) | Should -Match 'Antigravity plugin: unchanged or no shared source'

        Start-Sleep -Seconds 1   # backup folders are named to the second
        [IO.File]::WriteAllText($source, 'agy rules v2')
        Invoke-Sync $w.A $w.Vault
        [IO.File]::ReadAllText($out) | Should -Be 'agy rules v2'
        $texts = @(Get-ChildItem -LiteralPath $backupDir -Filter AGENTS.md -Recurse |
            ForEach-Object { [IO.File]::ReadAllText($_.FullName) })
        $texts | Should -Contain 'agy rules v1'
    }

    It 'leaves a GEMINI.md from an older version alone' {
        # It may be hand-written. Nothing here can tell, so nothing here deletes it.
        $w = Register-Workspace (New-Workspace)
        $sourceDir = Join-Path $w.Vault 'source'
        New-Item -ItemType Directory -Path $sourceDir -Force | Out-Null
        [IO.File]::WriteAllText((Join-Path $sourceDir 'antigravity-GEMINI.md'), 'agy rules')
        $legacy = Join-Path (Split-Path (Split-Path $w.A.Antigrav)) 'GEMINI.md'
        [IO.File]::WriteAllText($legacy, 'my old rules')
        Invoke-Sync $w.A $w.Vault 'Initialize'
        [IO.File]::ReadAllText($legacy) | Should -Be 'my old rules'
    }

    It 'publishes nothing when Antigravity is not installed' {
        $w = Register-Workspace (New-Workspace)
        $sourceDir = Join-Path $w.Vault 'source'
        New-Item -ItemType Directory -Path $sourceDir -Force | Out-Null
        [IO.File]::WriteAllText((Join-Path $sourceDir 'antigravity-GEMINI.md'), 'agy rules')
        Remove-Item -LiteralPath $w.A.Antigrav -Recurse -Force
        { Invoke-Sync $w.A $w.Vault } | Should -Not -Throw
        $w.A.Antigrav | Should -Not -Exist
        (Get-SyncLog $w.A $w.Vault) | Should -Match 'Antigravity plugin: not installed'
    }
}

Describe 'Install check' {
    It 'is written to the log by Initialize, and not by Sync' {
        # Sync runs after every turn; the check asks Codex for its hook list and takes
        # seconds, so it belongs to Initialize, like installing the hooks does.
        $w = Register-Workspace (New-Workspace)
        Invoke-Sync $w.A $w.Vault 'Initialize'
        $section = Get-LogSection (Get-SyncLog $w.A $w.Vault) 'Install check'
        $section | Should -Match '\[(OK|CHECK|--)\] Claude'
        $section | Should -Match '\[(OK|CHECK|TODO|--)\] Codex'
        $section | Should -Match '\[(OK|CHECK|TODO|--)\] Antigravity'
        $section | Should -Match '(Nothing left to do\.|\d+ to do, \d+ to check\.)'

        Invoke-Sync $w.A $w.Vault
        (Get-SyncLog $w.A $w.Vault) | Should -Not -Match '## Install check'
    }

    It 'names the Codex hook approval when Codex has no hooks file yet' {
        $w = Register-Workspace (New-Workspace)
        Invoke-Sync $w.A $w.Vault 'Initialize'
        $section = Get-LogSection (Get-SyncLog $w.A $w.Vault) 'Install check'
        $section | Should -Match '\[CHECK\] Codex: no hooks\.json'
    }
}

Describe 'Shared Claude router publication' {
    It 'leaves an existing Claude router alone when there is no shared source' {
        $w = Register-Workspace (New-Workspace)
        $out = Join-Path $w.A.ClaudeHome 'CLAUDE.md'
        [IO.File]::WriteAllText($out, 'my router')
        Invoke-Sync $w.A $w.Vault
        [IO.File]::ReadAllText($out) | Should -Be 'my router'
        (Get-SyncLog $w.A $w.Vault) | Should -Match 'Claude CLAUDE.md: unchanged or no shared source'
    }

    It 'publishes from an explicit source, skips identical content, and backs up on change' {
        $w = Register-Workspace (New-Workspace)
        $sourceDir = Join-Path $w.Vault 'source'
        New-Item -ItemType Directory -Path $sourceDir -Force | Out-Null
        $source = Join-Path $sourceDir 'claude-CLAUDE.md'
        $out = Join-Path $w.A.ClaudeHome 'CLAUDE.md'
        $backupDir = Join-Path $w.A.Mirror 'backups'
        [IO.File]::WriteAllText($source, 'shared router v1')
        [IO.File]::WriteAllText($out, 'previous router')

        Invoke-Sync $w.A $w.Vault
        [IO.File]::ReadAllText($out) | Should -Be 'shared router v1'
        (Get-SyncLog $w.A $w.Vault) | Should -Match 'Claude CLAUDE.md: republished'
        $backups = @(Get-ChildItem -LiteralPath $backupDir -Filter CLAUDE.md -Recurse)
        $backups.Count | Should -Be 1
        [IO.File]::ReadAllText($backups[0].FullName) | Should -Be 'previous router'

        $stamp = (Get-Item -LiteralPath $out).LastWriteTimeUtc
        Invoke-Sync $w.A $w.Vault
        (Get-Item -LiteralPath $out).LastWriteTimeUtc | Should -Be $stamp
        (Get-SyncLog $w.A $w.Vault) | Should -Match 'Claude CLAUDE.md: unchanged or no shared source'
        @(Get-ChildItem -LiteralPath $backupDir -Filter CLAUDE.md -Recurse).Count | Should -Be 1

        Start-Sleep -Seconds 1   # backup folders are named to the second
        [IO.File]::WriteAllText($source, 'shared router v2')
        Invoke-Sync $w.A $w.Vault
        [IO.File]::ReadAllText($out) | Should -Be 'shared router v2'
        $texts = @(Get-ChildItem -LiteralPath $backupDir -Filter CLAUDE.md -Recurse |
            ForEach-Object { [IO.File]::ReadAllText($_.FullName) })
        $texts | Should -Contain 'shared router v1'
    }

    It 'publishes into a fresh Claude home with no previous router and no backup' {
        $w = Register-Workspace (New-Workspace)
        $sourceDir = Join-Path $w.Vault 'source'
        New-Item -ItemType Directory -Path $sourceDir -Force | Out-Null
        [IO.File]::WriteAllText((Join-Path $sourceDir 'claude-CLAUDE.md'), 'shared router')
        $out = Join-Path $w.A.ClaudeHome 'CLAUDE.md'
        if (Test-Path -LiteralPath $out) { Remove-Item -LiteralPath $out -Force }
        Invoke-Sync $w.A $w.Vault
        [IO.File]::ReadAllText($out) | Should -Be 'shared router'
        $backupDir = Join-Path $w.A.Mirror 'backups'
        if (Test-Path -LiteralPath $backupDir) {
            @(Get-ChildItem -LiteralPath $backupDir -Filter CLAUDE.md -Recurse).Count | Should -Be 0
        }
    }
}

Describe 'Conformance: propagation' {
    It 'carries a single-character edit from one machine to the other' {
        $w = Register-Workspace (New-Workspace)
        New-Memory $w.A.MemoryDir 'mem-one' 'body v1'

        Invoke-Sync $w.A $w.Vault 'Initialize'
        Invoke-Sync $w.B $w.Vault 'Initialize'      # B pulls the memory
        (Join-Path $w.B.MemoryDir 'mem-one.md') | Should -Exist

        # One character changes on A.
        New-Memory $w.A.MemoryDir 'mem-one' 'body v2'
        Invoke-Sync $w.A $w.Vault
        Invoke-Sync $w.B $w.Vault

        [IO.File]::ReadAllText((Join-Path $w.B.MemoryDir 'mem-one.md')) | Should -Match 'body v2'
    }
}

Describe 'Conformance: real conflict' {
    It 'reports a conflict and modifies neither side' {
        $w = Register-Workspace (New-Workspace)
        New-Memory $w.A.MemoryDir 'mem-one' 'shared start'
        Invoke-Sync $w.A $w.Vault 'Initialize'
        Invoke-Sync $w.B $w.Vault 'Initialize'

        # Genuinely different edits on both machines.
        New-Memory $w.A.MemoryDir 'mem-one' 'edited on A'
        New-Memory $w.B.MemoryDir 'mem-one' 'edited on B'
        Invoke-Sync $w.A $w.Vault                    # A pushes its version

        $vaultCopy = Join-Path $w.Vault 'memory\claude-handoff\mem-one.md'
        $before = [IO.File]::ReadAllText($vaultCopy)
        $localB = Join-Path $w.B.MemoryDir 'mem-one.md'
        $beforeB = [IO.File]::ReadAllText($localB)

        Invoke-Sync $w.B $w.Vault                    # B sees both sides changed

        Get-SyncLog $w.B $w.Vault | Should -Match 'conflicts 1'
        [IO.File]::ReadAllText($vaultCopy) | Should -Be $before
        [IO.File]::ReadAllText($localB)    | Should -Be $beforeB
    }
}

Describe 'Conformance: encoding-only difference' {
    It 'converges the bytes without reporting a conflict' {
        $w = Register-Workspace (New-Workspace)
        New-Memory $w.A.MemoryDir 'mem-one' 'same text both sides'
        Invoke-Sync $w.A $w.Vault 'Initialize'
        Invoke-Sync $w.B $w.Vault 'Initialize'

        # Both sides "change", but only in line endings and a BOM - no decision exists.
        $localB = Join-Path $w.B.MemoryDir 'mem-one.md'
        $text = [IO.File]::ReadAllText($localB)
        [IO.File]::WriteAllText($localB, ($text -replace "`n", "`r`n"),
            (New-Object System.Text.UTF8Encoding $true))
        $vaultCopy = Join-Path $w.Vault 'memory\claude-handoff\mem-one.md'
        # Same text, BOM added: differs from baseline in bytes, identical in content.
        [IO.File]::WriteAllText($vaultCopy, $text, (New-Object System.Text.UTF8Encoding $true))

        Invoke-Sync $w.B $w.Vault

        $log = Get-SyncLog $w.B $w.Vault
        $log | Should -Match 'conflicts 0'
        $log | Should -Match 'normalized [1-9]'
    }
}

Describe 'Conformance: private per-machine files' {
    It 'never lets one machine write the other machine manifest, log or index' {
        $w = Register-Workspace (New-Workspace)
        New-Memory $w.A.MemoryDir 'mem-one' 'body'
        Invoke-Sync $w.A $w.Vault 'Initialize'

        $aFiles = @(
            (Join-Path $w.Vault ('sync\sync-manifest-' + $w.A.Key + '.json')),
            (Join-Path $w.Vault ('sync\sync-log-' + $w.A.Key + '.md')),
            (Join-Path $w.Vault ('memory\claude-handoff\MEMORY-' + $w.A.Key + '.md'))
        )
        $before = @{}
        foreach ($f in $aFiles) {
            if (Test-Path -LiteralPath $f) { $before[$f] = (Get-FileHash -LiteralPath $f).Hash }
        }
        $before.Count | Should -BeGreaterThan 0

        New-Memory $w.B.MemoryDir 'mem-two' 'from B'
        Invoke-Sync $w.B $w.Vault 'Initialize'
        Invoke-Sync $w.B $w.Vault 'Sync'

        foreach ($f in $before.Keys) {
            (Get-FileHash -LiteralPath $f).Hash | Should -Be $before[$f]
        }
    }
}

Describe 'Conformance: machine key collision' {
    It 'stops rather than adopting another machine baseline' {
        $w = Register-Workspace (New-Workspace)
        New-Memory $w.A.MemoryDir 'mem-one' 'body'
        Invoke-Sync $w.A $w.Vault 'Initialize'

        # B forced onto A's key: different installation, same filenames.
        { Invoke-Sync $w.B $w.Vault 'Sync' $w.A.Key } | Should -Throw -ExpectedMessage '*collision*'
    }
}

Describe 'Publication reaches every installed runtime' {
    It 'converts an agent to Codex TOML with its description intact' {
        # T4 end to end: a plain-scalar description used to arrive empty, and the failure
        # was only visible on a machine whose agents were not written in folded style.
        $w = Register-Workspace (New-Workspace)
        $agent = @"
---
name: example-reviewer
description: Reviews a draft against the project standards before it ships.
---

You verify. You do not implement.
"@
        [IO.File]::WriteAllText((Join-Path $w.A.ClaudeHome 'agents\example-reviewer.md'),
            $agent, (New-Object System.Text.UTF8Encoding))

        Invoke-Sync $w.A $w.Vault 'Initialize'

        $toml = Join-Path $w.A.CodexHome 'agents\example-reviewer.toml'
        $toml | Should -Exist
        $text = [IO.File]::ReadAllText($toml)
        $text | Should -Match 'description = "Reviews a draft against the project standards before it ships\."'
        $text | Should -Not -Match 'tools ='
    }

    It 'seeds user-rules.md once and never overwrites the maintained copy' {
        # The file every runtime reads for how to work with this person. A re-run of
        # Initialize that reseeded it would silently erase every correction made since.
        $w = Register-Workspace (New-Workspace)
        Invoke-Sync $w.A $w.Vault 'Initialize'

        $path = Join-Path $w.Vault 'user-rules.md'
        $path | Should -Exist
        [IO.File]::ReadAllText($path) | Should -Match '## How to edit this file'
        [IO.File]::ReadAllText((Join-Path $w.Vault 'shared-rules.md')) | Should -Match 'user-rules\.md'

        $maintained = "# Working with this person`n`n## Questions`n`n- Ask only at real forks.`n"
        [IO.File]::WriteAllText($path, $maintained, (New-Object System.Text.UTF8Encoding($false)))
        Invoke-Sync $w.A $w.Vault 'Initialize'
        [IO.File]::ReadAllText($path) | Should -Be $maintained
    }

    It 'skips a missing runtime instead of failing the run (invariant 6)' {
        $w = Register-Workspace (New-Workspace)
        Remove-Item -LiteralPath $w.A.CodexHome -Recurse -Force
        { Invoke-Sync $w.A $w.Vault 'Initialize' } | Should -Not -Throw
        Get-SyncLog $w.A $w.Vault | Should -Not -BeNullOrEmpty
    }
}

Describe 'Report mode writes nothing' {
    It 'leaves every file and directory exactly as it found them' {
        # The whole value of a pre-flight report is that you can trust it not to act. That
        # is only worth claiming if something checks it, so this lists the entire tree
        # before and after - the runtime homes and the mirror included, not just the vault.
        $w = Register-Workspace (New-Workspace)
        New-Memory $w.A.MemoryDir 'mem-one' 'body'
        $settings = Join-Path $w.A.ClaudeHome 'settings.json'
        [IO.File]::WriteAllText($settings, '{"hooks":{}}', (New-Object System.Text.UTF8Encoding))

        function Get-Snapshot([string]$root) {
            Get-ChildItem -LiteralPath $root -Recurse -Force |
                ForEach-Object { $_.FullName + '|' + $(if ($_.PSIsContainer) { 'dir' } else { $_.Length }) } |
                Sort-Object
        }
        $before = @(Get-Snapshot $w.Root)
        $before.Count | Should -BeGreaterThan 0

        Invoke-Sync $w.A $w.Vault 'Report'

        (@(Get-Snapshot $w.Root) -join "`n") | Should -Be ($before -join "`n")
        [IO.File]::ReadAllText($settings) | Should -Be '{"hooks":{}}'
    }

    It 'names the settings file it would edit and the hook it would add' {
        $w = Register-Workspace (New-Workspace)
        $out = & $global:RealScript -Mode Report -VaultRoot $w.Vault `
            -ClaudeRoot $w.A.ClaudeRoot -ClaudeHome $w.A.ClaudeHome `
            -CodexHome $w.A.CodexHome -AntigravityHome $w.A.Antigrav `
            -MirrorRoot $w.A.Mirror -MachineKey $w.A.Key `
            -WarningAction SilentlyContinue 6>&1 | Out-String

        # Collapse whitespace before matching. Write-Host output captured through the
        # information stream is wrapped at the console width, which split "-Mode Sync"
        # across a line break and failed an assertion about behaviour that was correct.
        # The report's job is to name these things, not to lay them out on one line.
        $flat = ($out -replace '\s+', ' ')
        $flat | Should -Match 'settings\.json'
        $flat | Should -Match 'dotori-local-runner\.ps1'
        $flat | Should -Match ([regex]::Escape($w.A.Key))
    }

    It 'does not create the machine fingerprint file' {
        # It lives outside the vault and is generated on first real run; a report that
        # created it would have quietly made the machine "already installed".
        $w = Register-Workspace (New-Workspace)
        Invoke-Sync $w.A $w.Vault 'Report'
        (Join-Path $w.A.Mirror 'machine-id') | Should -Not -Exist
    }
}

Describe 'Counting the conventions the docs insist on' {
    It 'names a memory claiming verified with no evidence' {
        # docs/memory.md and spec.md section 5: reaching verified requires named
        # evidence, and inference is not evidence. Nothing counted it, so the rule that
        # decides whether a status means anything was the one rule with no counter.
        $w = Register-Workspace (New-Workspace)
        New-Memory $w.A.MemoryDir 'honest-one' 'body' 'verified' "['docs/spec.md']"
        New-Memory $w.A.MemoryDir 'unbacked-one' 'body' 'verified' '[]'
        New-Memory $w.A.MemoryDir 'plain-one' 'body' 'active' '[]'

        Invoke-Sync $w.A $w.Vault 'Initialize'

        # Assert against one section, not the whole log: a name can legitimately appear in
        # another section for another reason, and a whole-log negative would then be
        # testing the log's layout rather than the counter's judgement.
        $log = Get-SyncLog $w.A $w.Vault
        $log | Should -Match 'unevidenced=1'
        $section = Get-LogSection $log 'Claimed verified without evidence'
        $section | Should -Match 'unbacked-one'
        $section | Should -Not -Match 'honest-one'
        $section | Should -Not -Match 'plain-one'
    }

    It 'does not count active as needing evidence' {
        # active is the honest resting place for something you have not checked. Demanding
        # evidence there would push people to claim verified instead, which is backwards.
        $w = Register-Workspace (New-Workspace)
        New-Memory $w.A.MemoryDir 'plain-one' 'body' 'active' '[]'
        Invoke-Sync $w.A $w.Vault 'Initialize'
        Get-SyncLog $w.A $w.Vault | Should -Match 'unevidenced=0'
    }

    It 'counts a promotion without disturbing the memory lifecycle status' {
        # The finding this test exists for: promotion used to be a status value, so a
        # durable memory accepted into the human vault stopped being able to say it was
        # durable. Both axes must survive on the same file.
        $w = Register-Workspace (New-Workspace)
        New-Memory $w.A.MemoryDir 'crossed-over' 'body' 'durable' "['docs/spec.md']" '02_Dev/note.md'
        New-Memory $w.A.MemoryDir 'stayed-put' 'body' 'durable' "['docs/spec.md']"

        Invoke-Sync $w.A $w.Vault 'Initialize'

        $log = Get-SyncLog $w.A $w.Vault
        $log | Should -Match 'Promoted: 1 memory'
        # Still counted as durable. If promotion had replaced the status this would be 1.
        $log | Should -Match 'durable=2'
        $section = Get-LogSection $log 'Promoted into the human vault'
        $section | Should -Match 'crossed-over'
        $section | Should -Not -Match 'stayed-put'
    }

    It 'requires evidence for a promotion the same way it does for a status' {
        # docs/candidates.md demands a verified finding before anything is promoted, so a
        # promotion claim with an empty evidence list is the same broken claim as a bare
        # verified. active alone would not be counted - the promotion is what pulls it in.
        # Fixture names must not be substrings of one another: -Not -Match is a substring
        # test, so naming these 'unbacked-promotion' and 'backed-promotion' made the
        # negative assertion impossible to pass no matter what the script did.
        $w = Register-Workspace (New-Workspace)
        New-Memory $w.A.MemoryDir 'bare-promotion' 'body' 'active' '[]' '02_Dev/note.md'
        New-Memory $w.A.MemoryDir 'evidenced-promotion' 'body' 'active' "['docs/spec.md']" '02_Dev/other.md'

        Invoke-Sync $w.A $w.Vault 'Initialize'

        $log = Get-SyncLog $w.A $w.Vault
        $log | Should -Match 'unevidenced=1'
        $section = Get-LogSection $log 'Claimed verified without evidence'
        $section | Should -Match 'bare-promotion'
        $section | Should -Not -Match 'evidenced-promotion'
    }

    It 'keeps evidence-checking the legacy promoted status and lists it for migration' {
        # Dropping 'promoted' from the evidence check when it left the enum would have
        # exempted exactly the memories the rule was written for. Silent exemption is the
        # failure mode this asserts against - the listing alone is not enough.
        $w = Register-Workspace (New-Workspace)
        New-Memory $w.A.MemoryDir 'old-spelling' 'body' 'promoted' '[]'

        Invoke-Sync $w.A $w.Vault 'Initialize'

        $log = Get-SyncLog $w.A $w.Vault
        $log | Should -Match 'Legacy promoted status: 1 memory'
        $log | Should -Match 'unevidenced=1'
        (Get-LogSection $log 'Legacy promoted status') | Should -Match 'old-spelling'
        (Get-LogSection $log 'Claimed verified without evidence') | Should -Match 'old-spelling'
        # It has no promotedTo, so it is not a promotion yet - that is the migration.
        $log | Should -Match 'Promoted: 0 memory'
    }

    It 'names a handoff that has been sitting too long' {
        # docs/handoff.md: deleting one is the completion signal, and a pile of finished-
        # but-present handoffs makes the whole list untrustworthy. Only new ones were
        # reported, so the pile the document warns about could build up unwatched.
        $w = Register-Workspace (New-Workspace)
        $dir = Join-Path $w.Vault 'handoff'
        New-Item -ItemType Directory -Path $dir -Force | Out-Null
        $old = Join-Path $dir 'handoff-machine-b-old-2026-01-01.md'
        $new = Join-Path $dir 'handoff-machine-b-new-2026-08-29.md'
        [IO.File]::WriteAllText($old, 'stale', (New-Object System.Text.UTF8Encoding))
        [IO.File]::WriteAllText($new, 'fresh', (New-Object System.Text.UTF8Encoding))
        (Get-Item $old).LastWriteTime = (Get-Date).AddDays(-40)

        Invoke-Sync $w.A $w.Vault 'Initialize'

        # Both files are new to this machine, so both appear under "New handoff files".
        # The question here is which one the STALE section names, so read that section.
        $log = Get-SyncLog $w.A $w.Vault
        $log | Should -Match 'Handoffs older than 14 days: 1'
        $section = Get-LogSection $log 'Handoffs left in place'
        $section | Should -Match 'handoff-machine-b-old'
        $section | Should -Not -Match 'handoff-machine-b-new'
    }

    It 'names a candidate nobody has decided on' {
        # docs/candidates.md gives this folder four criteria and a human approval gate, and
        # nothing read it at all - a queue whose whole purpose is review, with no way to say
        # it was not being reviewed.
        $w = Register-Workspace (New-Workspace)
        $dir = Join-Path $w.Vault 'candidates'
        New-Item -ItemType Directory -Path $dir -Force | Out-Null
        $old = Join-Path $dir 'promote-me.md'
        [IO.File]::WriteAllText($old, 'candidate', (New-Object System.Text.UTF8Encoding))
        [IO.File]::WriteAllText((Join-Path $dir 'just-arrived.md'), 'new',
            (New-Object System.Text.UTF8Encoding))
        (Get-Item $old).LastWriteTime = (Get-Date).AddDays(-30)

        Invoke-Sync $w.A $w.Vault 'Initialize'

        $log = Get-SyncLog $w.A $w.Vault
        $log | Should -Match 'Candidates waiting over 14 days: 1'
        $section = Get-LogSection $log 'Candidates waiting for a decision'
        $section | Should -Match 'promote-me'
        $section | Should -Not -Match 'just-arrived'
    }

    It 'reports the size of each rules file without failing on it' {
        # docs/routing.md budgets the router at roughly 30 lines because every task pays to
        # read it. "Roughly" is the document's word, so this reports a number for a person
        # to judge - a build that failed on line 31 of a soft budget is a check nobody keeps.
        $w = Register-Workspace (New-Workspace)
        $dir = Join-Path $w.Vault 'source'
        New-Item -ItemType Directory -Path $dir -Force | Out-Null
        [IO.File]::WriteAllLines((Join-Path $dir 'claude-CLAUDE.md'), (1..40 | ForEach-Object { "line $_" }))

        { Invoke-Sync $w.A $w.Vault 'Initialize' } | Should -Not -Throw

        Get-SyncLog $w.A $w.Vault | Should -Match 'claude-CLAUDE\.md=40'
    }
}

Describe 'Deletions are not propagated (invariant 2)' {
    It 'restores a memory deleted locally rather than removing it from the vault' {
        $w = Register-Workspace (New-Workspace)
        New-Memory $w.A.MemoryDir 'mem-one' 'body'
        Invoke-Sync $w.A $w.Vault 'Initialize'

        Remove-Item -LiteralPath (Join-Path $w.A.MemoryDir 'mem-one.md') -Force
        Invoke-Sync $w.A $w.Vault

        (Join-Path $w.A.MemoryDir 'mem-one.md') | Should -Exist
        (Join-Path $w.Vault 'memory\claude-handoff\mem-one.md') | Should -Exist
    }
}
