BeforeAll {
    $script:Impl = Join-Path (Split-Path -Parent $PSScriptRoot) 'scripts\sync-ai-shared.ps1'
    $script:Shim = Join-Path (Split-Path -Parent $PSScriptRoot) 'sync-ai-shared.ps1'
    function New-ReviewFixture {
        $root = Join-Path ([IO.Path]::GetTempPath()) ('dotori-review-' + [guid]::NewGuid().ToString('N'))
        $cfg = @{VaultRoot="$root\vault";ClaudeHome="$root\claude";ClaudeRoot="$root\project";CodexHome="$root\codex";AntigravityHome="$root\absent";MirrorRoot="$root\mirror";MachineKey='REVIEW'}
        New-Item -ItemType Directory -Path $cfg.VaultRoot,"$($cfg.ClaudeHome)\agents","$($cfg.ClaudeHome)\skills\private",$cfg.CodexHome,$cfg.ClaudeRoot -Force | Out-Null
        Set-Content "$($cfg.ClaudeHome)\settings.json" '{"hooks":{}}'
        Set-Content "$($cfg.CodexHome)\hooks.json" '{"hooks":{}}'
        Set-Content "$($cfg.ClaudeHome)\agents\private.md" "---`nname: private`ndescription: Private fixture.`ntools: Read`n---`nTest."
        Set-Content "$($cfg.ClaudeHome)\skills\private\SKILL.md" "---`nname: private`ndescription: Private fixture.`n---`nTest."
        return @{root=$root;cfg=$cfg}
    }
}
Describe 'Review and failure reporting' {
    It 'previews imports and agent restrictions; shared-only survives manual Sync and NoHooks leaves both settings unchanged' {
        $x=New-ReviewFixture; $cfg=$x.cfg
        try {
            $report = & $script:Impl -Mode Report @cfg 6>&1 | Out-String
            $report | Should -Match '(?s)IMPORT agent:.*?private\.md'
            $report | Should -Match '(?s)IMPORT skill:.*?SKILL\.md'
            $report | Should -Match 'Codex blocked: private.md'
            $cfg.MirrorRoot | Should -Not -Exist
            $a=(Get-FileHash "$($cfg.ClaudeHome)\settings.json").Hash
            $b=(Get-FileHash "$($cfg.CodexHome)\hooks.json").Hash
            & $script:Impl -Mode Initialize -SharedOnly -NoHooks @cfg | Out-Null
            & $script:Impl -Mode Sync @cfg | Out-Null
            "$($cfg.VaultRoot)\agents\private.md" | Should -Not -Exist
            "$($cfg.VaultRoot)\skills\private" | Should -Not -Exist
            (Get-FileHash "$($cfg.ClaudeHome)\settings.json").Hash | Should -Be $a
            (Get-FileHash "$($cfg.CodexHome)\hooks.json").Hash | Should -Be $b
            & $script:Impl -Mode Initialize -SharedOnly:$false -NoHooks @cfg | Out-Null
            "$($cfg.VaultRoot)\agents\private.md" | Should -Exist
        } finally { Remove-Item $x.root -Recurse -Force }
    }
    It 'does not report Git index-lock or rejected commit as success and retries when cleared' {
        $x=New-ReviewFixture; $cfg=$x.cfg
        try {
            & $script:Impl -Mode Initialize -SharedOnly -NoHooks @cfg | Out-Null
            $gitdir="$($cfg.MirrorRoot)\vault-ai.git"; $log="$($cfg.VaultRoot)\sync\sync-log-REVIEW.md"
            $before = & git --git-dir=$gitdir rev-parse HEAD
            Set-Content "$($cfg.VaultRoot)\fixture.md" 'changed'
            Set-Content "$gitdir\index.lock" 'fixture'
            & $script:Impl -Mode Sync @cfg | Out-Null
            (Get-Content $log -Raw) | Should -Match 'Mirror: git failed: git add failed'
            Remove-Item "$gitdir\index.lock"
            # A pre-commit script using the Git-for-Windows shell rejects the commit.
            [IO.File]::WriteAllText("$gitdir\hooks\pre-commit","#!/bin/sh`nexit 1`n")
            & $script:Impl -Mode Sync @cfg | Out-Null
            (Get-Content $log -Raw) | Should -Match 'Mirror: git failed: git commit failed'
            (& git --git-dir=$gitdir rev-parse HEAD) | Should -Be $before
            Remove-Item "$gitdir\hooks\pre-commit"
            & $script:Impl -Mode Sync @cfg | Out-Null
            (Get-Content $log -Raw) | Should -Match 'Mirror: committed'
            (& git --git-dir=$gitdir rev-parse HEAD) | Should -Not -Be $before
        } finally { Remove-Item $x.root -Recurse -Force }
    }
    It 'reports peer manifest version difference and partial skill destinations without claiming live success' {
        $x=New-ReviewFixture; $cfg=$x.cfg
        try {
            & $script:Impl -Mode Initialize -SharedOnly -NoHooks @cfg | Out-Null
            $sync="$($cfg.VaultRoot)\sync"; $log="$sync\sync-log-REVIEW.md"
            Set-Content "$sync\sync-manifest-PEER.json" '{"schema":3,"machine":"PEER","updated":"fixture","coreRevision":"older"}'
            $report = & $script:Impl -Mode Report @cfg 6>&1 | Out-String
            $report | Should -Match 'PEER.json: different'
            $folder="$($cfg.VaultRoot)\skills\sample"
            New-Item -ItemType Directory -Path $folder,"$($cfg.CodexHome)\skills\sample" -Force | Out-Null
            Set-Content "$folder\SKILL.md" "---`nname: sample`ndescription: Sample.`n---`nTest."
            Set-Content "$($cfg.CodexHome)\skills\sample\SKILL.md" 'different'
            & $script:Impl -Mode SealSkill -VaultRoot $cfg.VaultRoot -SkillName sample | Out-Null
            & $script:Impl -Mode Sync @cfg | Out-Null
            (Get-Content $log -Raw) | Should -Match 'sample:.*completed destinations:.*claude\\skills.*last attempted:.*codex\\skills'
            Remove-Item "$($cfg.CodexHome)\skills\sample" -Recurse -Force
            & $script:Impl -Mode Sync @cfg | Out-Null
            (Get-FileHash "$($cfg.CodexHome)\skills\sample\SKILL.md").Hash | Should -Be (Get-FileHash "$folder\SKILL.md").Hash
            (Get-Content $log -Raw) | Should -Match 'Held skill bundles: 0'
        } finally { Remove-Item $x.root -Recurse -Force }
    }
}
