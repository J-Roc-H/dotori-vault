# Installs DOTORI and keeps it current.
#
#   powershell -NoProfile -ExecutionPolicy Bypass -File tool\dotori-update.ps1 -VaultRoot "<your vault>"
#
# The same file, copied to MirrorRoot, is what the DOTORI-Update scheduled task runs at
# logon and once a day. It fetches the newest version that passed this project's tests,
# checks every file against the published hashes, installs it into a throwaway vault
# first, and only then into yours. If anything fails, the version you had stays.
#
# What you are trusting: whoever controls the source repository can publish code that
# runs on this PC. Install with -NoAutoUpdate to decide on each update yourself.
[CmdletBinding()]
param(
    [string]$VaultRoot = '',
    [string]$MirrorRoot = (Join-Path $env:USERPROFILE '.ai-shared-sync'),
    # First install only, remembered afterwards; see docs/hardening.md section 6.
    [switch]$NoHooks,
    [switch]$SharedOnly,
    # First install only: any other parameter of sync-ai-shared.ps1, from a PowerShell
    # session, e.g. -InstallArgs @{CodexHome='D:\x'}.
    [hashtable]$InstallArgs = @{},
    # An https base URL, or a folder with the same layout.
    [string]$Source = 'https://raw.githubusercontent.com/J-Roc-H/dotori-vault',
    [string]$Channel = 'release',
    [switch]$NoAutoUpdate,
    # Started by the scheduled task: say nothing when there is nothing to say.
    [switch]$Scheduled
)
$ErrorActionPreference = 'Stop'
$statePath = Join-Path $MirrorRoot 'dotori-update.json'
$logPath = Join-Path $MirrorRoot 'dotori-update.log'
$core = 'tool/scripts/sync-ai-shared.ps1'
# Where each published file goes, relative to the vault. Nothing else is ever installed.
$layout = @{
    'tool/sync-ai-shared.ps1' = 'sync-ai-shared.ps1'
    'tool/scripts/sync-ai-shared.ps1' = 'scripts\sync-ai-shared.ps1'
    'tool/dotori-update.ps1' = 'scripts\dotori-update.ps1'
    'vault_ai/skills/wrapup/SKILL.md' = 'skills\wrapup\SKILL.md'
    'vault_ai/skills/wrapup/_dotori-bundle.json' = 'skills\wrapup\_dotori-bundle.json'
}

function Write-Text([string]$path, [string]$text) {
    $tmp = $path + '.' + [guid]::NewGuid().ToString('N') + '.tmp'
    [IO.File]::WriteAllText($tmp, $text, (New-Object Text.UTF8Encoding $false))
    Move-Item -LiteralPath $tmp -Destination $path -Force
}
function Get-Published([string]$relative, [string]$target) {
    if ($Source -match '^https://') {
        [Net.ServicePointManager]::SecurityProtocol = [Net.ServicePointManager]::SecurityProtocol -bor [Net.SecurityProtocolType]::Tls12
        Invoke-WebRequest -Uri ($Source.TrimEnd('/') + '/' + $relative) -OutFile $target -UseBasicParsing -TimeoutSec 60
    } elseif ($Source -match '^[a-zA-Z]+://') { throw 'Only https sources are accepted.' }
    else { Copy-Item -LiteralPath (Join-Path $Source $relative) -Destination $target -Force }
}
# In a child process: the implementation exits, throws and sets state of its own.
function Invoke-Core([string]$file, [string]$mode, $values) {
    $call = Join-Path $script:work ('call-' + [guid]::NewGuid().ToString('N') + '.json')
    Write-Text $call ($values | ConvertTo-Json -Depth 4)
    $quote = { param($s) "'" + $s.Replace("'", "''") + "'" }
    $script = '$ErrorActionPreference="Stop"; $b=@{}; (Get-Content -LiteralPath ' + (& $quote $call) + ' -Raw -Encoding UTF8 | ConvertFrom-Json).PSObject.Properties | ForEach-Object { $b[$_.Name]=$_.Value }; & ' + (& $quote $file) + ' -Mode ' + $mode + ' @b; exit 0'
    # As a file, not -EncodedCommand: Windows PowerShell lets that child's output escape.
    $file = [IO.Path]::ChangeExtension($call, '.ps1')
    [IO.File]::WriteAllText($file, $script, (New-Object Text.UTF8Encoding $true))
    $ErrorActionPreference = 'Continue'
    $lines = @(& powershell.exe -NoProfile -NonInteractive -ExecutionPolicy Bypass -File $file 2>&1 | ForEach-Object { [string]$_ })
    $script:log += $lines
    return $LASTEXITCODE
}
function Register-Updates {
    if ($env:DOTORI_REHEARSAL -eq '1') { return }
    $me = [Security.Principal.WindowsIdentity]::GetCurrent().Name
    $self = Join-Path $MirrorRoot 'dotori-update.ps1'
    # conhost --headless shows no window at all.
    $action = New-ScheduledTaskAction -Execute (Join-Path $env:SystemRoot 'System32\conhost.exe') -Argument ('--headless powershell.exe -NoProfile -ExecutionPolicy Bypass -File "' + $self + '" -MirrorRoot "' + $MirrorRoot + '" -Scheduled')
    $triggers = @((New-ScheduledTaskTrigger -AtLogOn -User $me), (New-ScheduledTaskTrigger -Daily -At '12:00'))
    $settings = New-ScheduledTaskSettingsSet -MultipleInstances IgnoreNew -StartWhenAvailable -AllowStartIfOnBatteries -DontStopIfGoingOnBatteries -RunOnlyIfNetworkAvailable -Hidden -ExecutionTimeLimit (New-TimeSpan -Hours 1)
    $principal = New-ScheduledTaskPrincipal -UserId $me -LogonType Interactive -RunLevel Limited
    Register-ScheduledTask -TaskName 'DOTORI-Update' -Action $action -Trigger $triggers -Settings $settings -Principal $principal -Description 'Keeps DOTORI on the newest tested version. Remove: Unregister-ScheduledTask DOTORI-Update' -Force | Out-Null
}

$script:log = @()
$script:work = Join-Path ([IO.Path]::GetTempPath()) ('dotori-update-' + [guid]::NewGuid().ToString('N'))
$exit = 0
$state = [ordered]@{ schema = 1; commit = ''; rejected = ''; checked = ''; result = ''; message = ''; vault = ''; source = $Source; channel = $Channel; auto = $true; noHooks = $false }
New-Item -ItemType Directory -Path $MirrorRoot, $script:work -Force | Out-Null
# One spelling per folder: absolute, and never a short 8.3 name.
$MirrorRoot = [IO.Path]::GetFullPath($ExecutionContext.SessionState.Path.GetUnresolvedProviderPathFromPSPath($MirrorRoot))
if ($VaultRoot) { $VaultRoot = [IO.Path]::GetFullPath($ExecutionContext.SessionState.Path.GetUnresolvedProviderPathFromPSPath($VaultRoot)) }
try {
    if (Test-Path -LiteralPath $statePath) {
        $old = Get-Content -LiteralPath $statePath -Raw -Encoding UTF8 | ConvertFrom-Json
        foreach ($k in 'commit', 'rejected', 'vault', 'auto', 'noHooks') { if ($null -ne $old.$k) { $state[$k] = $old.$k } }
        # The task has no arguments of its own: it follows what the install chose.
        if ($Scheduled) { $Source = $old.source; $Channel = $old.channel; $state.source = $Source; $state.channel = $Channel }
    }
    if ($PSBoundParameters.ContainsKey('NoAutoUpdate')) { $state.auto = -not $NoAutoUpdate }
    if ($PSBoundParameters.ContainsKey('NoHooks')) { $state.noHooks = [bool]$NoHooks }
    if ($Scheduled -and -not $state.auto) { exit 0 }

    # The settings this PC was installed with, so an update changes the program and nothing else.
    $values = [ordered]@{}
    $runner = Join-Path $MirrorRoot 'dotori-local-runner.ps1'
    if (Test-Path -LiteralPath $runner) {
        $m = [regex]::Match([IO.File]::ReadAllText($runner, [Text.Encoding]::UTF8), "ConvertFrom-Json '((?:[^']|'')*)'")
        if ($m.Success) { foreach ($p in ($m.Groups[1].Value.Replace("''", "'") | ConvertFrom-Json).PSObject.Properties) { $values[$p.Name] = $p.Value } }
    }
    foreach ($k in $InstallArgs.Keys) { $values[$k] = $InstallArgs[$k] }
    $values['MirrorRoot'] = $MirrorRoot
    if ($state.noHooks) { $values['NoHooks'] = $true }
    if ($SharedOnly) { $values['SharedOnly'] = $true }
    if ($VaultRoot) { $values['VaultRoot'] = $VaultRoot }
    if (-not $values['VaultRoot']) { throw 'First install: say where your vault is, with -VaultRoot "<folder>".' }
    $vault = [string]$values['VaultRoot']
    if ($Scheduled -and -not (Test-Path -LiteralPath $vault)) { throw "The vault is not at $vault. If you moved it, run dotori-update.ps1 once with -VaultRoot." }
    $moved = $state.vault -and $state.vault -ne $vault
    $state.vault = $vault

    $manifest = Join-Path $script:work 'release.json'
    Get-Published "$Channel/release.json" $manifest
    $release = Get-Content -LiteralPath $manifest -Raw -Encoding UTF8 | ConvertFrom-Json
    if ($release.schema -ne 1 -or $release.commit -notmatch '^[0-9a-f]{40}$') { throw 'The published release description is not valid.' }

    if ($release.commit -eq $state.commit -and -not $moved -and (Test-Path -LiteralPath $runner)) { $state.result = 'current' }
    elseif ($Scheduled -and $release.commit -eq $state.rejected) { $state.result = 'kept-previous'; $state.message = 'The newest version did not install cleanly here; the previous one is still in use.' }
    else {
        $expected = @{}
        foreach ($f in $release.files) { $expected[[string]$f.path] = [string]$f.sha256 }
        $stage = Join-Path $script:work 'new'
        foreach ($path in $layout.Keys) {
            if (-not $expected[$path]) { throw "The release does not describe $path." }
            $target = Join-Path $stage $layout[$path]
            New-Item -ItemType Directory -Path (Split-Path $target) -Force | Out-Null
            Get-Published ($release.commit + '/' + $path) $target
            if ((Get-FileHash -LiteralPath $target -Algorithm SHA256).Hash -ne $expected[$path]) { throw "$path does not match its published hash." }
        }
        $newCore = Join-Path $stage $layout[$core]

        # Rehearse in a throwaway vault: a version that cannot install on this PC stops here.
        $t = Join-Path $script:work 'rehearsal'
        New-Item -ItemType Directory -Path "$t\vault", "$t\claude", "$t\codex" -Force | Out-Null
        $trial = @{ VaultRoot = "$t\vault"; ClaudeRoot = "$t\project"; ClaudeHome = "$t\claude"; CodexHome = "$t\codex"; AntigravityHome = "$t\ag"; MirrorRoot = "$t\mirror"; MachineKey = 'REHEARSAL' }
        Write-Text "$t\claude\settings.json" '{}'
        $before = $env:DOTORI_REHEARSAL; $env:DOTORI_REHEARSAL = '1'
        try { $ok = (Invoke-Core $newCore 'Initialize' $trial) -eq 0 -and (Invoke-Core $newCore 'Sync' $trial) -eq 0 } finally { $env:DOTORI_REHEARSAL = $before }
        if (-not $ok) { $state.rejected = $release.commit; throw 'The new version did not pass its rehearsal on this PC; nothing was changed.' }

        # Files that are replaced, kept until the new version has completed a real run.
        $keep = Join-Path $script:work 'keep'
        $pairs = @($layout.Values | ForEach-Object { @{ from = (Join-Path $vault $_); to = (Join-Path "$keep\vault" $_) } })
        $pairs += @('dotori-local-runner.ps1', 'dotori-local-core.ps1', 'dotori-update.ps1' | ForEach-Object { @{ from = (Join-Path $MirrorRoot $_); to = (Join-Path "$keep\mirror" $_) } })
        foreach ($p in $pairs) { if (Test-Path -LiteralPath $p.from) { New-Item -ItemType Directory -Path (Split-Path $p.to) -Force | Out-Null; Copy-Item -LiteralPath $p.from -Destination $p.to -Force } }
        # Your own wrapup skill is yours: only an unmodified shipped copy is updated.
        $skillDir = Join-Path $vault 'skills\wrapup'
        $ownSkill = (Test-Path -LiteralPath $skillDir) -and ($state.commit -eq '' -or -not $old.wrapup -or (Get-FileHash -LiteralPath (Join-Path $skillDir 'SKILL.md') -Algorithm SHA256).Hash -ne $old.wrapup)
        try {
            foreach ($path in $layout.Keys) {
                if ($ownSkill -and $path -like '*/wrapup/*') { continue }
                $to = Join-Path $vault $layout[$path]
                New-Item -ItemType Directory -Path (Split-Path $to) -Force | Out-Null
                Copy-Item -LiteralPath (Join-Path $stage $layout[$path]) -Destination ($to + '.new') -Force
                Move-Item -LiteralPath ($to + '.new') -Destination $to -Force
            }
            if ((Invoke-Core (Join-Path $vault $layout[$core]) 'Initialize' $values) -ne 0) { throw 'The new version failed on your vault; the previous version was put back.' }
        } catch {
            foreach ($p in $pairs) { if (Test-Path -LiteralPath $p.to) { Copy-Item -LiteralPath $p.to -Destination $p.from -Force } }
            $state.rejected = $release.commit
            throw
        }
        Copy-Item -LiteralPath (Join-Path $stage 'scripts\dotori-update.ps1') -Destination (Join-Path $MirrorRoot 'dotori-update.ps1') -Force
        $state.commit = $release.commit; $state.rejected = ''; $state.result = 'updated'
        $state['wrapup'] = if ($ownSkill) { '' } else { (Get-FileHash -LiteralPath (Join-Path $skillDir 'SKILL.md') -Algorithm SHA256).Hash }
    }
    if (-not $state.Contains('wrapup') -and $old) { $state['wrapup'] = $old.wrapup }
    if (-not $Scheduled) {
        if ($state.auto) { Register-Updates } elseif ($env:DOTORI_REHEARSAL -ne '1') { Get-ScheduledTask -TaskName 'DOTORI-Update' -ErrorAction SilentlyContinue | Unregister-ScheduledTask -Confirm:$false }
    }
} catch {
    $exit = 1; $state.result = 'failed'; $state.message = $_.Exception.Message
    if (-not $state.Contains('wrapup') -and $old) { $state['wrapup'] = $old.wrapup }
} finally {
    $state.checked = [DateTime]::UtcNow.ToString('o')
    if (-not ($Scheduled -and -not $state.auto)) { Write-Text $statePath ($state | ConvertTo-Json) }
    if ($script:log.Count) { Write-Text $logPath ($script:log -join "`r`n") }
    Remove-Item -LiteralPath $script:work -Recurse -Force -ErrorAction SilentlyContinue
}
if (-not $Scheduled) {
    $script:log | ForEach-Object { Write-Host $_ }
    if ($exit) { Write-Warning $state.message; Write-Host "Details: $logPath" }
    elseif ($state.auto) { Write-Host ("DOTORI $($state.commit.Substring(0,7)) is installed and keeps itself current from here on.") -ForegroundColor Green }
    else { Write-Host ("DOTORI $($state.commit.Substring(0,7)) is installed. Automatic updates are off; run this again to update.") -ForegroundColor Green }
}
exit $exit
