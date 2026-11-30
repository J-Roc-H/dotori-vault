[CmdletBinding()]
param(
    [Parameter(Mandatory=$true)][string]$VaultRoot,
    [string]$HumanVaultRoot = '',
    [string]$WorkspaceRoot = '',
    [string]$MirrorRoot = (Join-Path $env:USERPROFILE '.ai-shared-sync'),
    [ValidateSet('Report','Install')][string]$Mode = 'Report'
)

$ErrorActionPreference = 'Stop'
$source = Join-Path $VaultRoot 'source\cursor-rules.mdc'
if (-not $WorkspaceRoot) { $WorkspaceRoot = $VaultRoot }
$target = Join-Path ([IO.Path]::GetFullPath($WorkspaceRoot)) '.cursor\rules\dotori.mdc'
$token = '{{DOTORI_VAULT_ROOT}}'
$humanToken = '{{DOTORI_HUMAN_VAULT_ROOT}}'
if (-not (Test-Path -LiteralPath $VaultRoot -PathType Container)) { throw 'VaultRoot does not exist.' }
if (-not (Test-Path -LiteralPath $WorkspaceRoot -PathType Container)) { throw 'WorkspaceRoot does not exist. Use the folder opened in Cursor.' }
if (-not (Test-Path -LiteralPath (Join-Path $VaultRoot 'shared-rules.md') -PathType Leaf)) { throw 'The vault has no shared-rules.md. Initialize DOTORI first.' }
if (-not (Test-Path -LiteralPath (Join-Path $VaultRoot 'user-rules.md') -PathType Leaf)) { throw 'The vault has no user-rules.md. Initialize DOTORI first.' }

$template = @'
---
description: DOTORI shared vault entry point
alwaysApply: true
---
# DOTORI shared vault
The shared vault is {{DOTORI_VAULT_ROOT}}.
At the start of work read shared-rules.md and user-rules.md in that vault.
If 00-START-HERE.md exists, read it and follow its routing. Otherwise follow
the project and domain guidance named by the shared rules. Read only the
skills and project sources relevant to the current task; never scan the entire
vault as an installation step. Existing files and evidence own current state.
'@
function Hash-Bytes([byte[]]$bytes) {
    $sha = [Security.Cryptography.SHA256]::Create()
    try { return ([BitConverter]::ToString($sha.ComputeHash($bytes))).Replace('-','') }
    finally { $sha.Dispose() }
}
$stateKey = Hash-Bytes ([Text.Encoding]::UTF8.GetBytes($target.ToUpperInvariant()))
$state = Join-Path $MirrorRoot ('cursor-rule-' + $stateKey + '.json')
Write-Host "Shared source: $source"
Write-Host "Cursor workspace rule: $target"
Write-Host "Local state: $state"
if ($Mode -eq 'Report') { Write-Host 'Read-only report: no files written.'; return }

function Write-Atomic([string]$path, [byte[]]$bytes, [bool]$allowReplace, [string]$expectedHash = '') {
    $dir = Split-Path -Parent $path
    [IO.Directory]::CreateDirectory($dir) | Out-Null
    $temp = Join-Path $dir ('.dotori-' + [Guid]::NewGuid().ToString('N') + '.tmp')
    try {
        [IO.File]::WriteAllBytes($temp, $bytes)
        if ((Hash-Bytes ([IO.File]::ReadAllBytes($temp))) -ne (Hash-Bytes $bytes)) { throw 'Temporary file verification failed.' }
        if ([IO.File]::Exists($path)) {
            if (-not $allowReplace) { throw "Target appeared concurrently: $path" }
            if ($expectedHash -and (Hash-Bytes ([IO.File]::ReadAllBytes($path))) -ne $expectedHash) {
                throw "Target changed during installation: $path"
            }
            [IO.File]::Replace($temp, $path, [NullString]::Value)
        } else { [IO.File]::Move($temp, $path) }
        if ((Hash-Bytes ([IO.File]::ReadAllBytes($path))) -ne (Hash-Bytes $bytes)) { throw "Read-back verification failed: $path" }
    } finally { if ([IO.File]::Exists($temp)) { [IO.File]::Delete($temp) } }
}
$utf8 = New-Object System.Text.UTF8Encoding($false)
if (-not [IO.File]::Exists($source)) { Write-Atomic $source ($utf8.GetBytes($template + "`n")) $false }
$raw = [IO.File]::ReadAllText($source, [Text.Encoding]::UTF8)
if (-not $raw.Contains($token)) { throw 'Cursor shared source is missing the vault root placeholder.' }
if ($raw -notmatch '(?m)^alwaysApply:\s*true\s*$') { throw 'Cursor shared source must be an always-applied rule.' }
$rendered = $raw.Replace($token, [IO.Path]::GetFullPath($VaultRoot))
if ($rendered.Contains($humanToken)) {
    $humanState = Join-Path $MirrorRoot 'jroc-root.txt'
    if (-not $HumanVaultRoot -and [IO.File]::Exists($humanState)) {
        $HumanVaultRoot = [IO.File]::ReadAllText($humanState, [Text.Encoding]::UTF8).Trim()
    }
    if (-not $HumanVaultRoot -or -not (Test-Path -LiteralPath $HumanVaultRoot -PathType Container)) {
        throw 'Shared source needs a human vault. Pass -HumanVaultRoot with an existing directory.'
    }
    $rendered = $rendered.Replace($humanToken, [IO.Path]::GetFullPath($HumanVaultRoot))
}
$renderedBytes = $utf8.GetBytes($rendered)
$newHash = Hash-Bytes $renderedBytes
$existingHash = if ([IO.File]::Exists($target)) { Hash-Bytes ([IO.File]::ReadAllBytes($target)) } else { $null }
$oldHash = $null
$saved = $null
$stateHash = $null
if ([IO.File]::Exists($state)) {
    $stateBytes = [IO.File]::ReadAllBytes($state)
    $stateHash = Hash-Bytes $stateBytes
    $saved = [Text.Encoding]::UTF8.GetString($stateBytes) | ConvertFrom-Json
    if ($saved.target -eq [IO.Path]::GetFullPath($target) -and $saved.source -eq [IO.Path]::GetFullPath($source)) { $oldHash = $saved.hash }
}
if ($existingHash -and $existingHash -ne $newHash -and $existingHash -ne $oldHash) {
    throw 'Cursor rule differs from both the shared source and DOTORI baseline; preserved without changes.'
}
if ($existingHash -ne $newHash) {
    Write-Atomic $target $renderedBytes ([bool]$existingHash) $existingHash
}
if (-not $saved -or $saved.target -ne [IO.Path]::GetFullPath($target) -or
    $saved.source -ne [IO.Path]::GetFullPath($source) -or $saved.hash -ne $newHash) {
    $record = @{ target = [IO.Path]::GetFullPath($target); source = [IO.Path]::GetFullPath($source); hash = $newHash } | ConvertTo-Json
    Write-Atomic $state ($utf8.GetBytes($record + "`n")) ([bool]$stateHash) $stateHash
}
Write-Host 'Cursor workspace rule installed. Open the workspace in Cursor and check Customize > Rules.'
