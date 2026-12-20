BeforeAll {
    $script:Impl = Join-Path (Split-Path -Parent $PSScriptRoot) 'scripts\sync-ai-shared.ps1'
    $script:Root = Join-Path ([IO.Path]::GetTempPath()) ('dotori-hardening-' + [guid]::NewGuid().ToString('N'))
    $script:Vault = Join-Path $script:Root 'vault'
    $script:ArgsA = @{VaultRoot=$script:Vault;ClaudeHome="$script:Root\a\claude";ClaudeRoot="$script:Root\a\project";CodexHome="$script:Root\a\codex";AntigravityHome="$script:Root\a\ag";MirrorRoot="$script:Root\a\mirror";MachineKey='HARD-A'}
    $script:ArgsB = @{VaultRoot=$script:Vault;ClaudeHome="$script:Root\b\claude";ClaudeRoot="$script:Root\b\project";CodexHome="$script:Root\b\codex";AntigravityHome="$script:Root\b\ag";MirrorRoot="$script:Root\b\mirror";MachineKey='HARD-B'}
    $script:A = $script:ArgsA
    $script:B = $script:ArgsB
    New-Item -ItemType Directory -Path $script:Vault -Force | Out-Null
    foreach($cfg in @($script:A,$script:B)){
        New-Item -ItemType Directory -Path "$($cfg.ClaudeHome)\agents","$($cfg.ClaudeHome)\skills","$($cfg.ClaudeHome)\projects\demo\memory","$($cfg.CodexHome)\memories",$cfg.MirrorRoot -Force | Out-Null
    }
    function global:Write-Fixture([string]$path,[string]$content){[IO.File]::WriteAllText($path,$content,(New-Object Text.UTF8Encoding($false)))}
    function global:Run-Hard($impl,$cfg,$mode){ & $impl -Mode $mode @cfg -WarningAction SilentlyContinue | Out-Null }
}
AfterAll { Remove-Item -LiteralPath $script:Root -Recurse -Force -ErrorAction SilentlyContinue }
Describe 'Hardening: end-to-end' {
    It 'blocks synthetic native memory on a fresh vault until explicitly opted in' {
        Write-Fixture "$($script:A.ClaudeHome)\projects\demo\memory\secret.md" 'SYNTHETIC A'
        Write-Fixture "$($script:A.CodexHome)\memories\secret.md" 'SYNTHETIC B'
        Run-Hard $script:Impl $script:A 'Initialize'
        "$script:Vault\memory\claude-handoff\secret.md" | Should -Not -Exist
        "$script:Vault\memory\codex-handoff\HARD-A\secret.md" | Should -Not -Exist
        $policy = Get-Content "$script:Vault\memory-policy.json" -Raw | ConvertFrom-Json
        $policy.claude | Should -BeFalse
        $policy.codex | Should -BeFalse
    }
    It 'publishes a portable agent but blocks restricted and changed restricted agents' {
        $agent = "$($script:A.ClaudeHome)\agents\portable.md"
        Write-Fixture $agent "---`nname: portable`ndescription: Does a test.`n---`nRead the fixture."
        Run-Hard $script:Impl $script:A 'Sync'
        $out = "$($script:A.CodexHome)\agents\portable.toml"
        $out | Should -Exist
        Get-Content $out -Raw | Should -Match 'developer_instructions'
        Write-Fixture "$script:Vault\agents\portable.md" "---`nname: portable`ndescription: Does a test.`ntools: Read, Glob`n---`nRead the fixture."
        Run-Hard $script:Impl $script:A 'Sync'
        $out | Should -Not -Exist
        @(Get-ChildItem "$($script:A.MirrorRoot)\blocked-agents" -Filter '*.toml').Count | Should -Be 1
        "$($script:A.ClaudeHome)\agents\portable.md" | Should -Exist
    }
    It 'keeps the previous bundle on an incomplete update and accepts it only after sealing' {
        $dir = "$script:Vault\skills\fixture"
        New-Item -ItemType Directory -Path "$dir\scripts" -Force | Out-Null
        Write-Fixture "$dir\SKILL.md" "---`nname: fixture`ndescription: Fixture skill.`n---`nVersion one."
        Write-Fixture "$dir\scripts\runner.txt" 'v1'
        Run-Hard $script:Impl $script:A 'Sync'
        "$($script:A.CodexHome)\skills\fixture\SKILL.md" | Should -Not -Exist
        & $script:Impl -Mode SealSkill -VaultRoot $script:Vault -SkillName fixture | Out-Null
        Run-Hard $script:Impl $script:A 'Sync'
        Run-Hard $script:Impl $script:B 'Initialize'
        $file = "$($script:B.CodexHome)\skills\fixture\scripts\runner.txt"
        (Get-Content $file -Raw) | Should -Be 'v1'
        Write-Fixture "$dir\scripts\runner.txt" 'v2'
        Run-Hard $script:Impl $script:B 'Sync'
        (Get-Content $file -Raw) | Should -Be 'v1'
        & $script:Impl -Mode SealSkill -VaultRoot $script:Vault -SkillName fixture | Out-Null
        Remove-Item "$dir\scripts\runner.txt"
        Run-Hard $script:Impl $script:B 'Sync'
        (Get-Content $file -Raw) | Should -Be 'v1'
        Write-Fixture "$dir\scripts\runner.txt" 'v2'
        Run-Hard $script:Impl $script:B 'Sync'
        (Get-Content $file -Raw) | Should -Be 'v2'
        (Get-Content "$($script:B.ClaudeHome)\skills\fixture\scripts\runner.txt" -Raw) | Should -Be 'v2'
    }
    It 'retirement survives old replica policy and prevents restoration' {
        $policy = "$script:Vault\memory-policy.json"
        Write-Fixture $policy '{"claude":true,"codex":true,"retired":[]}'
        Run-Hard $script:Impl $script:A 'Sync'
        "$script:Vault\memory\claude-handoff\secret.md" | Should -Exist
        "$script:Vault\memory\codex-handoff\HARD-A\secret.md" | Should -Exist
        Write-Fixture $policy '{"claude":true,"codex":true,"retired":["memory/claude-handoff/secret.md","memory/codex-handoff/HARD-A/secret.md"]}'
        Run-Hard $script:Impl $script:A 'Sync'
        Remove-Item "$($script:A.ClaudeHome)\projects\demo\memory\secret.md","$($script:A.CodexHome)\memories\secret.md"
        Write-Fixture $policy '{"claude":true,"codex":true,"retired":[]}'
        Run-Hard $script:Impl $script:A 'Sync'
        "$($script:A.ClaudeHome)\projects\demo\memory\secret.md" | Should -Not -Exist
        "$($script:A.CodexHome)\memories\secret.md" | Should -Not -Exist
    }
    It 'pins hooks to a private local runner; mutation of its core stops the run' {
        Write-Fixture "$($script:A.ClaudeHome)\settings.json" '{"hooks":{"SessionStart":[{"matcher":"resume","hooks":[{"type":"command","command":"unrelated-fixture"}]}]}}'
        Run-Hard $script:Impl $script:A 'Initialize'
        $runner = "$($script:A.MirrorRoot)\dotori-local-runner.ps1"
        $core = "$($script:A.MirrorRoot)\dotori-local-core.ps1"
        $runner | Should -Exist
        (Get-Content "$($script:A.ClaudeHome)\settings.json" -Raw) | Should -Match 'dotori-local-runner.ps1'
        (Get-Content "$($script:A.ClaudeHome)\settings.json" -Raw) | Should -Match 'unrelated-fixture'
        Add-Content "$script:Vault\scripts\sync-ai-shared.ps1" '# synthetic shared mutation'
        $hash = (Get-FileHash $core).Hash
        & powershell -NoProfile -ExecutionPolicy Bypass -File $runner | Out-Null
        $LASTEXITCODE | Should -Be 0
        (Get-FileHash $core).Hash | Should -Be $hash
        Add-Content $core '# synthetic local mutation'
        { & $runner } | Should -Throw
    }
}
