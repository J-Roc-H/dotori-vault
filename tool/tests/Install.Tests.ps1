# The install procedure from README.md, performed literally on whatever machine this runs.
#
# Everything else in tests/ exercises the implementation directly, with paths pointed at a
# scratch tree. That leaves two things nothing had ever executed:
#
#   - the shim at the vault root, which is the entry point the instructions name and the
#     path every session hook is baked with
#   - hook installation into a settings.json that actually exists - the conformance tests
#     deliberately have none, so they cover the skip path and not the writing path, which
#     is the one that edits a file the user depends on
#
# README says the install "has not been run on a genuinely fresh Windows install". On CI
# this runs on a clean runner every commit. That is not the same as a person following the
# words on their own machine - it cannot catch an instruction that is merely confusing -
# but it does mean the steps as written no longer go untested.

BeforeAll {
    # tool/ holds what executes; the repository root above it holds the vaults and docs.
    $global:ToolRoot    = Split-Path -Parent $PSScriptRoot
    $global:ProjectRoot = Split-Path -Parent $global:ToolRoot

    function global:New-FreshMachine([string]$vaultName = 'vault') {
        $root = Join-Path ([IO.Path]::GetTempPath()) ('dotori-install-' + [Guid]::NewGuid().ToString('N'))
        $m = [pscustomobject]@{
            Root       = $root
            Vault      = (Join-Path $root $vaultName)
            ClaudeHome = (Join-Path $root 'claude')
            ClaudeRoot = (Join-Path $root 'claude-root')
            CodexHome  = (Join-Path $root 'codex')
            Antigrav   = (Join-Path $root 'antigravity')
            Mirror     = (Join-Path $root 'mirror')
        }
        foreach ($d in @($m.Vault, $m.ClaudeHome, $m.ClaudeRoot, $m.CodexHome, $m.Antigrav, $m.Mirror)) {
            New-Item -ItemType Directory -Path $d -Force | Out-Null
        }
        # A runtime that has already written its own settings file. The installer refuses to
        # create one - fabricating another tool's config is how you overwrite defaults it
        # has not chosen - so this is the state in which a hook is actually installed.
        [IO.File]::WriteAllText((Join-Path $m.ClaudeHome 'settings.json'),
            '{"model":"opus","hooks":{}}', (New-Object System.Text.UTF8Encoding))
        return $m
    }

    # $extra is passed through as -ExtraWorkspace. Warnings are captured rather than
    # discarded: two of the tests below are about what the run says, not what it writes,
    # and a helper that swallows the warning stream cannot express that.
    function global:Install-Documented($m, [string]$mode, [string]$extra = '') {
        # README step 2: the shim goes to the vault root, the implementation to scripts\,
        # and skills\wrapup\ alongside them.
        Copy-Item (Join-Path $global:ToolRoot 'sync-ai-shared.ps1') $m.Vault -Force
        New-Item -ItemType Directory -Path (Join-Path $m.Vault 'scripts') -Force | Out-Null
        Copy-Item (Join-Path $global:ToolRoot 'scripts\sync-ai-shared.ps1') `
            (Join-Path $m.Vault 'scripts') -Force
        Copy-Item (Join-Path $global:ProjectRoot 'vault_ai\skills') $m.Vault -Recurse -Force

        # README step 3: run it through the shim, which is the path the instructions give
        # and the path every session hook will be baked with.
        $splat = @{
            Mode = $mode; VaultRoot = $m.Vault; ClaudeRoot = $m.ClaudeRoot
            ClaudeHome = $m.ClaudeHome; CodexHome = $m.CodexHome
            AntigravityHome = $m.Antigrav; MirrorRoot = $m.Mirror; MachineKey = 'FRESH-1'
        }
        if ($extra) { $splat['ExtraWorkspace'] = @($extra) }

        $global:LastInstallWarnings = @()
        $global:LastInstallOutput = @()
        # 3>&1 turns warnings into pipeline objects and 6>&1 does the same for Write-Host.
        # Both are captured because two of the tests below are about what the run SAYS -
        # the closing summary as much as the warning - and a helper that discards either
        # stream cannot express that.
        & (Join-Path $m.Vault 'sync-ai-shared.ps1') @splat 3>&1 6>&1 | ForEach-Object {
            if ($_ -is [System.Management.Automation.WarningRecord]) {
                $global:LastInstallWarnings += $_.Message
            } elseif ($_ -is [System.Management.Automation.InformationRecord]) {
                $global:LastInstallOutput += $(if ($_.MessageData) { [string]$_.MessageData } else { [string]$_ })
            }
        }
    }

    $global:InstallRoots = @()
    function global:Register-Install($m) { $global:InstallRoots += $m.Root; return $m }
}

AfterAll {
    foreach ($r in $global:InstallRoots) {
        Remove-Item -LiteralPath $r -Recurse -Force -ErrorAction SilentlyContinue
    }
}

Describe 'The install procedure in README.md, performed literally' {
    It 'looks first without touching anything (step 1)' {
        $m = Register-Install (New-FreshMachine)
        $settings = Join-Path $m.ClaudeHome 'settings.json'
        $before = [IO.File]::ReadAllText($settings)

        Install-Documented $m 'Report'

        # The copies in step 2 are the operator's doing; what matters is that the run
        # itself changed nothing in the runtime it was pointed at.
        [IO.File]::ReadAllText($settings) | Should -Be $before
        (Join-Path $m.Mirror 'machine-id') | Should -Not -Exist
    }

    It 'runs through the shim at the vault root, not just the implementation' {
        # The shim had only ever been checked statically, for parameter parity. Every
        # session hook points at it, and a machine whose hook is broken can never run the
        # sync that would deliver the fix - so it failing silently is unrecoverable.
        $m = Register-Install (New-FreshMachine)
        { Install-Documented $m 'Initialize' } | Should -Not -Throw
        (Join-Path $m.Vault 'sync\sync-log-FRESH-1.md') | Should -Exist
    }

    It 'writes the session hooks into a settings file that already exists' {
        # The conformance tests have no settings.json on purpose, so they cover the skip
        # path. This covers the writing path - the one that edits a file the user relies on.
        $m = Register-Install (New-FreshMachine)
        Install-Documented $m 'Initialize'

        $j = Get-Content -LiteralPath (Join-Path $m.ClaudeHome 'settings.json') -Raw | ConvertFrom-Json
        $commands = @($j.hooks.SessionStart[0].hooks + $j.hooks.Stop[0].hooks |
            ForEach-Object { $_.command })
        ($commands | Where-Object { $_ -match 'dotori-local-runner\.ps1' }).Count | Should -BeGreaterThan 1
        # The hook must point at the shim, never at the implementation: the shim's path is
        # what both machines bake in, and it is the file that must not move.
        foreach ($c in $commands) { $c | Should -Not -Match 'scripts\\sync-ai-shared\.ps1' }
    }

    It 'keeps settings it did not put there' {
        $m = Register-Install (New-FreshMachine)
        Install-Documented $m 'Initialize'
        $j = Get-Content -LiteralPath (Join-Path $m.ClaudeHome 'settings.json') -Raw | ConvertFrom-Json
        $j.model | Should -Be 'opus'
    }

    It 'backs the settings file up before its first edit' {
        # README promises this in the uninstall section, which is where someone goes when
        # they want the original back.
        $m = Register-Install (New-FreshMachine)
        Install-Documented $m 'Initialize'
        @(Get-ChildItem -LiteralPath (Join-Path $m.Mirror 'backups') -Recurse -Filter 'settings.json').Count |
            Should -BeGreaterThan 0
    }

    It 'seeds the vault and publishes the shipped wrapup skill into the runtime' {
        $m = Register-Install (New-FreshMachine)
        Install-Documented $m 'Initialize'

        foreach ($d in @('agents', 'skills', 'memory', 'sync')) {
            (Join-Path $m.Vault $d) | Should -Exist
        }
        # The skill a new installation is told to copy has to arrive where the agent reads
        # it, or the routine the docs point at does not exist on the machine.
        (Join-Path $m.ClaudeHome 'skills\wrapup\SKILL.md') | Should -Exist
    }

    It 'names the backup after your vault, not after the author''s' {
        # This shipped as the literal string 'Vault_AI' - the author's own folder - so
        # anyone else's data was copied into a stranger's directory name, and restoring it
        # would have put the vault back under the wrong name. Nothing tested the backup
        # path, which is how one person's setup stayed disguised as a general one.
        $m = Register-Install (New-FreshMachine 'MyBrain')
        # The backup is only taken when a manifest already exists, so the first run does
        # not produce one. The second is the run under test.
        Install-Documented $m 'Initialize'
        Install-Documented $m 'Initialize'

        $backups = @(Get-ChildItem -LiteralPath $m.Root -Directory -Filter 'MyBrain-backup-*')
        $backups.Count | Should -BeGreaterThan 0
        (Join-Path $backups[0].FullName 'MyBrain') | Should -Exist
        # Names only - the default -VaultRoot still mentions Vault_AI inside the script.
        @(Get-ChildItem -LiteralPath $m.Root -Recurse -Filter '*Vault_AI*').Count | Should -Be 0
    }

    It 'writes nothing outside the vault and the runtimes it was told about' {
        # docs/spec.md section 2: a sibling of the vault is never read and never written.
        # This shipped as a hardcoded '<vault parent>\Vault_Personal' in a variable named
        # after the author - undocumented, dead code for everyone else, and against the
        # rule the same repository states. Nothing tested it, so nothing caught it.
        $m = Register-Install (New-FreshMachine)
        $sibling = Join-Path $m.Root 'Vault_Personal'
        New-Item -ItemType Directory -Path $sibling -Force | Out-Null

        Install-Documented $m 'Initialize'

        @(Get-ChildItem -LiteralPath $sibling -Recurse -Force).Count | Should -Be 0
    }

    It 'publishes into an extra workspace only when told to' {
        $m = Register-Install (New-FreshMachine)
        $ws = Join-Path $m.Root 'another-workspace'
        New-Item -ItemType Directory -Path $ws -Force | Out-Null

        Install-Documented $m 'Initialize' $ws

        (Join-Path $ws '.agents\skills\wrapup\SKILL.md') | Should -Exist
    }

    It 'skips a missing extra workspace instead of failing the run' {
        # Same rule as a missing runtime: this runs at session start and must never take
        # the session down because a folder moved.
        $m = Register-Install (New-FreshMachine)
        $gone = Join-Path $m.Root 'not-there'

        { Install-Documented $m 'Initialize' $gone } | Should -Not -Throw
        (Join-Path $m.Vault 'skills\wrapup\SKILL.md') | Should -Exist
    }

    It 'says so when the vault does not look like a folder that travels' {
        # The scenario this exists for: someone installs into a plain local folder, sees
        # a successful run, and finds out the next morning at the office that nothing
        # crossed over. The script's own comment calls that the worst state it can be in.
        $m = Register-Install (New-FreshMachine)
        Install-Documented $m 'Initialize'

        ($global:LastInstallWarnings -join ' ') | Should -Match 'does not look like a folder'
        [IO.File]::ReadAllText((Join-Path $m.Vault 'sync\sync-log-FRESH-1.md')) |
            Should -Match 'no sync service recognised'
    }

    It 'stays quiet when the vault is inside a recognised sync folder' {
        # The negative half. A check that fires on a correct setup is one people learn to
        # ignore, and then it is worth nothing on the setup that is actually broken.
        $m = Register-Install (New-FreshMachine 'OneDrive\dotori')
        Install-Documented $m 'Initialize'

        ($global:LastInstallWarnings -join ' ') | Should -Not -Match 'does not look like a folder'
        # Match the parenthesised verdict, not the bare word: the vault path itself
        # contains 'OneDrive', so a looser pattern would pass even if the hint failed.
        [IO.File]::ReadAllText((Join-Path $m.Vault 'sync\sync-log-FRESH-1.md')) |
            Should -Match '\(OneDrive\)'
    }

    It 'names actual services instead of saying "a sync service"' {
        # "a sync service" is an abstraction. To a reader whose first language is not
        # English it may not even read as being about the drive they already have, and
        # the script knows twelve of them by name while saying none of them out loud.
        $m = Register-Install (New-FreshMachine)
        Install-Documented $m 'Initialize'

        $w = $global:LastInstallWarnings -join ' '
        $w | Should -Match 'Google Drive'
        $w | Should -Match 'OneDrive'
    }

    It 'repeats the problem in the summary instead of pointing above it' {
        # Initialize prints about forty lines; a default console window holds thirty. The
        # summary used to end with "see the warning above", which by then can refer to
        # something no longer on screen - and it is the one line in the run that most
        # needs reading.
        $m = Register-Install (New-FreshMachine)
        Install-Documented $m 'Initialize'

        $out = $global:LastInstallOutput -join "`n"
        # Cut at the next heading. Everything-after-a-heading is not a section, which is
        # the trap the conformance tests already had to be rescued from.
        $summary = (($out -split 'Between machines')[1] -split 'What it does not do')[0]
        $summary | Should -Match ([regex]::Escape($m.Vault))
        $summary | Should -Match 'Google Drive'
        $summary | Should -Match '\-VaultRoot'
        $out | Should -Not -Match 'see the warning above'
    }

    It 'is idempotent: installing twice reports nothing to do' {
        $m = Register-Install (New-FreshMachine)
        Install-Documented $m 'Initialize'
        Install-Documented $m 'Sync'
        [IO.File]::ReadAllText((Join-Path $m.Vault 'sync\sync-log-FRESH-1.md')) |
            Should -Match 'Memory: pushed 0 / pulled 0 / normalized 0 / conflicts 0'
    }
}

Describe 'The installed memory library' {
    It 'seeds a path from the library through a topic to user rules' {
        $m = Register-Install (New-FreshMachine)
        Install-Documented $m 'Initialize'
        $lib = Join-Path $m.Vault 'memory\library'
        (Get-Content (Join-Path $lib 'README.md') -Raw) | Should -Match 'topics/README\.md'
        (Get-Content (Join-Path $lib 'topics\README.md') -Raw) | Should -Match 'collaboration\.md'
        (Get-Content (Join-Path $lib 'topics\collaboration.md') -Raw) | Should -Match '\.\./\.\./\.\./user-rules\.md'
        (Get-Content (Join-Path $m.Vault 'user-rules.md') -Raw) |
            Should -Match 'memory/library/topics/collaboration\.md'
        (Join-Path $lib 'archive\README.md') | Should -Exist
        @(& (Join-Path $m.Vault 'sync-ai-shared.ps1') -Mode Recall -VaultRoot $m.Vault -Query 'topic').Count |
            Should -Be 0
    }

    It 'adds missing guides and preserves edited rules and memories during Initialize' {
        $m = Register-Install (New-FreshMachine)
        $lib = Join-Path $m.Vault 'memory\library'
        $note = Join-Path $lib 'notes\sample.md'
        $rule = Join-Path $m.Vault 'user-rules.md'
        $guide = Join-Path $lib 'README.md'
        $history = Join-Path $m.Vault 'memory\archive\sample.md'
        New-Item -ItemType Directory (Split-Path $note), (Split-Path $history) -Force | Out-Null
        $originals = @{}
        $originals[$rule] = '# Edited user rules'
        $originals[$guide] = '# Edited library guide'
        $originals[$note] = "---`ntype: library-reading`n---`n# Sample note"
        $originals[$history] = '# Existing historical memory'
        foreach ($path in $originals.Keys) { [IO.File]::WriteAllText($path, $originals[$path]) }

        Install-Documented $m 'Initialize'

        foreach ($path in $originals.Keys) {
            [IO.File]::ReadAllText($path) | Should -BeExactly $originals[$path]
        }
        (Join-Path $lib 'topics\collaboration.md') | Should -Exist
    }

    It 'recalls only opted-in current notes and makes no writes' {
        $m = Register-Install (New-FreshMachine)
        Install-Documented $m 'Initialize'
        $lib = Join-Path $m.Vault 'memory\library'
        $body = "# Sample checklist`n`nOpen the sample checklist before packing."
        $optIn = "---`ntype: library-reading`n---`n"
        [IO.File]::WriteAllText((Join-Path $lib 'notes\sample.md'), ($optIn + $body))
        [IO.File]::WriteAllText((Join-Path $lib 'notes\untagged.md'), $body)
        [IO.File]::WriteAllText((Join-Path $lib 'notes\retired.md'),
            ("---`ntype: library-reading`nstatus: archived`n---`n" + $body))
        [IO.File]::WriteAllText((Join-Path $lib 'archive\sample.md'), ($optIn + $body))
        [IO.File]::WriteAllText((Join-Path $m.Vault 'memory\claude-handoff\sample.md'), ($optIn + $body))
        $log = Join-Path $m.Vault 'sync\sync-log-FRESH-1.md'
        $before = (Get-FileHash -LiteralPath $log).Hash

        $hits = @(& (Join-Path $m.Vault 'sync-ai-shared.ps1') -Mode Recall -VaultRoot $m.Vault -Query 'CHECKLIST sample')

        $hits.Count | Should -Be 1
        $hits[0].Path | Should -Be 'memory/library/notes/sample.md'
        $hits[0].Title | Should -Be 'Sample checklist'
        (Get-FileHash -LiteralPath $log).Hash | Should -Be $before
    }
}
