[CmdletBinding()]
param(
    # Default is Sync, not Initialize. Initialize reseeds folders and writes session
    # hooks into runtime settings files; it must be an explicit choice, never what you
    # get by double-clicking or running this file with no arguments. The root shim has
    # always defaulted to Sync - this file disagreeing with it meant the destructive
    # path was the default on the one entry point that had no guard rail.
    # Report writes nothing at all. It resolves every path, detects which runtimes are
    # present, and prints exactly what Initialize would touch - including the settings
    # files it would edit and the hook line it would add. Run it first.
    [ValidateSet('Initialize','Sync','Report','Recall','SealSkill')][string]$Mode = 'Sync',
    [string]$VaultRoot = (Join-Path $env:USERPROFILE 'iCloudDrive\iCloud~md~obsidian\Vault_AI'),
    [string]$ClaudeRoot = (Join-Path $env:USERPROFILE 'Documents\Claude'),
    [string]$ClaudeHome = (Join-Path $env:USERPROFILE '.claude'),
    [string]$CodexHome = (Join-Path $env:USERPROFILE '.codex'),
    # Remote the local git mirror should adopt history from when bootstrapping on a new
    # machine. Leave empty for a purely local mirror.
    [string]$VaultGitOrigin = '',
    # Antigravity's global customization root. A directory, not a file path. Rules and
    # skills are published as one user plugin under plugins\dotori there.
    # This was read straight from $env:USERPROFILE until 2026-08-29, which made it the one
    # write in the script no parameter could redirect: a rehearsal run with every other
    # path pointed at a scratch tree still overwrote the real rules file.
    # Until 2026-12 the default was $env:USERPROFILE and the rules went to
    # USERPROFILE\GEMINI.md. Antigravity treats GEMINI.md as a directory rule, found only by
    # walking up from the working folder, so it was not loaded as a global rule at all.
    [string]$AntigravityHome = (Join-Path $env:USERPROFILE '.gemini\config'),
    # Additional workspace folders that should also receive skills, at
    # <workspace>\.agents\skills. Empty by default: this publishes nothing outside the
    # vault unless you name somewhere.
    #
    # This was the hardcoded path '<vault parent>\Vault_Personal', in a variable named
    # after the author. It was undocumented, it was dead code for everyone else, and it
    # broke the rule docs/spec.md section 2 states for every implementation - that a
    # sibling of the vault is never read and never written. A folder the operator names
    # is not a sibling the tool went looking for.
    [string[]]$ExtraWorkspace = @(),
    # Local-only working area. Never inside the vault: backups hold runtime settings
    # (Layer A) and the git dir must not be synced by iCloud between machines.
    [string]$MirrorRoot = (Join-Path $env:USERPROFILE '.ai-shared-sync'),
    # Identifies this machine. Three files are named from it (manifest, log, memory
    # index) and docs/spec.md section 3 requires the value be stable across runs AND
    # distinct between machines.
    #
    # This was $env:USERNAME until now, which satisfies only the first half: USERNAME is
    # an ACCOUNT name, not a machine name. Two machines signed in as the same account -
    # the same person's work and home PC, two boxes both using 'user' or 'Administrator',
    # or one Microsoft account deriving the same local profile on both - collapse onto one
    # set of filenames. That is exactly the failure docs/evolution.md section 5 records
    # (64 conflict copies in 19 hours) and that per-machine naming exists to prevent, and
    # it reports no error while it happens.
    #
    # COMPUTERNAME is the machine. Pass -MachineKey to override it; whatever you pass must
    # still be stable and unique, and Test-MachineIdentity below checks the uniqueness half
    # rather than trusting it.
    [string]$MachineKey = '',
    # How long a handoff may sit before the log starts naming it. A handoff is deleted
    # when its work is done, so an old one is either forgotten or finished-but-left.
    [int]$StaleHandoffDays = 14,
    [int]$KeepBackups = 3,
    # Pin the primary Claude project. Otherwise the newest memory FILE is selected.
    [string]$MemoryProject = '',
    [switch]$SharedOnly,
    [switch]$NoHooks,
    [string]$SkillName,
    [string]$Query,
    [ValidateRange(1, 100)][int]$Limit = 5
)

$ErrorActionPreference = 'Stop'
# Windows may hand us a short 8.3 name (TEMP does, for longer account names) while folder
# listings return the long one. Relative paths are cut by length below, so use one spelling.
foreach ($name in @('VaultRoot', 'ClaudeRoot', 'ClaudeHome', 'CodexHome', 'AntigravityHome', 'MirrorRoot')) {
    $value = [string](Get-Variable -Name $name -ValueOnly)
    if ($value -match '~\d' -and [IO.Path]::IsPathRooted($value)) { Set-Variable -Name $name -Value ([IO.Path]::GetFullPath($value)) }
}

function Assert-LibraryPathLocal([string]$Path) {
    if ((Test-Path -LiteralPath $Path) -and (Get-Item -LiteralPath $Path -Force).LinkType) {
        throw 'Memory library paths must not use a symbolic link or junction.'
    }
}

if ($Mode -eq 'Recall') {
    if ([string]::IsNullOrWhiteSpace($Query)) { throw 'Recall requires a non-empty -Query.' }
    if (-not (Test-Path -LiteralPath $VaultRoot -PathType Container)) {
        throw "Vault does not exist: $VaultRoot"
    }
    $notes = $VaultRoot
    foreach ($folder in @('memory', 'library', 'notes')) {
        $notes = Join-Path $notes $folder
        if (-not (Test-Path -LiteralPath $notes -PathType Container)) { exit 0 }
        # Cloud placeholders can be reparse points. Only reject paths that redirect
        # enumeration to another tree, not ordinary cloud-synced folders.
        Assert-LibraryPathLocal $notes
    }
    $terms = $Query.Trim() -split '\s+' | Select-Object -Unique
    $results = foreach ($note in Get-ChildItem -LiteralPath $notes -File -Filter '*.md') {
        if ($note.LinkType -or $note.Extension -ine '.md') { continue }
        $text = [IO.File]::ReadAllText($note.FullName, [Text.Encoding]::UTF8)
        $header = [regex]::Match($text, '\A---[ \t]*\r?\n([\s\S]*?)\r?\n---[ \t]*(?:\r?\n|\z)')
        if (-not $header.Success) { continue }
        $fields = $header.Groups[1].Value
        if ($fields -notmatch '(?m)^type:[ \t]*library-reading[ \t]*\r?$') { continue }
        if ($fields -match '(?m)^[ \t]*status:[ \t]*[''"]?(archived|retired|superseded|rejected|capture|candidate|draft|pending)\b') { continue }
        $body = $text.Substring($header.Length)
        $heading = [regex]::Match($body, '(?m)^#[ \t]+([^\r\n]+)')
        $title = if ($heading.Success) { $heading.Groups[1].Value.Trim() } else { $note.BaseName }
        $score = 0
        foreach ($term in $terms) {
            if ($title.IndexOf($term, [StringComparison]::OrdinalIgnoreCase) -ge 0) { $score += 2 }
            elseif ($body.IndexOf($term, [StringComparison]::OrdinalIgnoreCase) -ge 0) { $score++ }
            else { $score = 0; break }
        }
        if ($score) {
            [pscustomobject]@{ Title = $title; Path = 'memory/library/notes/' + $note.Name; Score = $score }
        }
    }
    $results | Sort-Object -Property @{Expression = 'Score'; Descending = $true}, Path | Select-Object -First $Limit
    exit 0
}

$VaultRoot = [IO.Path]::GetFullPath($VaultRoot)
$MirrorRoot = [IO.Path]::GetFullPath($MirrorRoot)
if ($MirrorRoot.TrimEnd('\').Equals($VaultRoot.TrimEnd('\'),[StringComparison]::OrdinalIgnoreCase) -or
    $MirrorRoot.StartsWith($VaultRoot.TrimEnd('\') + '\',[StringComparison]::OrdinalIgnoreCase)) { throw 'MirrorRoot must be outside the vault' }
$shared = $VaultRoot
$agents = Join-Path $shared 'agents'
$skills = Join-Path $shared 'skills'
$memory = Join-Path $shared 'memory\claude-handoff'
# Per machine, for the same reason MEMORY-<user>.md is (see $sharedIndexName below):
# these two files are rewritten on every SessionStart AND Stop, so with three machines
# writing one shared copy inside iCloud the loser's write came back as a conflict copy -
# 64 of them ("sync-log 2.md" .. "sync-manifest 33.json") piled up in 19 hours on
# 2026-08-23/24. The manifest is also per-machine DATA, not merely a per-machine file:
# files[].claude is the hash of THIS machine's local copy, and handoffSeen is already
# keyed by user for the same reason. One shared copy let the last writer overwrite
# everyone else's baseline - the 2026-08-24 manifest held handoffSeen for <machine-2> alone,
# the other two machines' keys were gone. A missing manifest is safe, not destructive:
# every three-way compare falls through to "both changed" and reports a conflict
# instead of overwriting (see the memory block). Existing copies are seeded per machine
# on migration so no baseline is lost.
# $manifestPath / $logPath are set below, once the machine key is resolved.
# The root shim is the manual compatibility entry point; hooks use the local runner.
$syncScript = Join-Path $VaultRoot 'sync-ai-shared.ps1'
$localRunner = Join-Path $MirrorRoot 'dotori-local-runner.ps1'
# Where the implementation is installed. Distinct from $syncScript (the root shim the
# hooks call): copying this file over the shim would replace the forwarder with itself.
$installTarget = Join-Path $shared 'scripts\sync-ai-shared.ps1'
$backupRoot = Join-Path $MirrorRoot 'backups'
# Settings files that were not there to install a hook into. Reported at the end, because
# a silently missing hook means the sync never runs again on its own.
$hooksSkipped = @()
$gitDir = Join-Path $MirrorRoot 'vault-ai.git'
# A fresh machine bootstrapping this mirror for the first time must adopt origin's
# history instead of starting an orphan root commit (2026-08-18: a machine's first-ever
# local git-dir init produced an unrelated-histories split against origin/main, which
# already had a full history from another machine). See Invoke-MirrorCommit init block.
# Empty by default, and it must stay that way in anything distributed. This was a
# hardcoded repository URL until 2026-08-29, which meant every install anywhere added one
# particular person's private repository as its origin and tried to fetch from it. Pass
# -VaultGitOrigin when bootstrapping a second machine of your own; leave it unset and the
# mirror is simply local, which is the right default for someone who just installed this.
$vaultGitOrigin = $VaultGitOrigin

# Each machine owns its own memory index. A single shared MEMORY.md would be
# overwritten by whichever machine synced last, silently discarding the other's index.
$localIndexName = 'MEMORY.md'
# $sharedIndexName is set below, once the machine key is resolved.
$memoryRel = 'memory\claude-handoff'

# ---------------------------------------------------------------------------
# Machine identity
#
# docs/spec.md section 3: the key must be stable across runs on this machine AND distinct
# between machines. COMPUTERNAME gives both; USERNAME gave only the first. A key alone
# cannot prove the second half though - two machines really can share a computer name -
# so a fingerprint that no two machines can share is written next to the manifest and
# checked every run. Without that check a collision is silent, and silent is what made
# the original bug expensive.
#
# The fingerprint lives in MirrorRoot (local, never synced), for the same reason the git
# dir does: it is per-machine state, and a synced copy would defeat its purpose.
# ---------------------------------------------------------------------------
function Get-MachineKey([string]$explicit) {
    if ($explicit) { $raw = $explicit }
    elseif ($env:COMPUTERNAME) { $raw = $env:COMPUTERNAME }
    else { $raw = $env:USERNAME }
    if (-not $raw) { throw 'Cannot determine a machine key. Pass -MachineKey explicitly.' }
    # Filename-safe: this becomes part of three filenames inside the vault.
    $clean = ($raw -replace '[^A-Za-z0-9._-]', '-').Trim('-')
    if (-not $clean) { throw "Machine key '$raw' contains no usable characters. Pass -MachineKey." }
    return $clean
}
function Get-MachineFingerprint([string]$root, [switch]$ReadOnly) {
    # A value unique to this installation, generated once and kept out of the vault.
    $path = Join-Path $root 'machine-id'
    if (Test-Path -LiteralPath $path) {
        $existing = (Get-Content -LiteralPath $path -Raw -ErrorAction SilentlyContinue)
        if ($existing) { $existing = $existing.Trim() }
        if ($existing) { return $existing }
    }
    # Report mode must not create it: a mode that promises to write nothing cannot leave
    # a file behind, however small.
    if ($ReadOnly) { return '(not yet assigned)' }
    $id = [Guid]::NewGuid().ToString('N')
    Ensure-Dir $root
    [IO.File]::WriteAllText($path, $id, (New-Object System.Text.UTF8Encoding))
    return $id
}


function Hash-File([string]$p) {
    if (-not (Test-Path -LiteralPath $p)) { return $null }
    (Get-FileHash -LiteralPath $p -Algorithm SHA256).Hash
}
function Hash-Norm([string]$p) {
    # Content identity, ignoring a UTF-8 BOM and CR. This is NOT a replacement for
    # Hash-File: the manifest still stores raw byte hashes, because that is what decides
    # whether a file changed at all. This one answers a narrower question asked only
    # after both sides look changed - "is the text actually different, or did something
    # just rewrite the line endings?" Never widen it to ignore other whitespace: trailing
    # spaces inside a memory are content, and collapsing them would hide a real edit.
    if (-not (Test-Path -LiteralPath $p)) { return $null }
    $text = [IO.File]::ReadAllText($p, [Text.Encoding]::UTF8)
    $text = $text.TrimStart([char]0xFEFF).Replace("`r", '')
    $sha = [Security.Cryptography.SHA256]::Create()
    try {
        ([BitConverter]::ToString($sha.ComputeHash([Text.Encoding]::UTF8.GetBytes($text)))).Replace('-', '')
    } finally {
        $sha.Dispose()
    }
}
function Find-ConflictCopies([string]$root) {
    # When two machines write the same file, a sync client renames the losing copy instead
    # of merging it - and every service spells that differently. Detect the shape rather
    # than the service, so this reports something useful on a client nobody here has ever
    # tested against. This vault alone has produced both "name 2.ext" and "name(1).ext".
    #
    # Two of the shapes are ambiguous: "Chapter 2.md" is a perfectly ordinary filename.
    # Those only count when the original is sitting right beside them, which is what makes
    # a conflict copy a conflict copy. The marker-bearing shapes need no such test.
    #
    # Left as a report, never an automatic deletion. One of these two files contains work
    # that was not merged, and only a person can say which.
    $found = @()
    if (-not (Test-Path -LiteralPath $root)) { return $found }
    $prefix = $root.TrimEnd('\').Length + 1
    Get-ChildItem -LiteralPath $root -File -Recurse -Force -ErrorAction SilentlyContinue | ForEach-Object {
        $name = $_.Name
        # Syncthing, Dropbox: unmistakable, and localized clients keep the marker in English.
        if ($name -match '\.sync-conflict-\d{8}-\d{6}' -or $name -match '\(conflicted copy') {
            $found += $_.FullName.Substring($prefix)
            return
        }
        # "name 2.ext" (iCloud) and "name(1).ext" (several Windows clients).
        $m = [regex]::Match($name, '^(?<base>.+?)(?: \d+|\(\d+\))(?<ext>\.[^.]+)$')
        if ($m.Success) {
            $sibling = Join-Path $_.DirectoryName ($m.Groups['base'].Value + $m.Groups['ext'].Value)
            if (Test-Path -LiteralPath $sibling) { $found += $_.FullName.Substring($prefix) }
        }
    }
    return @($found)
}
function Get-MemoryRoot([string]$claudeHome, [string]$wanted) {
    # Select by newest file, not by directory timestamp or alphabetic project name.
    $projects = Join-Path $claudeHome 'projects'
    $cands = @(Get-ChildItem -LiteralPath $projects -Directory -ErrorAction SilentlyContinue |
        ForEach-Object { Join-Path $_.FullName 'memory' } | Where-Object { Test-Path -LiteralPath $_ })
    if ($cands.Count -eq 0) { return [pscustomobject]@{ Root = $null; Skipped = @(); Reason = 'none found' } }
    if ($wanted) {
        $pick = @($cands | Where-Object { (Split-Path (Split-Path $_ -Parent) -Leaf) -eq $wanted })
        if ($pick.Count -eq 0) { throw "MemoryProject not found under ${projects}: $wanted" }
        $chosen = $pick[0]
        $reason = 'explicit -MemoryProject'
    } else {
        $chosen = @($cands | Sort-Object | Sort-Object {
            $f = @(Get-ChildItem -LiteralPath $_ -File -Filter '*.md' -ErrorAction SilentlyContinue |
                Sort-Object LastWriteTime -Descending)
            if ($f.Count) { $f[0].LastWriteTime } else { [datetime]::MinValue }
        } -Descending)[0]
        $reason = 'newest memory file'
    }
    return [pscustomobject]@{
        Root = $chosen
        Skipped = @($cands | Where-Object { $_ -ne $chosen })
        Reason = $reason
    }
}
function Get-CodexMemoryFiles([string]$root) {
    if (-not (Test-Path -LiteralPath $root)) { return @() }
    $prefix = $root.TrimEnd('\').Length
    return @(Get-ChildItem -LiteralPath $root -File -Filter '*.md' -Recurse -ErrorAction SilentlyContinue |
        Where-Object {
            $rel = $_.FullName.Substring($prefix).TrimStart('\')
            $parts = $rel -split '\\'
            # Received Claude data and git internals must never be exported again.
            $parts -notcontains '.git' -and $parts[0] -notlike 'claude-handoff*'
        })
}
function Sync-MemoryTree([string]$localRoot, [string]$sharedRoot, [string]$relativeRoot,
        [string]$runtime, [switch]$Recursive) {
    $pushed = 0; $pulled = 0; $normalized = 0
    $treeConflicts = @(); $treeRecords = @(); $pairs = [ordered]@{}
    foreach ($root in @($localRoot, $sharedRoot)) {
        $files = if ($Recursive) { @(Get-CodexMemoryFiles $root) } else {
            @(Get-ChildItem -LiteralPath $root -File -Filter '*.md' -ErrorAction SilentlyContinue)
        }
        foreach ($file in $files) {
            $rel = $file.FullName.Substring($root.TrimEnd('\').Length).TrimStart('\')
            $pairs[$rel] = $true
        }
    }
    foreach ($rel in @($pairs.Keys)) {
        $localFile = Join-Path $localRoot $rel
        $sharedFile = Join-Path $sharedRoot $rel
        $manifestRel = Join-Path $relativeRoot $rel
        if (Test-RetiredMemory $manifestRel) { if ($oldFiles[$manifestRel]) { $treeRecords += $oldFiles[$manifestRel] }; continue }
        $oldRec = $oldFiles[$manifestRel]
        $oldShared = if ($oldRec) { $oldRec.shared } else { $null }
        $oldLocal = if ($oldRec) { $oldRec.$runtime } else { $null }
        $sh = Hash-File $sharedFile; $lh = Hash-File $localFile
        $copyFrom = $null; $copyTo = $null
        if ($sh -and $lh -and $sh -eq $lh) {
            # Already in sync.
        } elseif ($lh -and -not $sh) {
            $copyFrom = $localFile; $copyTo = $sharedFile; $pushed++
        } elseif ($sh -and -not $lh) {
            $copyFrom = $sharedFile; $copyTo = $localFile; $pulled++
        } elseif ($lh -ne $oldLocal -and $sh -eq $oldShared) {
            $copyFrom = $localFile; $copyTo = $sharedFile; $pushed++
        } elseif ($sh -ne $oldShared -and $lh -eq $oldLocal) {
            $copyFrom = $sharedFile; $copyTo = $localFile; $pulled++
        } elseif ((Hash-Norm $localFile) -eq (Hash-Norm $sharedFile)) {
            $copyFrom = $localFile; $copyTo = $sharedFile; $normalized++
        } else {
            $treeConflicts += $manifestRel
            # Retain the OLD baseline so a second run cannot silently accept either side.
            if ($oldRec) { $treeRecords += $oldRec }
            continue
        }
        if ($copyFrom) {
            Ensure-Dir (Split-Path $copyTo)
            Copy-Item -LiteralPath $copyFrom -Destination $copyTo -Force
        }
        $record = [ordered]@{relative = $manifestRel; shared = (Hash-File $sharedFile)}
        $record[$runtime] = Hash-File $localFile
        $treeRecords += [pscustomobject]$record
    }
    return [pscustomobject]@{
        Pushed = $pushed; Pulled = $pulled; Normalized = $normalized
        Conflicts = @($treeConflicts); Records = @($treeRecords)
    }
}
function Ensure-Dir([string]$p) { New-Item -ItemType Directory -Path $p -Force | Out-Null }
# One list, used both to recognise a path and to name examples in the messages. Keeping a
# separate hardcoded list for the prose would let the two drift, and then a message would
# advertise a service the check does not actually look for.
#
# Order matters: the first few names are what gets offered as examples, so the services
# most people already have come first.
$script:SyncServiceCatalog = @(
    @{ Name = 'Google Drive'; Match = @('Google Drive', 'GoogleDrive', 'My Drive') },
    @{ Name = 'OneDrive';     Match = @('OneDrive') },
    @{ Name = 'iCloud Drive'; Match = @('iCloudDrive', 'iCloud~') },
    @{ Name = 'Dropbox';      Match = @('Dropbox'); Marker = @('.dropbox', '.dropbox.cache') },
    @{ Name = 'Syncthing';    Marker = @('.stfolder') },
    @{ Name = 'Nextcloud';    Match = @('Nextcloud') },
    @{ Name = 'ownCloud';     Match = @('ownCloud') },
    @{ Name = 'pCloud';       Match = @('pCloud') },
    @{ Name = 'MEGA';         Match = @('MEGA') },
    @{ Name = 'Resilio Sync'; Match = @('Resilio Sync') },
    @{ Name = 'Sync.com';     Match = @('Sync.com') },
    @{ Name = 'Yandex Disk';  Match = @('Yandex.Disk') }
)

# Names for the messages, taken from the same list the check uses. "a sync service" is an
# abstraction, and to a reader whose first language is not English it may not even read as
# being about the drive they already have. Naming four of them is not decoration.
function Get-SyncServiceExamples([int]$count = 5) {
    $names = @($script:SyncServiceCatalog | ForEach-Object { $_.Name } | Select-Object -First $count)
    return (($names -join ', ') + ' and others')
}

# Guess whether a path is inside something that replicates between machines. Returns the
# service name, or $null when nothing is recognised.
#
# This is a guess and every message built on it has to say so. There is no way to ask
# Windows "is this folder synced"; the clients are ordinary programs watching ordinary
# directories. But a guess that is right most of the time beats the alternative, which
# is the state this script's own comment calls the worst one it can be in: installed,
# reporting success, and silently syncing nothing.
function Get-SyncServiceHint([string]$p) {
    if (-not $p) { return $null }
    # Path shapes first: no disk access, and it is how most clients arrange themselves.
    foreach ($svc in $script:SyncServiceCatalog) {
        foreach ($m in @($svc.Match)) {
            if ($m -and ($p -like ('*' + $m + '*'))) { return $svc.Name }
        }
    }
    # Then markers. These sit at the root of the replicated folder and the vault is
    # usually below it, so walk up rather than checking only the vault itself.
    $dir = $p
    while ($dir) {
        foreach ($svc in $script:SyncServiceCatalog) {
            foreach ($f in @($svc.Marker)) {
                if ($f -and (Test-Path -LiteralPath (Join-Path $dir $f))) { return $svc.Name }
            }
        }
        $parent = Split-Path -Path $dir -Parent
        if ($parent -eq $dir) { break }
        $dir = $parent
    }
    return $null
}
function Copy-Tree([string]$src, [string]$dst) {
    if (-not (Test-Path -LiteralPath $src)) { return }
    Ensure-Dir $dst
    Get-ChildItem -LiteralPath $src -File -Recurse | ForEach-Object {
        $rel = $_.FullName.Substring($src.Length).TrimStart('\')
        $out = Join-Path $dst $rel
        Ensure-Dir (Split-Path $out)
        Copy-Item -LiteralPath $_.FullName -Destination $out -Force
    }
}
function Backup-File([string]$p, [string]$root) {
    if (Test-Path -LiteralPath $p) {
        $out = Join-Path $root ([IO.Path]::GetFileName($p))
        Copy-Item -LiteralPath $p -Destination $out -Force
    }
}
function Write-Utf8([string]$p, [string]$text, [switch]$Bom) {
    Ensure-Dir (Split-Path $p)
    $enc = New-Object System.Text.UTF8Encoding([bool]$Bom)
    $tmp = $p + '.tmp-' + [Guid]::NewGuid().ToString('N')
    try {
        [IO.File]::WriteAllText($tmp, $text, $enc)
        if (Test-Path -LiteralPath $p) {
            # PS 5.1 binds $null to an empty string. NullString is a null backup path.
            [IO.File]::Replace($tmp, $p, [NullString]::Value)
        } else {
            [IO.File]::Move($tmp, $p)
        }
    } finally {
        if (Test-Path -LiteralPath $tmp) {
            Remove-Item -LiteralPath $tmp -Force -ErrorAction SilentlyContinue
        }
    }
}
function Get-FrontmatterField([string]$path, [string]$field) {
    if (-not (Test-Path -LiteralPath $path)) { return $null }
    $raw = [IO.File]::ReadAllText($path, [Text.Encoding]::UTF8)
    $fm = [regex]::Match($raw, '(?ms)^---\s*(.*?)\s*---')
    if (-not $fm.Success) { return $null }
    # Leading whitespace is allowed: lifecycle fields live nested under metadata:,
    # while name/description sit at the top level.
    $m = [regex]::Match($fm.Groups[1].Value, ('(?m)^[ \t]*' + [regex]::Escape($field) + ':[ \t]*(.*)$'))
    if (-not $m.Success) { return $null }
    $value = $m.Groups[1].Value.Trim().Trim('"', "'")
    if (-not $value) { return $null }
    return $value
}
function Test-MemoryEvidence([string]$path) {
    $raw = [IO.File]::ReadAllText($path, [Text.Encoding]::UTF8)
    $fm = [regex]::Match($raw, '(?s)\A\uFEFF?---\s*\r?\n(.*?)\r?\n---(?:\r?\n|$)')
    if (-not $fm.Success) { return $false }
    $block = [regex]::Match($fm.Groups[1].Value,
        '(?m)^(?<indent>[ \t]*)evidence:[ \t]*(?<value>[^\r\n]*)(?<rest>(?:\r?\n[ \t]+[^\r\n]*)*)')
    if ($block.Success) {
        $value = ($block.Groups['value'].Value -replace '\s+#.*$', '').Trim()
        if ($value -match '^\[.*\]$') {
            $items = $value.Trim('[', ']') -split ','
            foreach ($item in $items) {
                $named = $item.Trim().Trim([char]34, [char]39)
                if ($named -and $named -notmatch '^(null|~)$') { return $true }
            }
        } elseif (-not $value) {
            $indent = $block.Groups['indent'].Value.Length
            foreach ($line in ($block.Groups['rest'].Value -split '\r?\n')) {
                if (-not $line.Trim() -or $line.TrimStart().StartsWith('#')) { continue }
                if (($line.Length - $line.TrimStart().Length) -le $indent) { break }
                if ($line -match '^\s+-\s+(.+)$') {
                    $named = ($Matches[1] -replace '\s+#.*$', '').Trim().Trim([char]34, [char]39)
                    # Mappings need a locator, not just a kind label.
                    if ($named -notmatch '^[A-Za-z_]+:\s' -and $named -and $named -notmatch '^(null|~)$') {
                        return $true
                    }
                }
                if ($line -match '^\s+(?:-\s+)?locator:\s*(.+)$') {
                    $named = ($Matches[1] -replace '\s+#.*$', '').Trim().Trim([char]34, [char]39)
                    if ($named -and $named -notmatch '^(null|~)$') { return $true }
                }
            }
        }
    }
    $verification = Get-FrontmatterField $path 'verification'
    $sourceRef = Get-FrontmatterField $path 'source_ref'
    return ($verification -eq 'verified' -and $sourceRef -and $sourceRef -notmatch '^(null|~)$')
}
function Validate-Skill([string]$p, [string]$folder) {
    if (-not (Test-Path -LiteralPath $p)) { return $false }
    $raw = [IO.File]::ReadAllText($p, [Text.Encoding]::UTF8)
    $fm = [regex]::Match($raw, '(?ms)^---\s*(.*?)\s*---')
    if (-not $fm.Success) { return $false }
    $nm = [regex]::Match($fm.Groups[1].Value, '(?m)^name:\s*["'']?([^"''\r\n]+)')
    $ds = [regex]::IsMatch($fm.Groups[1].Value, '(?m)^description\s*:')
    return ($nm.Success -and $ds -and $nm.Groups[1].Value.Trim() -eq $folder)
}
# A portable agent is deliberately a small subset of Claude's YAML schema.
# A Claude tool allowlist/denylist, permissions, hooks, model alias etc. cannot be
# carried into Codex as a real access-control boundary. Refuse, do not approximate.
function Convert-ClaudeAgentToToml([string]$raw, [string]$name) {
    $m = [regex]::Match($raw, '\A---[ \t]*\r?\n([\s\S]*?)\r?\n---[ \t]*\r?\n([\s\S]*)\z')
    if (-not $m.Success) { throw "Invalid agent frontmatter: $name" }
    $fields = @{}; $key = ''; $folded = $false
    foreach ($line in ($m.Groups[1].Value -split '\r?\n')) {
        if ($line -match '^([A-Za-z][A-Za-z0-9_-]*):[ \t]*(.*)$') {
            $key = $Matches[1]; $value = $Matches[2].Trim()
            if ($key -cnotin @('name','description','model') -or $fields.ContainsKey($key)) {
                throw "Unsupported or duplicate Claude field '$key' in $name; no Codex publication"
            }
            $folded = $key -eq 'description' -and $value -in @('>','>-')
            $fields[$key] = if ($folded) { '' } else { $value }
        } elseif ($folded -and $line -match '^  +\S') {
            $fields[$key] = ($fields[$key] + ' ' + $line.Trim()).Trim()
        } elseif ($line.Trim()) { throw "Unsupported YAML structure in $name" }
        else { throw "Unsupported blank line in frontmatter of $name" }
    }
    if ($fields.name -cne $name -or $name -notmatch '^[a-zA-Z0-9_-]+$' -or -not $fields.description) {
        throw "Missing description or nonmatching agent name in $name"
    }
    if ($fields.ContainsKey('model') -and $fields.model -cne 'inherit') { throw "Unsupported Claude model in $name" }
    $desc = $fields.description
    if ($desc.StartsWith('"')) {
        try { $parsed = @(ConvertFrom-Json ('[' + $desc + ']')); if ($parsed.Count -ne 1 -or $parsed[0] -isnot [string]) { throw 'not a single string' }; $desc = $parsed[0] } catch { throw "Unsupported quoted description in $name" }
    } elseif ($desc.StartsWith("'") -and $desc.EndsWith("'")) {
        $desc = $desc.Substring(1,$desc.Length-2).Replace("''","'")
    } elseif ($desc -match '^[[{&*!|>@%]' -or $desc -match '\s#|:\s') {
        throw "Unsupported description syntax in $name"
    }
    if ($desc -isnot [string] -or -not $desc.Trim()) { throw "Empty or invalid description in $name" }
    $instructions = $m.Groups[2].Value.Trim()
    if (-not $instructions) { throw "Missing agent instructions in $name" }
    # JSON basic strings use the same escapes as TOML for these characters.
    # Encode DEL explicitly as TOML disallows literal DEL.
    $q = { param($v) (ConvertTo-Json -InputObject ([string]$v) -Compress).Replace([string][char]127,'\u007f') }
    return ('name = ' + (& $q $name) + "`r`n" +
        'description = ' + (& $q $desc) + "`r`n" +
        'developer_instructions = ' + (& $q $instructions) + "`r`n")
}
# The manifest is created only by an explicit author action. A receiving machine
# must never seal whatever incomplete subset happens to have arrived.
function Get-SkillInventory([string]$folder) {
    $root = Get-Item -LiteralPath $folder -Force
    if ($root.LinkType) { throw "Linked skill folder: $folder" }
    $items = @(Get-ChildItem -LiteralPath $folder -Recurse -Force)
    if (@($items | Where-Object LinkType).Count) { throw "Linked skill contents: $folder" }
    $files = @($items | Where-Object { -not $_.PSIsContainer -and $_.FullName -ne (Join-Path $folder '_dotori-bundle.json') })
    return @($files | Sort-Object FullName | ForEach-Object {
        [pscustomobject]@{ path=$_.FullName.Substring($folder.TrimEnd('\').Length).TrimStart('\').Replace('\','/'); sha256=(Hash-File $_.FullName) }
    })
}
function Assert-SkillBundle([string]$folder) {
    $manifest = Join-Path $folder '_dotori-bundle.json'
    $actual = @(Get-SkillInventory $folder)
    if (-not (Test-Path -LiteralPath $manifest -PathType Leaf)) { throw "Unsealed skill: $folder (run SealSkill on author PC)" }
    $bundle = Get-Content -LiteralPath $manifest -Raw -Encoding UTF8 | ConvertFrom-Json
    if ($bundle.schema -ne 1 -or $null -eq $bundle.files -or @($bundle.files).Count -ne $actual.Count) { throw "Incomplete skill bundle: $folder" }
    $expected = @{}
    foreach ($entry in $bundle.files) {
        if ($entry.path -isnot [string] -or $entry.sha256 -notmatch '^[0-9a-fA-F]{64}$' -or $expected.ContainsKey($entry.path)) { throw "Invalid skill inventory: $folder" }
        $expected[$entry.path] = $entry.sha256
    }
    foreach ($entry in $actual) {
        if (-not $expected.ContainsKey($entry.path) -or $entry.sha256 -ne $expected[$entry.path]) { throw "Skill hash mismatch: $($entry.path)" }
    }
    return $actual
}
function Publish-SkillBundle([string]$source,[string]$dest) {
    # Stage beside the destination for a same-volume directory rename. A failed
    # check or copy leaves the installed tree intact; a rename failure rolls back.
    $parent = Split-Path -Parent $dest
    Ensure-Dir $parent
    $suffix = [Guid]::NewGuid().ToString('N')
    $stage = Join-Path $parent ('.dotori-stage-' + $suffix)
    $backup = Join-Path $parent ('.dotori-old-' + $suffix)
    try {
        Copy-Item -LiteralPath $source -Destination $stage -Recurse -Force
        $null = Assert-SkillBundle $stage
        if (Test-Path -LiteralPath $dest) {
            if (Test-Path -LiteralPath (Join-Path $dest '_dotori-bundle.json')) {
                $null = Assert-SkillBundle $dest
            } else {
                # A first seal can adopt an identical existing legacy copy. Never
                # overwrite an unowned different tree or silently remove extra files.
                $oldInventory = @(Get-SkillInventory $dest)
                $newInventory = @(Get-SkillInventory $stage)
                if (($oldInventory | ConvertTo-Json -Compress) -cne ($newInventory | ConvertTo-Json -Compress)) { throw "Existing unsealed skill differs: $dest; review and back up manually" }
            }
            if ((Hash-File (Join-Path $stage '_dotori-bundle.json')) -eq (Hash-File (Join-Path $dest '_dotori-bundle.json'))) { return }
            Move-Item -LiteralPath $dest -Destination $backup
        }
        try { Move-Item -LiteralPath $stage -Destination $dest }
        catch {
            if (Test-Path -LiteralPath $backup) { Move-Item -LiteralPath $backup -Destination $dest }
            throw
        }
        if (Test-Path -LiteralPath $backup) { Remove-Item -LiteralPath $backup -Recurse -Force }
    } finally {
        if (Test-Path -LiteralPath $stage) { Remove-Item -LiteralPath $stage -Recurse -Force }
    }
}
# A missing or malformed explicit policy never silently opens native stores.
function Get-NativeMemoryPolicy([string]$path,[bool]$legacy) {
    if (-not (Test-Path -LiteralPath $path)) { return [pscustomobject]@{claude=$legacy;codex=$legacy;retired=@()} }
    $policy = Get-Content -LiteralPath $path -Raw -Encoding UTF8 | ConvertFrom-Json
    if ($policy.claude -isnot [bool] -or $policy.codex -isnot [bool] -or $null -eq $policy.retired) { throw 'Invalid native memory policy' }
    foreach ($item in $policy.retired) {
        if ($item -isnot [string] -or $item -notmatch '^memory/(claude-handoff|claude-handoff-archive|codex-handoff)/[^:*?\x00-\x1f]+\.md$' -or $item -match '(^|/)\.\.?(/|$)|\\') { throw 'Invalid retired memory path' }
    }
    return $policy
}
function Test-RetiredMemory([string]$relative) {
    return ($relative.Replace('\','/') -in @($memoryPolicy.retired))
}
function Copy-ClaudeArchive([string]$source,[string]$target) {
    if (-not $memoryPolicy.claude -or -not (Test-Path -LiteralPath $source)) { return }
    foreach ($file in Get-ChildItem -LiteralPath $source -File -Recurse) {
        $rel = $file.FullName.Substring($source.TrimEnd('\').Length).TrimStart('\')
        if (Test-RetiredMemory (Join-Path 'memory\claude-handoff' $rel)) { continue }
        $dest = Join-Path $target $rel
        Ensure-Dir (Split-Path -Parent $dest)
        Copy-Item -LiteralPath $file.FullName -Destination $dest -Force
    }
}
function Install-LocalRunner {
    # Execution is local; the shared vault contains data, not the code that hooks run.
    # Keep the exact source hash in the local launcher, refreshed only on Initialize.
    Ensure-Dir $MirrorRoot
    $code = Join-Path $MirrorRoot 'dotori-local-core.ps1'
    $source = [IO.Path]::GetFullPath($PSCommandPath)
    if ($source -ne [IO.Path]::GetFullPath($code)) {
        Write-Utf8 $code ([IO.File]::ReadAllText($source,[Text.Encoding]::UTF8))
    }
    $params = [ordered]@{VaultRoot=$VaultRoot;ClaudeRoot=[IO.Path]::GetFullPath($ClaudeRoot);ClaudeHome=[IO.Path]::GetFullPath($ClaudeHome);CodexHome=[IO.Path]::GetFullPath($CodexHome);
        AntigravityHome=[IO.Path]::GetFullPath($AntigravityHome);MirrorRoot=$MirrorRoot;MachineKey=$machine;ExtraWorkspace=@($ExtraWorkspace);
        StaleHandoffDays=$StaleHandoffDays;KeepBackups=$KeepBackups}
    $json = $params | ConvertTo-Json -Depth 4 -Compress
    $launcher = @'
$ErrorActionPreference = 'Stop'
$core = Join-Path $PSScriptRoot 'dotori-local-core.ps1'
if ((Get-FileHash -LiteralPath $core -Algorithm SHA256).Hash -ne '__HASH__') { throw 'DOTORI local core hash mismatch; review and Initialize explicitly.' }
$config = ConvertFrom-Json '__CONFIG__'
$bound = @{}
foreach ($p in $config.PSObject.Properties) { $bound[$p.Name] = $p.Value }
& $core -Mode Sync @bound
exit $LASTEXITCODE
'@
    $launcher = $launcher.Replace('__HASH__',(Hash-File $code)).Replace('__CONFIG__',$json.Replace("'","''"))
    Write-Utf8 $localRunner $launcher -Bom
}
function Prune-Backups {
    $root = $backupRoot
    if (-not (Test-Path -LiteralPath $root)) { return }
    $dirs = @(Get-ChildItem -LiteralPath $root -Directory | Sort-Object LastWriteTime -Descending)
    if ($KeepBackups -lt 0) { $KeepBackups = 0 }
    $dirs | Select-Object -Skip $KeepBackups | ForEach-Object {
        Remove-Item -LiteralPath $_.FullName -Recurse -Force
    }
}
function Add-HookCommand([string]$jsonPath, [string]$command, [string]$hookName = 'SessionStart') {
    # Deliberately do not create the file: fabricating another tool's settings file is a
    # good way to overwrite defaults it has not written yet. But say so. Returning in
    # silence meant an install on a machine where the runtime was not yet present finished
    # with exit code 0, reported success, and installed no hook at all - while the
    # documentation promised it would run at every session from then on.
    if (-not (Test-Path -LiteralPath $jsonPath)) {
        $script:hooksSkipped += $jsonPath
        return
    }
    $j = Get-Content -LiteralPath $jsonPath -Raw -Encoding UTF8 | ConvertFrom-Json
    if (-not $j.PSObject.Properties['hooks']) { $j | Add-Member NoteProperty hooks ([pscustomobject]@{}) }
    elseif ($null -eq $j.hooks) { $j.hooks = [pscustomobject]@{} }
    if (-not $j.hooks.PSObject.Properties[$hookName]) { $j.hooks | Add-Member NoteProperty $hookName @() }
    $legacyCommand = 'powershell -NoProfile -ExecutionPolicy Bypass -File "' + $syncScript + '" -Mode Sync'
    $groups = @()
    foreach ($group in @($j.hooks.$hookName)) {
        $before = @($group.hooks)
        $group.hooks = @($before | Where-Object { $_.command -ne $legacyCommand -and $_.command -ne $command })
        if ($group.hooks.Count -gt 0 -or $before.Count -eq 0) { $groups += $group }
    }
    # DOTORI owns its own matcher-free group. Never attach it to another hook's matcher.
    $groups += [pscustomobject]@{ hooks = @([pscustomobject]@{type='command';command=$command}) }
    $j.hooks.$hookName = @($groups)
    # Only write when the result actually differs. Every write here is a full
    # ConvertFrom-Json/ConvertTo-Json round trip of somebody's live runtime settings, and
    # PowerShell 5.1's serializer is not lossless (it escapes non-ASCII to \uXXXX,
    # reformats, and truncates past -Depth). Doing that unconditionally meant a rewrite of
    # settings.json on every single invocation. Comparing first makes the no-op case a
    # read, which is what it should always have been.
    $rendered = $j | ConvertTo-Json -Depth 20
    $current = Get-Content -LiteralPath $jsonPath -Raw -Encoding UTF8
    if ($current -eq $rendered) { return }
    $backup = Join-Path $backupRoot (Get-Date -Format 'yyyyMMdd-HHmmss')
    Ensure-Dir $backup
    Backup-File $jsonPath $backup
    Write-Utf8 $jsonPath $rendered
}
function Expand-UserRules([string]$text) {
    # A shared rules source may carry {{USER_RULES}} (and {{USER_RULES_STAMP}}): the
    # published copy then contains the full text of the vault's user-rules.md. A line that
    # only says "read user-rules.md at session start" was not followed in blind tests by any
    # runtime; the text a runtime receives at session start is the only delivery that held.
    # The body's own H1 is dropped and its headings demoted one level, so they nest under
    # the section that hosts them. Sources without the placeholder are published unchanged.
    if ($null -eq $text -or $text.IndexOf('{{USER_RULES') -lt 0) { return $text }
    $src = Join-Path $shared 'user-rules.md'
    if (-not (Test-Path -LiteralPath $src)) {
        $body = '(user-rules.md not found at sync time: ' + $src + ')'
        $stamp = $src
    } else {
        $raw = [IO.File]::ReadAllText($src, [Text.Encoding]::UTF8).TrimStart([char]0xFEFF).Replace("`r", '')
        $lines = @($raw -split "`n")
        if ($lines.Count -gt 1 -and $lines[0] -match '^#\s') { $lines = @($lines[1..($lines.Count - 1)]) }
        $lines = @($lines | ForEach-Object { if ($_ -match '^#{1,5}\s') { '#' + $_ } else { $_ } })
        $body = ($lines -join "`n").Trim()
        $stamp = 'user-rules.md (' + (Get-Item -LiteralPath $src).LastWriteTime.ToString('yyyy-MM-dd HH:mm') + ')'
    }
    $text = $text.Replace('{{USER_RULES_STAMP}}', $stamp)
    return $text.Replace('{{USER_RULES}}', $body)
}
function Get-CodexHookTrust {
    # Read-only: ask a Codex app-server for its hook inventory (hooks/list) and return
    # @( @{ command; status } ) for user-config hooks, or $null when no Codex answers.
    # Codex runs a user hook only after the person approves it, and an unapproved or
    # changed one is skipped without a word in the session. Writing hooks.json alone
    # therefore says nothing about whether the hook will ever run.
    $exe = $null
    $npmExe = Join-Path $env:APPDATA 'npm\node_modules\@openai\codex\node_modules\@openai\codex-win32-x64\vendor\x86_64-pc-windows-msvc\bin\codex.exe'
    if (Test-Path -LiteralPath $npmExe) { $exe = $npmExe }
    if (-not $exe) {
        $rel = Join-Path $CodexHome 'packages\app-server-daemon\releases'
        if (Test-Path -LiteralPath $rel) {
            $exe = Get-ChildItem -LiteralPath $rel -Directory | Sort-Object LastWriteTime -Descending |
                ForEach-Object { Join-Path $_.FullName 'bin\codex.exe' } |
                Where-Object { Test-Path -LiteralPath $_ } | Select-Object -First 1
        }
    }
    if (-not $exe) { return $null }
    $psi = New-Object System.Diagnostics.ProcessStartInfo
    $psi.FileName = $exe
    $psi.Arguments = 'app-server'
    $psi.UseShellExecute = $false
    $psi.RedirectStandardInput = $true
    $psi.RedirectStandardOutput = $true
    $psi.RedirectStandardError = $true
    $psi.CreateNoWindow = $true
    $psi.StandardOutputEncoding = New-Object System.Text.UTF8Encoding($false)
    # Ask about this run's Codex home, not whatever the environment points at.
    $psi.EnvironmentVariables['CODEX_HOME'] = $CodexHome
    $p = $null
    try {
        $p = [Diagnostics.Process]::Start($psi)
        $null = $p.StandardError.ReadToEndAsync()
        # Windows PowerShell's StandardInput writer has already put a UTF-8 BOM into the
        # pipe by the time it is handed over. A first line starting with a BOM does not
        # parse, so initialize would never be answered. A blank first line carries it.
        $stdin = New-Object System.IO.StreamWriter($p.StandardInput.BaseStream, (New-Object System.Text.UTF8Encoding($false)))
        $stdin.NewLine = "`n"
        $stdin.WriteLine('')
        $deadline = (Get-Date).AddSeconds(25)
        $script:cxTask = $null
        $readId = {
            param($wantId)
            while ((Get-Date) -lt $deadline) {
                # One pending read at a time: a second ReadLineAsync while one is outstanding throws.
                if (-not $script:cxTask) { $script:cxTask = $p.StandardOutput.ReadLineAsync() }
                $left = [int][Math]::Max(100, ($deadline - (Get-Date)).TotalMilliseconds)
                if (-not $script:cxTask.Wait($left)) { return $null }
                $line = $script:cxTask.Result
                $script:cxTask = $null
                if ($null -eq $line) { return $null }
                try { $o = $line | ConvertFrom-Json } catch { continue }
                if ($o.PSObject.Properties.Name -contains 'id' -and $o.id -eq $wantId) { return $o }
            }
            return $null
        }
        # Requests sent before initialize is answered are refused ("Not initialized").
        # Flush() also empties the pipe's own buffer; AutoFlush alone does not.
        $stdin.WriteLine('{"jsonrpc":"2.0","id":1,"method":"initialize","params":{"clientInfo":{"name":"dotori","version":"1"}}}')
        $stdin.Flush()
        $init = & $readId 1
        if (-not $init -or $init.error) { return $null }
        $stdin.WriteLine('{"jsonrpc":"2.0","method":"initialized","params":{}}')
        $stdin.WriteLine('{"jsonrpc":"2.0","id":2,"method":"hooks/list","params":{}}')
        $stdin.Flush()
        $resp = & $readId 2
        if (-not $resp -or $resp.error) { return $null }
        $list = @()
        foreach ($d in @($resp.result.data)) {
            foreach ($h in @($d.hooks)) {
                if ($h.source -eq 'user') { $list += [pscustomobject]@{ command = [string]$h.command; status = [string]$h.trustStatus } }
            }
        }
        return ,$list
    } catch {
    } finally {
        if ($p -and -not $p.HasExited) { try { $p.Kill() } catch { } }
    }
    return $null
}
function Get-InstallCheck([string]$hookCommand) {
    # One line per thing a person would otherwise find out only by testing: is each runtime
    # reading what was published, and is anything waiting on a person. [TODO] lines name the
    # action, [CHECK] lines name where to look, [OK] and [--] need nothing.
    $lines = @('Install check')
    $todo = 0; $check = 0
    # "Contains user-rules.md" means: the source asks for it and the published copy no
    # longer has the placeholder. A stamp line is optional in a source, so it is no proof.
    $carriesRules = {
        param([string]$sourceText, [string]$publishedText)
        $sourceText.Contains('{{USER_RULES}}') -and $publishedText -and -not $publishedText.Contains('{{USER_RULES')
    }
    # Claude
    if (Test-Path -LiteralPath $ClaudeHome) {
        $settingsPath = Join-Path $ClaudeHome 'settings.json'
        $claudeCmds = @()
        if (Test-Path -LiteralPath $settingsPath) {
            try {
                $sj = [IO.File]::ReadAllText($settingsPath, [Text.Encoding]::UTF8) | ConvertFrom-Json
                if ($sj.hooks) {
                    foreach ($ev in $sj.hooks.PSObject.Properties) { foreach ($g in @($ev.Value)) { foreach ($h in @($g.hooks)) { $claudeCmds += [string]$h.command } } }
                }
            } catch { }
        }
        if ($claudeCmds -contains $hookCommand) { $lines += '[OK] Claude: session hook installed in settings.json' }
        else { $lines += '[CHECK] Claude: no session hook in settings.json - the file may not exist yet; open Claude Code once, then run Initialize again'; $check++ }
        $routerSource = Join-Path $shared 'source\claude-CLAUDE.md'
        $routerOut = Join-Path $ClaudeHome 'CLAUDE.md'
        if (Test-Path -LiteralPath $routerSource) {
            $routerText = if (Test-Path -LiteralPath $routerOut) { [IO.File]::ReadAllText($routerOut, [Text.Encoding]::UTF8) } else { '' }
            if ($routerText -match '(?m)^@\S*user-rules\.md') { $lines += '[OK] Claude: the router imports user-rules.md' }
            else { $lines += '[CHECK] Claude: source\claude-CLAUDE.md has no @ import of user-rules.md - see docs/routing.md'; $check++ }
        } else { $lines += '[--] Claude: no shared router source; your CLAUDE.md is left alone' }
    } else { $lines += '[--] Claude Code: not installed on this machine' }
    # Codex
    if ($hasCodex) {
        $codexSource = Join-Path $shared 'source\codex-AGENTS.md'
        if (Test-Path -LiteralPath $codexSource) {
            $agentsOut = Join-Path $CodexHome 'AGENTS.md'
            $agentsText = if (Test-Path -LiteralPath $agentsOut) { [IO.File]::ReadAllText($agentsOut, [Text.Encoding]::UTF8) } else { '' }
            if (& $carriesRules ([IO.File]::ReadAllText($codexSource, [Text.Encoding]::UTF8)) $agentsText) { $lines += '[OK] Codex: AGENTS.md contains the user-rules.md text' }
            else { $lines += '[CHECK] Codex: AGENTS.md does not contain user-rules.md - put a {{USER_RULES}} line in source\codex-AGENTS.md'; $check++ }
        } else { $lines += '[--] Codex: no shared rules source; your AGENTS.md is left alone' }
        $hooksPath = Join-Path $CodexHome 'hooks.json'
        if (-not (Test-Path -LiteralPath $hooksPath)) {
            $lines += '[CHECK] Codex: no hooks.json - open Codex once, then run Initialize again'; $check++
        } else {
            $trust = Get-CodexHookTrust
            if ($null -eq $trust) {
                $lines += '[CHECK] Codex: could not read hook approval - review DOTORI commands and pending approvals in Codex app > Settings > Hooks > User config; leave unapproved if scope is unclear'; $check++
            } else {
                $ours = @($trust | Where-Object { $_.command -eq $hookCommand })
                $waiting = @($ours | Where-Object { $_.status -ne 'trusted' -and $_.status -ne 'managed' }).Count
                if (-not $ours.Count) { $lines += '[CHECK] Codex: the session hook is not in Codex''s hook list - run Initialize again'; $check++ }
                elseif ($waiting) { $lines += ('[TODO] Codex: {0} session hook(s) wait for approval and will not run until approved. Review each DOTORI command and other pending hooks in Codex app > Settings > Hooks > User config; do not approve all blindly' -f $waiting); $todo++ }
                else { $lines += ('[OK] Codex: session hook approved ({0})' -f $ours.Count) }
            }
        }
    } else { $lines += '[--] Codex: not installed on this machine' }
    # Antigravity
    if ($hasAntigravity) {
        $agSource = Join-Path $shared 'source\antigravity-GEMINI.md'
        $agRules = Join-Path $antigravityPlugin 'rules\AGENTS.md'
        if (Test-Path -LiteralPath $agSource) {
            $agText = if (Test-Path -LiteralPath $agRules) { [IO.File]::ReadAllText($agRules, [Text.Encoding]::UTF8) } else { '' }
            $bytes = [Text.Encoding]::UTF8.GetByteCount($agText)
            if (-not $agText) { $lines += '[CHECK] Antigravity: plugins\dotori\rules\AGENTS.md was not written'; $check++ }
            elseif ($bytes -gt 24000) { $lines += ('[CHECK] Antigravity: the rules file is {0} bytes; Antigravity cuts rule files at 24000' -f $bytes); $check++ }
            elseif (& $carriesRules ([IO.File]::ReadAllText($agSource, [Text.Encoding]::UTF8)) $agText) { $lines += ('[OK] Antigravity: global plugin rules include user-rules.md ({0} bytes)' -f $bytes) }
            else { $lines += ('[OK] Antigravity: global plugin rules published ({0} bytes); add a {{{{USER_RULES}}}} line to the source to include user-rules.md' -f $bytes) }
        } else { $lines += '[--] Antigravity: no shared rules source' }
        if ($antigravityPublished) { $lines += '[TODO] Antigravity: rules were just published - restart the app and check Customizations > Installed lists the dotori plugin'; $todo++ }
        $legacyGemini = Join-Path (Split-Path (Split-Path $AntigravityHome)) 'GEMINI.md'
        if (Test-Path -LiteralPath $legacyGemini) { $lines += ('[CHECK] Antigravity: {0} is not loaded as a global rule; its job is now the dotori plugin. Compare, then delete it yourself' -f $legacyGemini); $check++ }
    } else { $lines += '[--] Antigravity: not installed on this machine' }
    foreach ($id in $otherRuntimesDone) { if ($unlistedRuntimes -notcontains $id) { $lines += ('[OK] Other AI tool connected: ' + $id) } }
    foreach ($id in $unlistedRuntimes) { $lines += ('[CHECK] ' + $id + ' looks like an AI tool and was connected by guess; confirm it in config\runtimes.json (docs/routing.md)'); $check++ }
    foreach ($p in $runtimeProblems) { $lines += ('[CHECK] AI tool not connected - ' + $p); $check++ }
    if ($todo -or $check) { $lines += ('{0} to do, {1} to check.' -f $todo, $check) } else { $lines += 'Nothing left to do.' }
    return $lines
}
function Invoke-MirrorCommit([string]$summary) {
    # History for the vault without putting .git inside iCloud: the git dir lives in
    # MirrorRoot and only the work tree points at the vault. Two machines syncing the
    # same .git through iCloud would corrupt the repository.
    $prev = $ErrorActionPreference
    $ErrorActionPreference = 'Continue'
    try {
        if (-not (Get-Command git -ErrorAction SilentlyContinue)) { return 'git not found' }
        function Invoke-CheckedMirrorGit {
            $result = @(& git --git-dir=$gitDir --work-tree=$shared @args)
            if ($LASTEXITCODE -ne 0) { throw "git $($args[0]) failed (exit $LASTEXITCODE)" }
            return $result
        }
        if (-not (Test-Path -LiteralPath (Join-Path $gitDir 'HEAD'))) {
            Ensure-Dir $MirrorRoot
            Invoke-CheckedMirrorGit init -b main | Out-Null
            Invoke-CheckedMirrorGit config core.autocrlf false | Out-Null
            Invoke-CheckedMirrorGit config user.name 'ai-shared-sync' | Out-Null
            Invoke-CheckedMirrorGit config user.email 'sync@localhost' | Out-Null
            # Try to continue origin's history rather than diverge from it. Best-effort:
            # offline, no origin yet, or an unreachable repo must not block the sync session.
            if ($vaultGitOrigin) {
                Invoke-CheckedMirrorGit remote add origin $vaultGitOrigin | Out-Null
                & git --git-dir=$gitDir --work-tree=$shared fetch origin main | Out-Null
                if ($LASTEXITCODE -ne 0) { Write-Warning "Git origin fetch failed (exit $LASTEXITCODE); retaining local history." }
                $originHead = (& git --git-dir=$gitDir rev-parse origin/main 2>$null)
                if ($LASTEXITCODE -eq 0 -and $originHead) {
                    Invoke-CheckedMirrorGit symbolic-ref HEAD refs/heads/main | Out-Null
                    Invoke-CheckedMirrorGit update-ref refs/heads/main $originHead.Trim() | Out-Null
                }
            }
        }
        # Regenerated every session; tracking them would create an empty commit each start.
        $exclude = Join-Path $gitDir 'info\exclude'
        Ensure-Dir (Split-Path $exclude)
        # .brain/* (not .brain/) so the README stays re-includable - git cannot negate a
        # path whose parent directory is excluded. The old one-line ".brain/index.sqlite3"
        # missed iCloud conflict copies ("index 12.sqlite3"), which put 156 junk commits
        # into the mirror by 2026-08-27.
        # graph.json belongs here for the same reason workspace.json does: the editor
        # rewrites it, every machine rewrites its own, and a cloud folder turns that into
        # conflict copies ("graph 2.json" .. "graph 8.json" had accumulated by 2026-08-29).
        # Anything several machines rewrite on their own schedule is editor state, not
        # vault content.
        Write-Utf8 $exclude ".obsidian/workspace.json`r`n.obsidian/workspace-mobile.json`r`n.obsidian/graph.json`r`n.obsidian/graph *.json`r`nsync/sync-manifest*.json`r`nsync/sync-log*.md`r`nbackups/`r`n.brain/*`r`n!.brain/README.md`r`nscripts/__pycache__/`r`n"
        Invoke-CheckedMirrorGit add -A | Out-Null
        $pending = @(Invoke-CheckedMirrorGit status --porcelain)
        if ($pending.Count -eq 0) { return 'no changes' }
        Invoke-CheckedMirrorGit commit -q -m $summary | Out-Null
        return ('committed ' + $pending.Count + ' path(s)')
    } catch {
        return ('git failed: ' + $_.Exception.Message)
    } finally {
        $ErrorActionPreference = $prev
    }
}

if ($Mode -eq 'SealSkill') {
    if ($SkillName -notmatch '^[a-zA-Z0-9][a-zA-Z0-9_-]{0,79}$') { throw 'SealSkill needs an explicit -SkillName' }
    $folder = Join-Path $skills $SkillName
    if (-not (Validate-Skill (Join-Path $folder 'SKILL.md') $SkillName)) { throw 'Invalid skill' }
    $inventory = @(Get-SkillInventory $folder)
    Write-Utf8 (Join-Path $folder '_dotori-bundle.json') ([ordered]@{schema=1;files=$inventory} | ConvertTo-Json -Depth 5)
    $null = Assert-SkillBundle $folder
    Write-Host "Sealed $SkillName ($($inventory.Count) files); now run Sync"
    return
}
if (-not (Test-Path -LiteralPath $VaultRoot)) {
    if ($Mode -eq 'Initialize') {
        # Create the vault folder, but not the road to it. The default path points inside
        # a particular cloud client's folder, and Ensure-Dir happily builds that whole
        # chain - so on a machine without that client installed, Initialize used to create
        # an ordinary local directory that merely looked like a synced one, report success,
        # and exit 0. Syncing is the entire point of this tool, so "installed, silently
        # syncing nothing" is the worst state it can be in. If the parent does not exist,
        # the location does not exist, and the user has to say where the vault should live.
        $vaultParent = Split-Path -Path $VaultRoot -Parent
        if ($vaultParent -and -not (Test-Path -LiteralPath $vaultParent)) {
            throw ("Cannot create the vault at $VaultRoot - its parent folder " +
                "$vaultParent does not exist. This usually means the default path assumes " +
                "a cloud client you do not have installed. Pass -VaultRoot pointing at a " +
                "folder inside whichever synced folder you actually use - " +
                (Get-SyncServiceExamples) + " - for example: " +
                "-VaultRoot `"`$env:USERPROFILE\Google Drive\dotori-vault`". Any folder " +
                "works; it does not have to be any particular service, and nothing here " +
                "requires a note-taking app.")
        }
        Ensure-Dir $VaultRoot
    }
    elseif ($Mode -ne 'Report') { throw "Vault not found: $VaultRoot" }
}
$syncService = Get-SyncServiceHint $VaultRoot
$machine = Get-MachineKey $MachineKey
$machineFingerprint = Get-MachineFingerprint $MirrorRoot -ReadOnly:($Mode -eq 'Report')
$manifestPath = Join-Path $shared ('sync\sync-manifest-' + $machine + '.json')
$logPath = Join-Path $shared ('sync\sync-log-' + $machine + '.md')
$sharedIndexName = 'MEMORY-' + $machine + '.md'

# Migration from the USERNAME-keyed names. Seed rather than move: deletions are never
# propagated (invariant 2), and an older implementation still running on another machine
# may be reading the old name. Nothing is removed; the stale copies are reported once.
$legacyKey = $env:USERNAME
$legacyLeftovers = @()
if ($Mode -ne 'Report' -and $legacyKey -and $legacyKey -ne $machine) {
    $pairs = @(
        @{ old = (Join-Path $shared ('sync\sync-manifest-' + $legacyKey + '.json')); new = $manifestPath },
        @{ old = (Join-Path $shared ('sync\sync-log-' + $legacyKey + '.md'));        new = $logPath },
        @{ old = (Join-Path $memory ('MEMORY-' + $legacyKey + '.md'));
           new = (Join-Path $memory ('MEMORY-' + $machine + '.md')) }
    )
    foreach ($pair in $pairs) {
        if ((Test-Path -LiteralPath $pair.old) -and -not (Test-Path -LiteralPath $pair.new)) {
            Ensure-Dir (Split-Path $pair.new)
            Copy-Item -LiteralPath $pair.old -Destination $pair.new -Force
        }
        if (Test-Path -LiteralPath $pair.old) { $legacyLeftovers += $pair.old }
    }
}

# Collision check. If the manifest under this key was last written by a different
# installation, two machines are sharing one key and each is about to overwrite the
# other's baseline - the failure per-machine naming exists to prevent. Refuse rather
# than proceed: a wrong baseline silently mis-reconciles memory.
$machineCollision = $null
if (Test-Path -LiteralPath $manifestPath) {
    try {
        $probe = Get-Content -LiteralPath $manifestPath -Raw -Encoding UTF8 | ConvertFrom-Json
        # Ask whether the property exists rather than reading it blind: a manifest written
        # before fingerprints existed has no such key, and under StrictMode reading it
        # throws. That was landing in the catch below, so a legacy manifest skipped the
        # check for the right reason by the wrong mechanism.
        $recorded = $null
        if ($probe.PSObject.Properties['machineFingerprint']) {
            $recorded = $probe.PSObject.Properties['machineFingerprint'].Value
        }
        if ($recorded -and $recorded -ne $machineFingerprint) {
            $machineCollision = $recorded
        }
    } catch { }
}
if ($machineCollision) {
    throw ("Machine key collision: '$machine' is already in use by a different machine " +
        "(fingerprint $machineCollision, this machine is $machineFingerprint). Two machines " +
        "sharing one key overwrite each other's sync baseline and memory index, which is the " +
        "failure per-machine naming exists to prevent - see docs/multi-machine.md. Pass " +
        "-MachineKey with a name unique to this machine, for example: -MachineKey `"$machine-2`".")
}

# A missing consumer is not a failure: this hook runs at every session start and must
# never take the session down just because one runtime is absent on this machine.
$hasClaudeRoot = Test-Path -LiteralPath $ClaudeRoot
$hasCodex = Test-Path -LiteralPath $CodexHome
# Antigravity is present only where its global config root exists.
$hasAntigravity = Test-Path -LiteralPath $AntigravityHome
$antigravityPlugin = Join-Path $AntigravityHome 'plugins\dotori'
# Every other AI tool. Claude, Codex and Antigravity have their own code in this
# script; adding a tool used to mean adding more of it. Everything else is one row: where the
# tool keeps its home, its always-loaded rules file, and its skills folder. A tool is used
# when its home exists. Rows in the vault's config\runtimes.json add tools or replace rows
# here by id, and travel to every machine like any shared file.
#   rules    file under home that receives source\common-AGENTS.md inside a marked block
#   skills   folder under home for the shared skills. Empty when the tool already reads
#            ~/.claude/skills: a second copy would list every skill twice
#   context  'cursor': no global rules file exists, so a sessionStart hook delivers them
#   detect   file or folder that must exist under home, when home alone proves nothing
# Checked against each vendor's documentation on 2026-12-25.
$builtInRuntimes = @'
[
 {"id":"agents","name":"tools that read ~/.agents (Kimi Code and others)","home":"~/.agents","rules":"AGENTS.md","always":true},
 {"id":"cursor","name":"Cursor","home":"~/.cursor","context":"cursor"},
 {"id":"grok","name":"Grok Build","home":"~/.grok","env":"GROK_HOME","rules":"rules/dotori.md"},
 {"id":"kimi","name":"Kimi Code","home":"~/.kimi-code","env":"KIMI_CODE_HOME","skills":"skills"},
 {"id":"opencode","name":"OpenCode","home":"~/.config/opencode","rules":"AGENTS.md"},
 {"id":"gemini","name":"Gemini CLI","home":"~/.gemini","detect":"settings.json","rules":"GEMINI.md","skills":"skills"},
 {"id":"qwen","name":"Qwen Code","home":"~/.qwen","rules":"QWEN.md","skills":"skills"},
 {"id":"copilot","name":"GitHub Copilot CLI","home":"~/.copilot","rules":"copilot-instructions.md","skills":"skills"}
]
'@
$runtimeProblems = @()
$unlistedRuntimes = @()
$otherRuntimesDone = @()
function Test-InnerPath([string]$p) { return ($p -and $p -notmatch '(^|[\\/])\.\.([\\/]|$)|[:*?"<>|]' -and $p -notmatch '^[\\/]') }
function Get-OtherRuntimes {
    # Beside .claude, so a run whose homes are redirected never reaches the real ones.
    $userHome = Split-Path $ClaudeHome
    $rows = [ordered]@{}
    $ignore = @()
    foreach ($row in ($builtInRuntimes | ConvertFrom-Json)) { $rows[[string]$row.id] = $row }
    $file = Join-Path $VaultRoot 'config\runtimes.json'
    if (Test-Path -LiteralPath $file) {
        try {
            $extra = [IO.File]::ReadAllText($file, [Text.Encoding]::UTF8).TrimStart([char]0xFEFF) | ConvertFrom-Json
            foreach ($row in @($extra.runtimes | Where-Object { $_ })) { $rows[[string]$row.id] = $row }
            $ignore = @($extra.ignore | Where-Object { $_ })
        } catch { $script:runtimeProblems += 'config/runtimes.json is not readable: ' + $_.Exception.Message }
    }
    $known = @('.claude', '.codex', '.gemini', '.agents', '.ai-shared-sync') | ForEach-Object { Join-Path $userHome $_ }
    $known += @($ClaudeHome, $CodexHome, $MirrorRoot)
    foreach ($row in $rows.Values) {
        $inner = @($row.rules, $row.skills, $row.detect | Where-Object { $_ })
        # The list is shared data. It may only point inside this user's home.
        if ([string]$row.id -notmatch '^[a-z0-9-]+$' -or [string]$row.home -notmatch '^~/' -or -not (Test-InnerPath ([string]$row.home).Substring(2)) -or @($inner | Where-Object { -not (Test-InnerPath $_) }).Count) {
            $script:runtimeProblems += 'config/runtimes.json: row "' + $row.id + '" needs an id, a home starting with ~/ and paths that stay inside it'
            continue
        }
        $path = Join-Path $userHome ([string]$row.home).Substring(2).Replace('/', '\')
        $known += $path
        if ($row.env) { $moved = [Environment]::GetEnvironmentVariable([string]$row.env); if ($moved -and [IO.Path]::IsPathRooted($moved)) { $path = $moved; $known += $path } }
        if (-not $row.always -and -not (Test-Path -LiteralPath $path -PathType Container)) { continue }
        if ($row.detect -and -not (Test-Path -LiteralPath (Join-Path $path $row.detect))) { continue }
        [pscustomobject]@{ id = [string]$row.id; home = $path; rules = [string]$row.rules; skills = [string]$row.skills; context = [string]$row.context }
    }
    # A tool nobody listed yet. A skills folder or an AGENTS.md in a dot folder is the common
    # layout, so it is connected that way now, and reported so someone confirms the row.
    foreach ($base in @($userHome, (Join-Path $userHome '.config'))) {
        if (-not (Test-Path -LiteralPath $base)) { continue }
        foreach ($dir in Get-ChildItem -LiteralPath $base -Directory -Force -ErrorAction SilentlyContinue) {
            if ($base -eq $userHome -and $dir.Name -notlike '.*') { continue }
            if ($known -contains $dir.FullName -or $dir.LinkType) { continue }
            $shown = '~' + $dir.FullName.Substring($userHome.Length).Replace('\', '/')
            if ($ignore -contains $shown) { continue }
            $hasSkills = Test-Path -LiteralPath (Join-Path $dir.FullName 'skills') -PathType Container
            if (-not $hasSkills -and -not (Test-Path -LiteralPath (Join-Path $dir.FullName 'AGENTS.md') -PathType Leaf)) { continue }
            $script:unlistedRuntimes += $shown
            [pscustomobject]@{ id = $shown; home = $dir.FullName; rules = 'AGENTS.md'; skills = $(if ($hasSkills) { 'skills' } else { '' }); context = '' }
        }
    }
}
function Save-RuntimeFile([string]$path, [string]$text) {
    $current = if (Test-Path -LiteralPath $path) { [IO.File]::ReadAllText($path, [Text.Encoding]::UTF8) } else { $null }
    if ($current -ceq $text) { return }
    if ($null -ne $current) {
        $backup = Join-Path $backupRoot (Get-Date -Format 'yyyyMMdd-HHmmss')
        Ensure-Dir $backup
        Copy-Item -LiteralPath $path -Destination (Join-Path $backup ((Split-Path (Split-Path $path) -Leaf) + '-' + (Split-Path $path -Leaf))) -Force
    }
    Write-Utf8 $path $text
}
# Only the marked block is ours. Whatever the person or the tool wrote around it stays.
function Set-RulesBlock([string]$path, [string]$rules) {
    $begin = '<!-- DOTORI:BEGIN generated by sync; edit source/common-AGENTS.md in the shared vault -->'
    $end = '<!-- DOTORI:END -->'
    $block = $begin + "`n" + $rules.Replace("`r", '').Trim() + "`n" + $end
    $text = if (Test-Path -LiteralPath $path) { [IO.File]::ReadAllText($path, [Text.Encoding]::UTF8) } else { '' }
    $from = $text.IndexOf('<!-- DOTORI:BEGIN')
    $to = $text.IndexOf($end)
    if ($from -ge 0 -and $to -gt $from) { $text = $text.Substring(0, $from) + $block + $text.Substring($to + $end.Length) }
    elseif ($from -ge 0 -or $to -ge 0) { throw "damaged DOTORI block, left as it was: $path" }
    elseif ($text.Trim()) { $text = $text.TrimEnd() + "`n`n" + $block + "`n" }
    else { $text = $block + "`n" }
    Save-RuntimeFile $path $text
}
# Cursor keeps user rules in its own settings, not in a file. Its sessionStart hook may add
# context to a new conversation, so the rules are stored as a ready answer and printed.
function Set-CursorContext([string]$cursorHome, [string]$rules) {
    $answer = Join-Path $cursorHome 'dotori-context.json'
    $json = ([ordered]@{ additional_context = $rules.Replace("`r", '') } | ConvertTo-Json -Compress)
    $json = [regex]::Replace($json, '[^\x00-\x7F]', { param($m) '\u' + ([int][char]$m.Value).ToString('x4') })
    $hooksFile = Join-Path $cursorHome 'hooks.json'
    $config = if (Test-Path -LiteralPath $hooksFile) { [IO.File]::ReadAllText($hooksFile, [Text.Encoding]::UTF8).TrimStart([char]0xFEFF) | ConvertFrom-Json } else { [pscustomobject]@{ version = 1; hooks = [pscustomobject]@{} } }
    if ($null -eq $config) { throw "empty hooks file, left as it was: $hooksFile" }
    Save-RuntimeFile $answer $json
    if (-not $config.hooks) { $config | Add-Member -NotePropertyName hooks -NotePropertyValue ([pscustomobject]@{}) -Force }
    $command = 'cmd /c type "' + $answer + '"'
    $entries = @($config.hooks.sessionStart | Where-Object { $_ })
    if (@($entries | Where-Object { $_.command -eq $command }).Count) { return }
    $entries = @($entries | Where-Object { [string]$_.command -notlike '*dotori-context.json*' }) + @([pscustomobject]@{ command = $command })
    $config.hooks | Add-Member -NotePropertyName sessionStart -NotePropertyValue $entries -Force
    Save-RuntimeFile $hooksFile ($config | ConvertTo-Json -Depth 20)
}
$otherRuntimes = @(Get-OtherRuntimes)
if (-not $hasClaudeRoot) { Write-Warning "Claude project root not found, skipping its skill source: $ClaudeRoot" }
if (-not $hasCodex) { Write-Warning "Codex home not found, skipping Codex publication: $CodexHome" }

# The primary project choice is machine-local. A session hook need not repeat it.
$projectState = Join-Path $MirrorRoot 'memory-project.txt'
if (-not $PSBoundParameters.ContainsKey('MemoryProject') -and (Test-Path -LiteralPath $projectState)) {
    $MemoryProject = ([IO.File]::ReadAllText($projectState, [Text.Encoding]::UTF8)).Trim()
}
$policyPath = Join-Path $shared 'memory-policy.json'
$policySeen = Join-Path $MirrorRoot 'memory-policy-seen'
$sharedOnlyMarker = Join-Path $MirrorRoot 'shared-only'
if ($Mode -eq 'Sync' -and $PSBoundParameters.ContainsKey('SharedOnly')) { throw 'Set SharedOnly with Initialize, not Sync.' }
if (-not $PSBoundParameters.ContainsKey('SharedOnly')) { $SharedOnly = Test-Path -LiteralPath $sharedOnlyMarker }
$coreRevision = Hash-Norm $PSCommandPath
$oldManifests = @(Get-ChildItem -LiteralPath (Join-Path $shared 'sync') -Filter 'sync-manifest-*.json' -File -ErrorAction SilentlyContinue)
$legacyMemory = (-not (Test-Path -LiteralPath $policySeen)) -and $oldManifests.Count -gt 0
foreach ($entry in $oldManifests) {
    try { if ((Get-Content -LiteralPath $entry.FullName -Raw -Encoding UTF8 | ConvertFrom-Json).schema -ge 3) { $legacyMemory = $false; break } }
    catch { $legacyMemory = $false; break }
}
$memoryPolicy = Get-NativeMemoryPolicy $policyPath $legacyMemory
# Retired paths are monotonic on each updated PC. A delayed old cloud policy does
# not silently re-enable restoration after this PC has observed a retirement.
$localRetired = @()
if (Test-Path -LiteralPath $policySeen) {
    $prior = Get-Content -LiteralPath $policySeen -Raw -Encoding UTF8 | ConvertFrom-Json
    $localRetired = @($prior.retired | Where-Object { $_ })
}
$memoryPolicy.retired = @(@($memoryPolicy.retired) + $localRetired | Sort-Object -Unique)
if ($Mode -ne 'Report') {
    if (-not (Test-Path -LiteralPath $policyPath) -and -not (Test-Path -LiteralPath $policySeen) -and ($legacyMemory -or $oldManifests.Count -eq 0)) {
        Write-Utf8 $policyPath ($memoryPolicy | ConvertTo-Json -Depth 4)
    }
    if (Test-Path -LiteralPath $policyPath) {
        $seenText = [ordered]@{retired=@($memoryPolicy.retired)} | ConvertTo-Json -Depth 4
        if (-not (Test-Path -LiteralPath $policySeen) -or [IO.File]::ReadAllText($policySeen) -cne $seenText) { Write-Utf8 $policySeen $seenText }
    }
}
$memSelection = Get-MemoryRoot $ClaudeHome $MemoryProject
$memRoot = if ($memoryPolicy.claude) { $memSelection.Root } else { $null }
$memSkipped = if ($memoryPolicy.claude) { @($memSelection.Skipped) } else { @() }
$memSkipped = @($memSkipped | Where-Object { $_ })

function Get-LocalSkillImports {
    $seen = @{}
    foreach ($root in @((Join-Path $ClaudeRoot '.claude\skills'),(Join-Path $ClaudeHome 'skills'))) {
        if (-not (Test-Path -LiteralPath $root)) { continue }
        foreach ($folder in Get-ChildItem -LiteralPath $root -Directory) {
            if (-not $seen.ContainsKey($folder.Name) -and -not (Test-Path -LiteralPath (Join-Path $skills $folder.Name)) -and -not (Test-Path -LiteralPath (Join-Path $folder.FullName '_dotori-bundle.json'))) {
                $seen[$folder.Name] = $true
                $folder
            }
        }
    }
}
function Get-LocalAgentImports {
    $root = Join-Path $ClaudeHome 'agents'
    if (Test-Path -LiteralPath $root) {
        Get-ChildItem -LiteralPath $root -File -Filter '*.md' | Where-Object { -not (Test-Path -LiteralPath (Join-Path $agents $_.Name)) }
    }
}
function Get-PeerRevisionReport {
    foreach ($entry in $oldManifests) {
        try {
            $peer = Get-Content -LiteralPath $entry.FullName -Raw -Encoding UTF8 | ConvertFrom-Json
            if ($peer.machine -eq $machine) { continue }
            $rev = if ($peer.coreRevision) { $peer.coreRevision } else { 'unknown (older manifest)' }
            $state = if ($peer.coreRevision -eq $coreRevision) { 'same' } elseif ($peer.coreRevision) { 'different' } else { 'unknown' }
            "$($entry.Name): $state; last observed $($peer.updated); core $rev"
        } catch { "$($entry.Name): unreadable" }
    }
}
if ($Mode -eq 'Report') {
    # Everything this prints is derived from the same variables the real run uses, so it
    # cannot drift from what actually happens by describing it separately. It writes
    # nothing - tests/Wave0.Tests.ps1 asserts that by listing the whole tree before and
    # after, because a dry run that quietly touches something is worse than none at all.
    $hookLine = 'powershell -NoProfile -ExecutionPolicy Bypass -File "' + $localRunner + '"'
    function Show-Target([string]$label, [string]$path, [bool]$exists) {
        $state = if ($exists) { 'present' } else { 'MISSING - would be skipped' }
        Write-Host ("  {0,-22} {1}" -f ($label + ':'), $path)
        Write-Host ("  {0,-22} {1}" -f '', $state)
    }

    Write-Host ''
    Write-Host 'DOTORI - what Initialize would do on this machine' -ForegroundColor Cyan
    Write-Host 'Nothing below has been written. This mode only looks.'
    Write-Host ''

    Write-Host 'Identity' -ForegroundColor Cyan
    Write-Host ("  machine key            {0}" -f $machine)
    Write-Host ("  from                   {0}" -f $(if ($MachineKey) { '-MachineKey' } else { 'COMPUTERNAME' }))
    Write-Host ''

    Write-Host 'Locations' -ForegroundColor Cyan
    Show-Target 'vault' $VaultRoot (Test-Path -LiteralPath $VaultRoot)
    Write-Host ("                         {0}" -f $(if ($syncService) { "looks like $syncService - a second machine can share it" } else { 'not ' + (Get-SyncServiceExamples) + ' - nothing would reach a second machine' }))
    Show-Target 'local working area' $MirrorRoot (Test-Path -LiteralPath $MirrorRoot)
    Write-Host ("  {0,-22} {1}" -f 'git directory:', (Join-Path $MirrorRoot 'vault-ai.git'))
    Write-Host ("  {0,-22} {1}" -f 'settings backups:', $backupRoot)
    Write-Host ''

    Write-Host 'Runtimes it would publish into' -ForegroundColor Cyan
    Show-Target 'claude home' $ClaudeHome (Test-Path -LiteralPath $ClaudeHome)
    Show-Target 'claude project root' $ClaudeRoot $hasClaudeRoot
    Show-Target 'codex home' $CodexHome $hasCodex
    Show-Target 'antigravity config' $AntigravityHome (Test-Path -LiteralPath $AntigravityHome)
    Write-Host ("  {0,-22} {1}" -f 'antigravity plugin:', $antigravityPlugin)
    Write-Host ''

    Write-Host ('Primary Claude memory: ' + $memRoot + ' (' + $memSelection.Reason + ')')
    Write-Host ('Other Claude project archives: ' + $memSkipped.Count)
    Write-Host ('Codex native mirror: memory\codex-handoff\' + $machine)
    Write-Host ''

    Write-Host 'Settings files it would EDIT' -ForegroundColor Yellow
    Write-Host '  This is the part worth reading twice. A backup of each is written to'
    Write-Host ("  {0} first, and the {1} most recent are kept." -f $backupRoot, $KeepBackups)
    $settings = @((Join-Path $ClaudeHome 'settings.json'))
    if ($hasCodex) { $settings += (Join-Path $CodexHome 'hooks.json') }
    foreach ($f in $settings) {
        if ($NoHooks) { Write-Host ("  LEAVE   {0}" -f $f); continue }
        if (Test-Path -LiteralPath $f) {
            Write-Host ("  EDIT    {0}" -f $f)
        } else {
            Write-Host ("  skip    {0} (does not exist - not created)" -f $f)
        }
    }
    if ($NoHooks) { Write-Host '  NoHooks: existing settings and hooks left unchanged.' }
    else {
        Write-Host '  Added to SessionStart and Stop:'
        Write-Host ("    {0}" -f $hookLine)
    }
    Write-Host ''

    Write-Host 'Inside the vault' -ForegroundColor Cyan
    Write-Host '  agents\, skills\, memory\, sync\ are created if absent.'
    Write-Host '  Missing memory library guides are seeded; existing notes and guides are retained.'
    Write-Host ('  SharedOnly: ' + [bool]$SharedOnly)
    $localAgents = @(Get-LocalAgentImports)
    if (-not $SharedOnly) {
        foreach ($f in $localAgents) { Write-Host ('  IMPORT agent: ' + $f.FullName) }
        foreach ($folder in @(Get-LocalSkillImports)) {
            foreach ($f in Get-ChildItem -LiteralPath $folder.FullName -File -Recurse -Force) { Write-Host ('  IMPORT skill: ' + $f.FullName) }
        }
    } else { Write-Host '  No local agent or skill import; manually place reviewed assets in the vault.' }
    $candidates = @()
    if (Test-Path -LiteralPath $agents) { $candidates += @(Get-ChildItem -LiteralPath $agents -File -Filter '*.md') }
    if (-not $SharedOnly) { $candidates += $localAgents }
    if ($hasCodex) {
        foreach ($f in $candidates) {
            try { $null = Convert-ClaudeAgentToToml ([IO.File]::ReadAllText($f.FullName,[Text.Encoding]::UTF8)) $f.BaseName; Write-Host ('  Codex portable: ' + $f.Name) }
            catch { Write-Host ('  Codex blocked: ' + $f.Name + ' - ' + $_.Exception.Message) }
        }
    }
    Write-Host ('  Current core revision: ' + $coreRevision)
    Write-Host '  Peers (last observed manifests only, not live verification):'
    Get-PeerRevisionReport | ForEach-Object { Write-Host ('    ' + $_) }
    Write-Host '  Edit skill sources in the vault and SealSkill explicitly; changed local copies are held.'
    Write-Host ("  This script is installed to {0}" -f $installTarget)
    Write-Host ("  Hooks use a pinned local copy under {0}" -f $MirrorRoot)
    Write-Host '  No human vault is created. That folder is yours, and this never touches it.'
    Write-Host ''

    Write-Host 'What it does NOT do' -ForegroundColor Cyan
    Write-Host '  No network calls. Nothing is uploaded; the vault is a folder your own sync'
    Write-Host '  client happens to replicate. Report does not modify any files.'
    Write-Host '  No git remote is added unless you pass -VaultGitOrigin.'
    Write-Host ('  Native memory policy: Claude=' + $memoryPolicy.claude + ', Codex=' + $memoryPolicy.codex)
    Write-Host ('  Nothing is written outside the vault except the runtime homes above' +
        $(if ($ExtraWorkspace) { ' and the -ExtraWorkspace folders you named.' } else { '.' }))
    Write-Host ''
    Write-Host 'To undo an install, see the uninstall section in README.md.'
    Write-Host ''
    return
}

if ($PSBoundParameters.ContainsKey('MemoryProject')) { Write-Utf8 $projectState $MemoryProject }

if ($Mode -eq 'Initialize' -and -not $syncService) {
    # Only at Initialize. Repeating this every session would make it the kind of check
    # that cries wolf, and one machine with two runtimes is a setup this tool explicitly
    # supports - the README calls it the entry price. But a person installing this to
    # reach a second computer has to hear it once, at the moment it is still cheap to
    # change, not the next morning at the office.
    Write-Warning ("This vault is at $VaultRoot, and it does not look like a folder any " +
        "of these carry between machines: " + (Get-SyncServiceExamples) + ". That is a " +
        "guess and it may be wrong - yours may simply not be one this knows. But if it " +
        "is right: everything on THIS machine still works, and nothing reaches a second " +
        "computer, because there is no second copy of this folder anywhere. To change " +
        "that, run Initialize again with -VaultRoot pointing inside whichever synced " +
        "folder you actually use. Nothing is lost by moving it later.")
}

if ($Mode -eq 'Initialize') {
    Ensure-Dir $shared
    if (Test-Path -LiteralPath $manifestPath) {
        # Name the backup after the vault it is a backup of. This used to be the literal
        # string 'Vault_AI' - one person's folder name - so someone whose vault is called
        # anything else got their data copied into a stranger's directory name, and a
        # restore would have put it back under the wrong name.
        $vaultName = Split-Path $shared -Leaf
        $backup = Join-Path (Split-Path $shared -Parent) ($vaultName + '-backup-' + (Get-Date -Format 'yyyyMMdd-HHmmss'))
        Ensure-Dir $backup
        Copy-Item -LiteralPath $shared -Destination (Join-Path $backup $vaultName) -Recurse -Force
    }
    Ensure-Dir $agents; Ensure-Dir $skills; Ensure-Dir $memory
    $libraryGuides = [ordered]@{
        'README.md' = @'
# Memory library

Browse [topics](topics/README.md) to reach notes and their sources. Keep searchable
reading notes in [notes](notes/README.md) and historical material in
[archive](archive/README.md).
'@
        'topics/README.md' = @'
# Topics

- [Collaboration](collaboration.md)

Add a subject when it gives readers a distinct choice of notes. Link an existing note
from multiple topics when it answers more than one question.
'@
        'topics/collaboration.md' = @'
# Collaboration

Current decisions about working together belong in [user rules](../../../user-rules.md).
Add links here to [reading notes](../notes/README.md) that explain the evidence for
a specific rule. Each note should link back to the applicable rule heading and
to its source.
'@
        'notes/README.md' = @'
# Reading notes

Put each searchable note directly in this folder. Start it with:

```yaml
---
type: library-reading
---
```

Give the note a descriptive title. Link the relevant [user rules](../../../user-rules.md)
heading or other current guidance, and link the original evidence. Add this note to
a [topic](../topics/README.md).
'@
        'archive/README.md' = @'
# Archive

Keep historical and superseded notes here. Recall does not search this folder.
Link to a relevant archived record from a reading note when it explains a decision.
'@
    }
    $libraryRoot = Join-Path $shared 'memory\library'
    Assert-LibraryPathLocal (Join-Path $shared 'memory')
    Assert-LibraryPathLocal $libraryRoot
    foreach ($relative in $libraryGuides.Keys) {
        $guide = Join-Path $libraryRoot $relative
        Assert-LibraryPathLocal (Split-Path -Parent $guide)
        if (Test-Path -LiteralPath $guide) { continue }
        Ensure-Dir (Split-Path -Parent $guide)
        try {
            $stream = [IO.File]::Open($guide, [IO.FileMode]::CreateNew)
            try {
                $bytes = [Text.Encoding]::UTF8.GetBytes($libraryGuides[$relative] + [Environment]::NewLine)
                $stream.Write($bytes, 0, $bytes.Length)
            } finally { $stream.Dispose() }
        } catch [IO.IOException] {
            if (-not (Test-Path -LiteralPath $guide -PathType Leaf)) { throw }
        }
    }
    if ($SharedOnly) {
        Ensure-Dir $MirrorRoot
        Write-Utf8 $sharedOnlyMarker 'true'
    } else {
        if (Test-Path -LiteralPath $sharedOnlyMarker) { Remove-Item -LiteralPath $sharedOnlyMarker -Force }
        foreach ($file in @(Get-LocalAgentImports)) { Copy-Item -LiteralPath $file.FullName -Destination $agents }
        foreach ($folder in @(Get-LocalSkillImports)) { Copy-Item -LiteralPath $folder.FullName -Destination (Join-Path $skills $folder.Name) -Recurse -Force }
    }
    # Primary memory is reconciled below, with its index renamed per machine.
    # Received Claude archive in Codex is an output, not an independent source.
    # CLAUDE.md / AGENTS.md are deliberately NOT copied here: a second durable copy of the
    # operating rules would compete with the shared source (design rule "no competing copies").
    $rules = @"
# AI shared source of truth

This folder is the shared knowledge layer for Claude Code and Codex.

- Read the project's own notes under projects\ before editing something you did not write.
- Verify real files, outputs, and test evidence before declaring completion.
- Keep runtime settings, credentials, plugin caches, and session logs local to each AI.
- Shared skills live under skills\.
- Claude memory archive lives under memory\claude-handoff\.
- Claude/Codex adapters should point here; do not maintain competing copies of durable rules.
- How to work with this person lives in user-rules.md. A runtime rules source that carries
  a {{USER_RULES}} line receives its full text at every sync; a line asking a runtime to
  read it is not enough on its own. When the person corrects how you work, edit it there
  and then - not in runtime-local memory, which only the runtime that wrote it can read.
"@
    # Seed only, and deliberately generic: this is the first file a new vault contains, so
    # it must not reference folders or documents that exist only in the author's setup. It
    # used to point at "Vault_Personal guidance and project devref", neither of which a new
    # user has. Re-running Initialize must not overwrite the maintained rules.
    $rulesPath = Join-Path $shared 'shared-rules.md'
    if (-not (Test-Path -LiteralPath $rulesPath)) { Write-Utf8 $rulesPath $rules }
    else { Write-Warning "shared-rules.md already exists, left untouched." }
    # How agents should work with this particular person. Kept apart from shared-rules.md
    # for two reasons: it is about a person, so it is private in a way the operating rules
    # are not; and it is the one rules file every runtime must read at session start. Left
    # in a runtime's own memory, a correction reaches only the runtime that wrote it down -
    # switch model or account and the same correction has to be given again.
    $userRules = @"
# Working with this person

Every agent reads this at session start, whichever model or account it runs under.
Find the reasons for individual rules under [collaboration](memory/library/topics/collaboration.md).

## How to edit this file

- When the person corrects how you work, edit this file there and then. Do not defer it
  to the end of the session, and do not write it into runtime-local memory instead.
- If a line already says the same thing, change that line rather than adding another.
  Delete a rule the person has reversed.
- Domain rules belong in the human vault's guide for that domain. Only rules about working
  with this person, whatever the task, belong here.
- Write the rule, not the story. Link to a record in the human vault if the reason matters.
- Keep it short enough to read every session. When it grows long, merge before adding.

## The person

## Questions

## Reports

## Judgement

## Tools
"@
    $userRulesPath = Join-Path $shared 'user-rules.md'
    if (-not (Test-Path -LiteralPath $userRulesPath)) { Write-Utf8 $userRulesPath $userRules }
    else { Write-Warning "user-rules.md already exists, left untouched." }
    # Same self-copy guard the Sync path has had all along (see the end of this file).
    # Its absence here broke the documented install exactly: copy both files into the
    # vault, run Initialize, and source and destination are the same file - Copy-Item
    # refuses to copy an item onto itself, so the install died at its last step with
    # exit code 1. It never showed up on a machine that already had a working setup,
    # because there the running copy and the install target were different paths.
    Ensure-Dir (Split-Path $installTarget)
    if (-not [String]::Equals([IO.Path]::GetFullPath($PSCommandPath), [IO.Path]::GetFullPath($installTarget), [StringComparison]::OrdinalIgnoreCase)) {
        Copy-Item -LiteralPath $PSCommandPath -Destination $installTarget -Force
    }
}

if (-not (Test-Path -LiteralPath $shared)) { throw "Shared source not initialized: $shared" }
Ensure-Dir $agents; Ensure-Dir $skills; Ensure-Dir $memory
$old = $null
if (Test-Path -LiteralPath $manifestPath) { $old = Get-Content $manifestPath -Raw -Encoding UTF8 | ConvertFrom-Json }
$oldFiles = @{}
if ($old -and $old.files) { foreach ($x in $old.files) { $oldFiles[$x.relative] = $x } }
# handoffSeen is scoped per machine, keyed by the machine key (the same key MEMORY-<machine>.md
# uses). The manifest is shared via iCloud, so a single flat list let whichever machine
# synced first mark a handoff "seen" for both, and the recipient's "unread on this machine"
# alert never fired (2026-08-18: exactly why <user> got no alert for a handoff <machine-1> wrote).
# A legacy flat array is read as this machine's baseline so upgrading does not replay old
# handoffs as new here.
# Keyed by the resolved machine key, not USERNAME. A manifest written under the old
# USERNAME key was copied to the new name above, so its handoffSeen entry is still keyed
# by the old value; carry that across once so upgrading does not replay old handoffs.
$me = $machine
$oldHandoffSeen = @{}
# Probe for the keys rather than reading them blind. Whether an absent property returns
# $null or throws depends on how strictly the session is running, and a migration path is
# the last place to leave that to chance.
$seenObj = $null
if ($old -and $old.PSObject.Properties['handoffSeen']) { $seenObj = $old.handoffSeen }
if ($seenObj -and -not ($seenObj -is [Array]) -and $legacyKey) {
    $minePresent = [bool]$seenObj.PSObject.Properties[$me]
    $legacyProp = $seenObj.PSObject.Properties[$legacyKey]
    if (-not $minePresent -and $legacyProp) {
        $seenObj | Add-Member NoteProperty $me @($legacyProp.Value) -Force
    }
}
if ($old -and $old.handoffSeen) {
    if ($old.handoffSeen -is [Array]) {
        foreach ($h in $old.handoffSeen) { $oldHandoffSeen[$h] = $true }
    } else {
        $mineProp = $old.handoffSeen.PSObject.Properties[$me]
        $mine = if ($mineProp) { $mineProp.Value } else { $null }
        if ($mine) { foreach ($h in $mine) { $oldHandoffSeen[$h] = $true } }
    }
}
$records = @()
$agentRecords = @()
$skillRecords = @()
$conflicts = @()
# Counts actual copy events (adopted-local-change or first-seen), not the total file
# count $agentRecords/$skillRecords report every run regardless of whether anything moved.
$sourceChanges = 0
$invalidSkillFolders = @()
$blockedAgents = @(); $heldSkills = @(); $heldSkillRecords = @()

# Claude agents are stored as Markdown in Claude and converted to TOML for Codex.
# The shared Markdown copy is the canonical source; Claude itself is never modified.
$claudeAgentRoot = Join-Path $ClaudeHome 'agents'
if (-not $SharedOnly -and (Test-Path -LiteralPath $claudeAgentRoot)) {
    Get-ChildItem -LiteralPath $claudeAgentRoot -File -Filter '*.md' | ForEach-Object {
        $rel = $_.Name
        $sharedFile = Join-Path $agents $rel
        $oldRec = $oldFiles[('agents\' + $rel)]
        $sharedHash = Hash-File $sharedFile
        $sourceHash = Hash-File $_.FullName
        $oldShared = if ($oldRec) { $oldRec.shared } else { $null }
        $oldSource = if ($oldRec) { $oldRec.claude } else { $null }
        if ($sourceHash -and $oldSource -and $sourceHash -ne $oldSource -and $sharedHash -eq $oldShared) {
            Copy-Item $_.FullName $sharedFile -Force; $sharedHash = Hash-File $sharedFile; $sourceChanges++
        } elseif ($sourceHash -and $oldSource -and $sourceHash -ne $oldSource -and $sharedHash -ne $oldShared -and $sourceHash -ne $sharedHash) {
            $conflicts += ('agents\' + $rel)
        }
        if (-not (Test-Path -LiteralPath $sharedFile)) { Copy-Item $_.FullName $sharedFile -Force; $sourceChanges++ }
    }
}

# Warn once per missing workspace, not once per skill.
$extraMissing = @()

# Publish the shared agent definitions to both runtimes.
Get-ChildItem -LiteralPath $agents -File -Filter '*.md' | ForEach-Object {
    $rel = $_.Name
    $agentName = [IO.Path]::GetFileNameWithoutExtension($rel)
    $agentRel = 'agents\' + $rel
    if ($conflicts -contains $agentRel) { return }
    $claudeOut = Join-Path $claudeAgentRoot $rel
    Ensure-Dir (Split-Path $claudeOut)
    Copy-Item $_.FullName $claudeOut -Force
    $codexHash = $null
    if ($hasCodex) {
        $codexOut = Join-Path (Join-Path $CodexHome 'agents') ($agentName + '.toml')
        Ensure-Dir (Split-Path $codexOut)
        $toml = $null
        try {
            $toml = Convert-ClaudeAgentToToml ([IO.File]::ReadAllText($_.FullName, [Text.Encoding]::UTF8)) $agentName

        } catch {
            $reason = $_.Exception.Message
            $previous = $oldFiles[$agentRel]
            if ((Test-Path -LiteralPath $codexOut) -and $previous -and $previous.codex -and (Hash-File $codexOut) -eq $previous.codex) {
                $q = Join-Path (Join-Path $MirrorRoot 'blocked-agents') ($agentName + '-' + [Guid]::NewGuid().ToString('N') + '.toml')
                Ensure-Dir (Split-Path -Parent $q)
                Move-Item -LiteralPath $codexOut -Destination $q
                $reason += '; prior generated copy quarantined locally'
            } elseif (Test-Path -LiteralPath $codexOut) { $reason += '; existing unowned Codex definition left in place: review manually' }
            $blockedAgents += ($agentName + ': ' + $reason)
            Write-Warning $reason
        }
        if ($toml) { Write-Utf8 $codexOut $toml; $codexHash = Hash-File $codexOut }
    }
    $agentRecords += [pscustomobject]@{ relative=$agentRel; shared=(Hash-File $_.FullName); claude=(Hash-File $claudeOut); codex=$codexHash }
}

# Imported skills are seeded only by Initialize. Edit and seal the vault source.
$extraMissing = @()
# Validate the shared skill contract before propagating to either AI.
Get-ChildItem -LiteralPath $skills -Directory | ForEach-Object {
    $skillFile = Join-Path $_.FullName 'SKILL.md'
    if (-not (Validate-Skill $skillFile $_.Name)) { $invalidSkillFolders += $_.Name }
}

# Skill bundles are verified as a whole before any target is touched.
foreach ($folder in Get-ChildItem -LiteralPath $skills -Directory) {
    if ($invalidSkillFolders -contains $folder.Name) { continue }
    $publishedTargets = @(); $target = $null
    $snap = Join-Path $MirrorRoot ('bundle-stage-' + [Guid]::NewGuid().ToString('N'))
    try {
        $null = Assert-SkillBundle $folder.FullName
        Ensure-Dir $MirrorRoot
        Copy-Item -LiteralPath $folder.FullName -Destination $snap -Recurse -Force
        $null = Assert-SkillBundle $snap
        $targets = @((Join-Path $ClaudeHome 'skills'),(Join-Path $VaultRoot '.agents\skills'))
        if ($hasClaudeRoot) { $targets += (Join-Path $ClaudeRoot '.claude\skills') }
        if ($hasCodex) { $targets += (Join-Path $CodexHome 'skills') }
        if ($hasAntigravity) { $targets += (Join-Path $antigravityPlugin 'skills') }
        foreach ($ws in $ExtraWorkspace) { if ($ws -and (Test-Path -LiteralPath $ws)) { $targets += (Join-Path $ws '.agents\skills') } elseif ($ws) { Write-Warning ('Extra workspace not found: ' + $ws) } }
        foreach ($target in $targets) { Publish-SkillBundle $snap (Join-Path $target $folder.Name); $publishedTargets += $target }
        foreach ($tool in $otherRuntimes) {
            if (-not $tool.skills) { continue }
            try { Publish-SkillBundle $snap (Join-Path (Join-Path $tool.home $tool.skills) $folder.Name) }
            catch { $runtimeProblems += $tool.id + ': ' + $_.Exception.Message }
        }
        foreach ($f in Get-ChildItem -LiteralPath $snap -File -Recurse -Force) {
            $rel = $folder.Name + '\' + $f.FullName.Substring($snap.Length).TrimStart('\')
            $skillRecords += [pscustomobject]@{relative=$rel;shared=(Hash-File $f.FullName);claude=(Hash-File (Join-Path (Join-Path $ClaudeHome 'skills') $rel));codex=$(if ($hasCodex) {Hash-File (Join-Path (Join-Path $CodexHome 'skills') $rel)})}
        }
    } catch {
        $heldSkills += ($folder.Name + ': ' + $_.Exception.Message + ' | completed destinations: ' + ($publishedTargets -join ', ') + ' | last attempted: ' + $target)
        # retain old baseline for a held bundle
        $heldSkillRecords += @($oldFiles.Values | Where-Object { $_.relative -like ($folder.Name + '\*') })
        Write-Warning ("Held skill bundle " + $folder.Name + ': ' + $_.Exception.Message)
    } finally {
        if (Test-Path -LiteralPath $snap) { Remove-Item -LiteralPath $snap -Recurse -Force }
    }
}
# Publish Antigravity rules as a global user plugin: plugins\dotori\plugin.json plus
# rules\AGENTS.md under $AntigravityHome. Antigravity's own guide names the global config
# root and a plugin's rules\ folder as where always-on rules live; a GEMINI.md is only a
# directory rule. Written only when the content changes, previous copy backed up - the old
# block rewrote GEMINI.md every run with no backup. A USERPROFILE\GEMINI.md from an older
# version is left alone: it may be hand-written, and nothing here can tell.
$antigravityPublished = $false
$antigravitySource = Join-Path $shared 'source\antigravity-GEMINI.md'
if ($hasAntigravity -and (Test-Path -LiteralPath $antigravitySource)) {
    $agManifest = Join-Path $antigravityPlugin 'plugin.json'
    $agManifestText = "{`n  `"name`": `"dotori`"`n}`n"
    $agManifestCurrent = if (Test-Path -LiteralPath $agManifest) { [IO.File]::ReadAllText($agManifest) } else { $null }
    if ($agManifestCurrent -cne $agManifestText) { Write-Utf8 $agManifest $agManifestText; $antigravityPublished = $true }
    $agRulesOut = Join-Path $antigravityPlugin 'rules\AGENTS.md'
    $agRulesText = Expand-UserRules ([IO.File]::ReadAllText($antigravitySource, [Text.Encoding]::UTF8))
    $agRulesCurrent = if (Test-Path -LiteralPath $agRulesOut) { [IO.File]::ReadAllText($agRulesOut, [Text.Encoding]::UTF8) } else { $null }
    if ($agRulesCurrent -cne $agRulesText) {
        if ($null -ne $agRulesCurrent) {
            $agBackup = Join-Path $backupRoot (Get-Date -Format 'yyyyMMdd-HHmmss')
            Ensure-Dir $agBackup
            Backup-File $agRulesOut $agBackup
        }
        Write-Utf8 $agRulesOut $agRulesText
        $antigravityPublished = $true
    }
}

# Publish only an explicitly supplied shared rule source; never invent a personal router.
$codexRulesPublished = $false
$codexRulesSource = Join-Path $shared 'source\codex-AGENTS.md'
if ($hasCodex -and (Test-Path -LiteralPath $codexRulesSource)) {
    $codexRulesOut = Join-Path $CodexHome 'AGENTS.md'
    $rulesText = Expand-UserRules ([IO.File]::ReadAllText($codexRulesSource, [Text.Encoding]::UTF8))
    $currentRules = if (Test-Path -LiteralPath $codexRulesOut) {
        [IO.File]::ReadAllText($codexRulesOut, [Text.Encoding]::UTF8)
    } else { $null }
    if ($currentRules -cne $rulesText) {
        $rulesBackup = Join-Path $backupRoot (Get-Date -Format 'yyyyMMdd-HHmmss')
        Ensure-Dir $rulesBackup
        Backup-File $codexRulesOut $rulesBackup
        Write-Utf8 $codexRulesOut $rulesText -Bom
        $codexRulesPublished = $true
    }
}

# The other tools. One that fails is reported and never stops the rest.
$commonRulesSource = Join-Path $shared 'source\common-AGENTS.md'
if (Test-Path -LiteralPath $commonRulesSource) {
    $commonRules = Expand-UserRules ([IO.File]::ReadAllText($commonRulesSource, [Text.Encoding]::UTF8).TrimStart([char]0xFEFF))
    foreach ($tool in $otherRuntimes) {
        try {
            if ($tool.rules) { Set-RulesBlock (Join-Path $tool.home $tool.rules) $commonRules }
            if ($tool.context -eq 'cursor') { Set-CursorContext $tool.home $commonRules }
            $otherRuntimesDone += $tool.id
        } catch { $runtimeProblems += $tool.id + ': ' + $_.Exception.Message }
    }
}
$otherRuntimesDone = @($otherRuntimes | Where-Object { $_.id -in $otherRuntimesDone -or ($_.skills -and $_.id -ne 'agents') } | ForEach-Object { $_.id })
foreach ($problem in $runtimeProblems) { Write-Warning ('AI tool: ' + $problem) }

# Same rule for Claude's global router. Without it the shared source is kept in step by
# hand, and a second machine never receives a change unless someone copies it there.
# The shared file is the source; ~/.claude/CLAUDE.md is the published copy.
$claudeRulesPublished = $false
$claudeRulesSource = Join-Path $shared 'source\claude-CLAUDE.md'
if ((Test-Path -LiteralPath $ClaudeHome) -and (Test-Path -LiteralPath $claudeRulesSource)) {
    $claudeRulesOut = Join-Path $ClaudeHome 'CLAUDE.md'
    $claudeRulesText = [IO.File]::ReadAllText($claudeRulesSource, [Text.Encoding]::UTF8)
    $currentClaudeRules = if (Test-Path -LiteralPath $claudeRulesOut) {
        [IO.File]::ReadAllText($claudeRulesOut, [Text.Encoding]::UTF8)
    } else { $null }
    if ($currentClaudeRules -cne $claudeRulesText) {
        if ($null -ne $currentClaudeRules) {
            $claudeRulesBackup = Join-Path $backupRoot (Get-Date -Format 'yyyyMMdd-HHmmss')
            Ensure-Dir $claudeRulesBackup
            Backup-File $claudeRulesOut $claudeRulesBackup
        }
        Write-Utf8 $claudeRulesOut $claudeRulesText
        $claudeRulesPublished = $true
    }
}

# Memory moves in both directions. The previous one-way force-copy meant whichever
# machine synced last silently overwrote the other machine's memories, and gave a new
# machine no way to receive anything. Same three-way comparison the agents/skills use.
$memoryRecords = @()
$memPushed = 0
$memPulled = 0
$memNormalized = 0
$memConflicts = @()
$pulledForIndex = @()



if ($memRoot) {
    Ensure-Dir $memory
    $memPairs = [ordered]@{}
    Get-ChildItem -LiteralPath $memRoot -File -Filter '*.md' | ForEach-Object {
        if ($_.Name -ne $localIndexName) { $memPairs[$_.Name] = $true }
    }
    Get-ChildItem -LiteralPath $memory -File -Filter '*.md' | ForEach-Object {
        # Index files are never pulled. A bare MEMORY.md is a pre-rename leftover and
        # MEMORY-<other>.md belongs to another machine; either would clobber this index.
        if ($_.Name -eq $localIndexName) { return }
        if ($_.Name -like 'MEMORY-*.md') { return }
        if (-not $memPairs.Contains($_.Name)) { $memPairs[$_.Name] = $true }
    }

    foreach ($name in @($memPairs.Keys)) {
        $sharedFile = Join-Path $memory $name
        $localFile = Join-Path $memRoot $name
        $rel = Join-Path $memoryRel $name
        if (Test-RetiredMemory $rel) { continue }
        $oldRec = $oldFiles[$rel]
        $oldShared = if ($oldRec) { $oldRec.shared } else { $null }
        $oldLocal = if ($oldRec) { $oldRec.claude } else { $null }
        $sh = Hash-File $sharedFile
        $lh = Hash-File $localFile

        if ($sh -and $lh -and $sh -eq $lh) {
            # already in sync
        } elseif ($lh -and -not $sh) {
            Copy-Item -LiteralPath $localFile -Destination $sharedFile -Force
            $memPushed++
        } elseif ($sh -and -not $lh) {
            # Deletions are not propagated: a memory missing locally is restored from the
            # archive rather than removed from it. Retiring a memory is a deliberate act.
            Copy-Item -LiteralPath $sharedFile -Destination $localFile -Force
            $memPulled++
            $pulledForIndex += $name
        } else {
            $localChanged = ($lh -ne $oldLocal)
            $sharedChanged = ($sh -ne $oldShared)
            if ($localChanged -and -not $sharedChanged) {
                Copy-Item -LiteralPath $localFile -Destination $sharedFile -Force
                $memPushed++
            } elseif ($sharedChanged -and -not $localChanged) {
                Copy-Item -LiteralPath $sharedFile -Destination $localFile -Force
                $memPulled++
            } elseif ((Hash-Norm $localFile) -eq (Hash-Norm $sharedFile)) {
                # Both sides "changed" but the text is identical once a UTF-8 BOM and CR
                # are discounted. On 2026-08-29 eight of fifteen reported conflicts were
                # this and nothing else: a rewriter had left CRLF on two frontmatter lines
                # or added a BOM. Raw SHA256 cannot tell that from a real edit, so sync
                # froze (pushed 0 / pulled 0) and stayed frozen - a conflict keeps its old
                # baseline by design, so nothing self-heals. Converge the bytes toward the
                # local copy and keep going. Not a conflict: no human decision exists here.
                Copy-Item -LiteralPath $localFile -Destination $sharedFile -Force
                $memNormalized++
            } else {
                $memConflicts += $rel
            }
        }
    }

    # A pulled memory the local index does not list is invisible to recall.
    if ($pulledForIndex.Count -and -not (Test-RetiredMemory (Join-Path $memoryRel $sharedIndexName))) {
        $indexPath = Join-Path $memRoot $localIndexName
        $indexText = ''
        if (Test-Path -LiteralPath $indexPath) { $indexText = [IO.File]::ReadAllText($indexPath, [Text.Encoding]::UTF8) }
        $added = @()
        foreach ($name in $pulledForIndex) {
            if ($indexText.Contains('(' + $name + ')')) { continue }
            $title = Get-FrontmatterField (Join-Path $memRoot $name) 'name'
            if (-not $title) { $title = [IO.Path]::GetFileNameWithoutExtension($name) }
            $desc = Get-FrontmatterField (Join-Path $memRoot $name) 'description'
            $line = '- [' + $title + '](' + $name + ')'
            # ASCII only: PowerShell 5.1 decodes a BOM-less .ps1 as ANSI, so a literal
            # em dash here would be written into the index as mojibake.
            if ($desc) { $line = $line + ' - ' + $desc }
            $added += $line
        }
        if ($added.Count) {
            if ($indexText.Length -and -not $indexText.EndsWith("`n")) { $indexText = $indexText + "`r`n" }
            Write-Utf8 $indexPath ($indexText + ($added -join "`r`n") + "`r`n")
        }
    }

    # This machine's own index, archived under a machine-scoped name.
    $indexPath = Join-Path $memRoot $localIndexName
    $sharedIndexPath = Join-Path $memory $sharedIndexName
    $relIndex = Join-Path $memoryRel $sharedIndexName
    $oldRec = $oldFiles[$relIndex]
    $oldShared = if ($oldRec) { $oldRec.shared } else { $null }
    $oldLocal = if ($oldRec) { $oldRec.claude } else { $null }
    $sh = Hash-File $sharedIndexPath
    $lh = Hash-File $indexPath
    if (Test-RetiredMemory $relIndex) { $sh = $null; $lh = $null }
    if ($sh -and $lh -and $sh -eq $lh) {
        # already in sync
    } elseif ($lh -and -not $sh) {
        Copy-Item -LiteralPath $indexPath -Destination $sharedIndexPath -Force; $memPushed++
    } elseif ($sh -and -not $lh) {
        Copy-Item -LiteralPath $sharedIndexPath -Destination $indexPath -Force; $memPulled++
    } elseif ($sh -and $lh) {
        $localChanged = ($lh -ne $oldLocal)
        $sharedChanged = ($sh -ne $oldShared)
        if ($localChanged -and -not $sharedChanged) {
            Copy-Item -LiteralPath $indexPath -Destination $sharedIndexPath -Force; $memPushed++
        } elseif ($sharedChanged -and -not $localChanged) {
            Copy-Item -LiteralPath $sharedIndexPath -Destination $indexPath -Force; $memPulled++
        } elseif ((Hash-Norm $indexPath) -eq (Hash-Norm $sharedIndexPath)) {
            # Same encoding-only divergence the memory loop handles. The index is this
            # machine's own file, so local always wins the byte convergence.
            Copy-Item -LiteralPath $indexPath -Destination $sharedIndexPath -Force; $memNormalized++
        } else {
            $memConflicts += $relIndex
        }
    }

    # Conflicted entries keep their previous baseline so the conflict persists until
    # a human resolves it, instead of being silently adopted on the next run.
    $memPairs[$sharedIndexName] = $true
    foreach ($name in @($memPairs.Keys)) {
        $rel = Join-Path $memoryRel $name
        if ($memConflicts -contains $rel) {
            if ($oldFiles[$rel]) { $memoryRecords += $oldFiles[$rel] }
            continue
        }
        $localName = if ($name -eq $sharedIndexName) { $localIndexName } else { $name }
        $sharedFile = Join-Path $memory $name
        if (-not (Test-Path -LiteralPath $sharedFile)) { continue }
        $memoryRecords += [pscustomobject]@{
            relative = $rel
            shared = (Hash-File $sharedFile)
            claude = (Hash-File (Join-Path $memRoot $localName))
            codex = $null
        }
    }
}

# Native stores have different layouts: keep each under this resolved machine key.
$codexResult = [pscustomobject]@{Pushed=0; Pulled=0; Normalized=0; Conflicts=@(); Records=@()}
$codexMemoryRoot = Join-Path $CodexHome 'memories'
$codexMemoryRel = Join-Path 'memory\codex-handoff' $machine
if ($memoryPolicy.codex -and $hasCodex -and (Test-Path -LiteralPath $codexMemoryRoot)) {
    $codexResult = Sync-MemoryTree $codexMemoryRoot (Join-Path $shared $codexMemoryRel) $codexMemoryRel 'codex' -Recursive
    $memoryRecords += $codexResult.Records
    $memConflicts += $codexResult.Conflicts
}
$archivePushed = 0; $archivePulled = 0; $archiveNormalized = 0
foreach ($archiveRoot in $memSkipped) {
    $project = Split-Path (Split-Path $archiveRoot -Parent) -Leaf
    $archiveRel = Join-Path (Join-Path 'memory\claude-handoff-archive' $machine) $project
    $result = Sync-MemoryTree $archiveRoot (Join-Path $shared $archiveRel) $archiveRel 'claude'
    $memoryRecords += $result.Records; $memConflicts += $result.Conflicts
    $archivePushed += $result.Pushed; $archivePulled += $result.Pulled
    $archiveNormalized += $result.Normalized
}

$conflicts += $memConflicts
$memRecorded = @{}; foreach ($r in $memoryRecords) { $memRecorded[$r.relative] = $true }
foreach ($r in $oldFiles.Values) {
    if ($r.relative.Replace('\','/') -match '^memory/(claude-handoff|claude-handoff-archive|codex-handoff)/' -and -not $memRecorded.ContainsKey($r.relative)) {
        $memoryRecords += $r
    }
}
$records = @($agentRecords + $skillRecords + $heldSkillRecords + $memoryRecords)
if ($hasCodex) { Copy-ClaudeArchive $memory (Join-Path $CodexHome 'memories\claude-handoff') }

# Lifecycle drift. The status field is a convention the AIs follow, not something the
# harness enforces, so a session that rewrites a memory can silently drop it. Reporting
# the count each sync is what keeps the six states from decaying into dead metadata.
$memoryRootShared = Join-Path $shared 'memory'
$statusCounts = @{}
$missingStatus = @()
# docs/memory.md and docs/spec.md section 5 both say reaching verified requires named
# evidence, and that inference is not evidence. Nothing checked it, so a memory could claim
# verified with an empty evidence list forever - the one rule in this system that decides
# whether a status means anything, and the only one with no counter. By this project's own
# test (docs/evolution.md: a convention nobody counts is already broken) it was broken.
$unevidenced = @()
$evidencedStates = @('verified', 'durable')
# Promotion is a different axis from the lifecycle. A memory moves capture -> ... -> durable
# on its own merits; crossing into the human vault is a separate event a person approves,
# and it does not replace where the memory sits in its own lifecycle. So promotion is the
# presence of a destination path, not a status value, and "durable and promoted" is now
# something the schema can express.
$promoted = @()
# 'promoted' used to be a status. It is still evidence-checked below, because dropping it
# from the check the moment it left the enum would silently exempt every memory already
# carrying it - the same as deleting the rule for exactly the files it was written for.
# Listed separately so the migration is visible rather than assumed.
$legacyPromoted = @()
if (Test-Path -LiteralPath $memoryRootShared) {
    Get-ChildItem -LiteralPath $memoryRootShared -File -Filter '*.md' -Recurse | ForEach-Object {
        if ($_.Name -like 'MEMORY-*.md' -or $_.Name -eq 'MEMORY.md' -or $_.Name -eq 'README.md') { return }
        $rel = $_.FullName.Substring($memoryRootShared.Length).TrimStart('\')
        # Native Codex exports and project archives retain their runtime schemas.
        if ($rel -like 'codex-handoff\*' -or $rel -like 'claude-handoff-archive\*') { return }
        $st = Get-FrontmatterField $_.FullName 'status'
        $verification = Get-FrontmatterField $_.FullName 'verification'
        $to = Get-FrontmatterField $_.FullName 'promotedTo'
        $isLegacy = ($st -and $st.ToLower() -eq 'promoted')
        if ($to) { $promoted += ($rel + ' -> ' + $to) }
        if ($isLegacy) { $legacyPromoted += $rel }
        # Evidence is required by the status a memory claims, and independently by a claim
        # of promotion: docs/candidates.md requires "Verified" before anything is promoted.
        if (($st -and $evidencedStates -contains $st.ToLower()) -or $verification -eq 'verified' -or $to -or $isLegacy) {
            # An empty YAML list is "evidence: []" - present as a field, empty as a claim.
            $why = $(if ($st) { $st } else { 'promotedTo' })
            if (-not (Test-MemoryEvidence $_.FullName)) { $unevidenced += ($rel + ' (' + $why + ')') }
        }
        if (-not $st) { $missingStatus += $rel }
        else {
            if (-not $statusCounts.ContainsKey($st)) { $statusCounts[$st] = 0 }
            $statusCounts[$st] = $statusCounts[$st] + 1
        }
    }
}

# schema 2 adds memory\claude-handoff\* records. A schema 1 manifest still loads: files
# with no record fall back to "copy if one side is missing, conflict if both differ".
# Built separately: inlining this in the log array lets -join bind across the + operators
# and split one line into three.
$statusParts = @($statusCounts.Keys | Sort-Object | ForEach-Object { $_ + '=' + $statusCounts[$_] })
$lifecycleSummary = ($statusParts -join ' ') + ' / no-status=' + $missingStatus.Count +
    ' / unevidenced=' + $unevidenced.Count
# Whatever sync client is underneath, ask the folder what it did. Nobody here can test
# against every service, but a count in the log means an untested one still reports itself.
# @(...) at the call site: PowerShell unrolls an empty array returned from a function into
# $null, and $null.Count then errors in a strictly-running session. Wrapping at the call
# site is the fix that does not depend on how the caller is configured.
$cloudConflictCopies = @(Find-ConflictCopies $shared)

# candidates\ holds things an agent thinks are worth promoting into human knowledge.
# docs/candidates.md gives it four criteria and a human approval gate, and nothing read the
# folder at all - so a queue whose entire purpose is to be reviewed had no way of saying it
# was not being. Same shape as the handoff pile, same remedy: count, and name the old ones.
$candidatesDir = Join-Path $shared 'candidates'
$candidatesWaiting = @()
if (Test-Path -LiteralPath $candidatesDir) {
    Get-ChildItem -LiteralPath $candidatesDir -File -Filter '*.md' | ForEach-Object {
        if ($_.Name -eq 'README.md') { return }
        $days = [int]((Get-Date) - $_.LastWriteTime).TotalDays
        if ($days -ge $StaleHandoffDays) { $candidatesWaiting += ($_.Name + ' (' + $days + ' days)') }
    }
}

# Rules files grow, and every task pays to read them. docs/routing.md sets a budget of
# roughly 30 lines and explains why the limit is the point - then nothing measured it.
# Reported, never failed: "roughly" is the document's word, so the number is for a person
# to judge. A build that fails on line 31 of a soft budget is a check nobody keeps.
$rulesSizes = @()
$sourceDir = Join-Path $shared 'source'
if (Test-Path -LiteralPath $sourceDir) {
    Get-ChildItem -LiteralPath $sourceDir -File -Filter '*.md' | Sort-Object Name | ForEach-Object {
        $n = @([IO.File]::ReadAllLines($_.FullName)).Count
        $rulesSizes += ($_.Name + '=' + $n)
    }
}

# handoff\ is a deliberate cross-machine inbox, not a memory file - it is never synced,
# indexed, or recalled automatically (2026-08-18: confirmed no other code path reads it).
# Without this, a handoff meant to alert the other machine sits there until someone
# happens to think to open the folder. Report anything this manifest hasn't seen before.
$handoffDir = Join-Path $shared 'handoff'
$newHandoff = @()
$allHandoff = @()
$staleHandoff = @()
if (Test-Path -LiteralPath $handoffDir) {
    # Age matters as much as novelty. docs/handoff.md: deleting a handoff is the completion
    # signal, and "if several are sitting there completed, nobody trusts the list, and the
    # next real one gets ignored". Only new ones were reported, so a pile could build up
    # unseen - the exact failure the document warns about, with nothing watching for it.
    Get-ChildItem -LiteralPath $handoffDir -File -Filter '*.md' | ForEach-Object {
        $allHandoff += $_.Name
        if (-not $oldHandoffSeen.ContainsKey($_.Name)) { $newHandoff += $_.Name }
        $days = [int]((Get-Date) - $_.LastWriteTime).TotalDays
        if ($days -ge $StaleHandoffDays) { $staleHandoff += ($_.Name + ' (' + $days + ' days)') }
    }
}

# Rewrite only this machine's seen-list; every other machine's key is carried over intact.
# Migrating away from a legacy flat array drops the shared list, so the other machine gets
# a one-time re-scan of current handoffs on its next run under the new scheme, then owns
# its own key from then on.
$handoffSeenOut = [ordered]@{}
if ($old -and $old.handoffSeen -and -not ($old.handoffSeen -is [Array])) {
    foreach ($p in $old.handoffSeen.PSObject.Properties) { $handoffSeenOut[$p.Name] = @($p.Value) }
}
$handoffSeenOut[$me] = @($allHandoff)

# Distinct skill folders, as opposed to the file count reported alongside it.
$skillFolderCount = @($skillRecords | ForEach-Object { ($_.relative -split '\\')[0] } | Sort-Object -Unique).Count

# What each runtime actually received this run. The point of this vault is that every
# machine and every agent ends up with the same working environment, so the log has to
# show per-runtime coverage - a single aggregate number hides a runtime that silently
# got nothing. Antigravity deliberately shows no agent count: its rules file documents
# .agents\skills only, and no agent-definition convention for it has been verified, so
# nothing is published there rather than inventing a path that may never be read.
$runtimeLines = @()
$runtimeLines += ('claude agents=' + $agentRecords.Count + ' skills=' + $skillFolderCount)
$runtimeLines += ('codex ' + $(if ($hasCodex) { 'agents=' + @($agentRecords | Where-Object codex).Count + ' skills=' + $skillFolderCount } else { 'absent' }))
$runtimeLines += ('antigravity agents=n/a skills=' + $skillFolderCount)
$runtimeSummary = $runtimeLines -join ' | '

$manifest = [ordered]@{
    schema = 3
    coreRevision = $coreRevision
    updated = (Get-Date).ToString('o')
    source = $shared
    # Identifies the installation that wrote this manifest. Read back on the next run: a
    # different value under the same machine key means two machines share the key and are
    # overwriting each other's baseline. Without this the collision is silent.
    machine = $machine
    machineFingerprint = $machineFingerprint
    files = @($records)
    conflicts = @($conflicts)
    handoffSeen = $handoffSeenOut
}
Write-Utf8 $manifestPath ($manifest | ConvertTo-Json -Depth 8)
$gitStatus = Invoke-MirrorCommit ("sync: {0} agents={1} skills={2} mem=+{3}/-{4}" -f (Get-Date -Format 'yyyy-MM-dd HH:mm:ss'), $agentRecords.Count, $skillRecords.Count, $memPushed, $memPulled)
$log = @("# AI shared sync log", "", (Get-Date -Format 'yyyy-MM-dd HH:mm:ss'), "Mode: $Mode",
    "Agents synced: $($agentRecords.Count)",
    "Runtimes: $runtimeSummary",
    # Count skills AND files. "Skills synced: 16" is a file count, but it reads as a skill
    # count, and there are 14 skills - two of them ship a second file. An earlier version
    # of this label summed agents and skills into one number and a spec was written against
    # the misreading (v1.1 section 0.2). Say which unit is which.
    "Skills synced: $skillFolderCount skill(s) / $($skillRecords.Count) file(s)",
    "Memory source: $memRoot ($($memSelection.Reason))",
    "Claude memory archives: $($memSkipped.Count) project(s), pushed $archivePushed / pulled $archivePulled / normalized $archiveNormalized",
    "Codex memory: pushed $($codexResult.Pushed) / pulled $($codexResult.Pulled) / normalized $($codexResult.Normalized) / conflicts $($codexResult.Conflicts.Count)",
    "Codex AGENTS.md: $(if ($codexRulesPublished) { 'republished' } else { 'unchanged or no shared source' })",
    "Claude CLAUDE.md: $(if ($claudeRulesPublished) { 'republished' } else { 'unchanged or no shared source' })",
    "Antigravity plugin: $(if (-not $hasAntigravity) { 'not installed' } elseif ($antigravityPublished) { 'published' } else { 'unchanged or no shared source' })",
    "Memory: pushed $memPushed / pulled $memPulled / normalized $memNormalized / conflicts $($memConflicts.Count)",
    "Other AI tools: $($otherRuntimesDone -join ', ')",
    "Machine: $machine",
    "Conflicts: $($conflicts.Count)",
    "Invalid skill folders: $($invalidSkillFolders.Count)",
    "Held skill bundles: $($heldSkills.Count)",
    "Blocked Codex agents: $($blockedAgents.Count)",
    "Native memory policy: claude=$($memoryPolicy.claude), codex=$($memoryPolicy.codex), retired=$(@($memoryPolicy.retired).Count)",
    "Mirror: $gitStatus",
    "Core revision: $coreRevision",
    "SharedOnly: $([bool]$SharedOnly)",
    ("Vault location: $VaultRoot (" + $(if ($syncService) { $syncService } else { 'no sync service recognised' }) + ")"),
    "Lifecycle: $lifecycleSummary",
    "Promoted: $($promoted.Count) memory(ies) with a human-vault destination",
    "Legacy promoted status: $($legacyPromoted.Count) memory(ies) to migrate",
    "Cloud conflict copies: $($cloudConflictCopies.Count)",
    "New handoff files: $($newHandoff.Count)",
    "Handoffs older than $StaleHandoffDays days: $($staleHandoff.Count)",
    "Candidates waiting over $StaleHandoffDays days: $($candidatesWaiting.Count)",
    "Rules files (lines, budget ~30): $($rulesSizes -join ' | ')")
foreach ($id in $unlistedRuntimes) { $log += '[CHECK] ' + $id + ' looks like an AI tool and was connected by guess; confirm it in config\runtimes.json' }
foreach ($p in $runtimeProblems) { $log += '[CHECK] AI tool not connected - ' + $p }
if ($legacyLeftovers.Count) {
    $log += ''; $log += '## Superseded per-machine files'
    $log += 'These are named from the old USERNAME-based machine key. Their contents were'
    $log += 'copied to the new machine-keyed names; nothing was deleted. Remove them by hand'
    $log += 'once every machine sharing this vault has run this version at least once.'
    $log += ($legacyLeftovers | ForEach-Object { '- ' + $_ })
}
if ($newHandoff.Count) { $log += ''; $log += '## New handoff files'; $log += ($newHandoff | ForEach-Object { '- ' + $_ }) }
if ($missingStatus.Count) { $log += ''; $log += '## Memory without lifecycle status'; $log += ($missingStatus | ForEach-Object { '- ' + $_ }) }
if ($unevidenced.Count) {
    $log += ''; $log += '## Claimed verified without evidence'
    $log += 'These declare a status that requires named evidence - a path, a commit, test'
    $log += 'output, an incident - and record none. Add what you checked, or move them back'
    $log += 'to active. Inference is not evidence.'
    $log += ($unevidenced | ForEach-Object { '- ' + $_ })
}
if ($promoted.Count) {
    $log += ''; $log += '## Promoted into the human vault'
    $log += 'These carry a destination path a person recorded. Promotion is a separate axis'
    $log += 'from the lifecycle status, so each of these still has one - see docs/memory.md.'
    $log += ($promoted | ForEach-Object { '- ' + $_ })
}
if ($legacyPromoted.Count) {
    $log += ''; $log += '## Legacy promoted status'
    $log += 'These use status: promoted, which is no longer one of the lifecycle states.'
    $log += 'Set the status the memory actually holds - usually durable - and record where'
    $log += 'it went in promotedTo. Nothing here rewrites them for you: promotedTo names a'
    $log += 'destination only a person knows. See docs/upgrading.md.'
    $log += ($legacyPromoted | ForEach-Object { '- ' + $_ })
}
if ($candidatesWaiting.Count) {
    $log += ''; $log += '## Candidates waiting for a decision'
    $log += 'Promotion into human knowledge is approved by a person and never automatic.'
    $log += 'A queue nobody empties stops being a queue - decide these, or move them back.'
    $log += ($candidatesWaiting | ForEach-Object { '- ' + $_ })
}
if ($staleHandoff.Count) {
    $log += ''; $log += '## Handoffs left in place'
    $log += 'Deleting a handoff is the completion signal. One left sitting is either'
    $log += 'forgotten or finished and not removed; either way the next real one gets'
    $log += 'trusted a little less.'
    $log += ($staleHandoff | ForEach-Object { '- ' + $_ })
}
if ($conflicts.Count) { $log += ''; $log += '## Conflicts'; $log += ($conflicts | ForEach-Object { '- ' + $_ }) }
if ($cloudConflictCopies.Count) {
    $log += ''; $log += '## Cloud conflict copies'
    $log += 'Your sync client renamed a losing write instead of merging it. One of each'
    $log += 'pair holds work that never made it across. Compare them and delete by hand.'
    $log += ($cloudConflictCopies | ForEach-Object { '- ' + $_ })
}
if ($invalidSkillFolders.Count) { $log += ''; $log += '## Invalid skill folders'; $log += ($invalidSkillFolders | ForEach-Object { '- ' + $_ }) }
$peerRevisions = @(Get-PeerRevisionReport)
if ($peerRevisions.Count) { $log += ''; $log += '## Peer revisions (last observed; not live)'; $log += $peerRevisions }
if ($heldSkills.Count) { $log += ''; $log += '## Held skill bundles'; $log += $heldSkills }
if ($blockedAgents.Count) { $log += ''; $log += '## Blocked Codex agents'; $log += $blockedAgents }
Write-Utf8 $logPath ($log -join "`r`n")

# Install the same sync command on both SessionStart (pull latest at start) and Stop
# (push this session's changes back out) so the gap between a local edit and the vault
# seeing it is one turn, not "until the next session happens to start".
# Installing hooks is an Initialize job, not something every Sync redoes. These calls sat
# outside the mode check, so the Stop hook - which fires after every turn, not once per
# session - re-entered the installer and rewrote the runtime's settings file continuously.
# The hook, once written, persists; if it is ever removed, run -Mode Initialize again.
$hookCommand = 'powershell -NoProfile -ExecutionPolicy Bypass -File "' + $localRunner + '"'
if ($Mode -eq 'Initialize') {
    Install-LocalRunner
    if (-not $NoHooks) {
    Add-HookCommand (Join-Path $ClaudeHome 'settings.json') $hookCommand 'SessionStart'
    Add-HookCommand (Join-Path $ClaudeHome 'settings.json') $hookCommand 'Stop'
    if ($hasCodex) {
        Add-HookCommand (Join-Path $CodexHome 'hooks.json') $hookCommand 'SessionStart'
        Add-HookCommand (Join-Path $CodexHome 'hooks.json') $hookCommand 'Stop'
    }
    # The install check is an Initialize job, like the hooks: Sync runs after every turn
    # and asking Codex for its hook list takes seconds. It goes into the log as well, so
    # the last word of an install is on disk and not only in a closed console window.
    $installCheck = @(Get-InstallCheck $hookCommand)
    } else { $installCheck = @('Hooks left unchanged','NoHooks requested; existing hooks, if any, remain active.') }
    $log += ''
    $log += ('## ' + $installCheck[0])
    $log += @($installCheck | Select-Object -Skip 1)
    Write-Utf8 $logPath ($log -join "`r`n")
}
if ($hooksSkipped.Count) {
    foreach ($p in ($hooksSkipped | Sort-Object -Unique)) {
        Write-Warning ("No settings file at $p - no hook installed there. Install the " +
            "runtime first, then run this again, or the sync will only run when you " +
            "start it by hand.")
    }
}
Prune-Backups
# A Stop hook fires after every turn, not just once per session. Printing the full
# report every time would flood the transcript with a no-op block on turns that touched
# no shared asset. Full detail still lands in sync-log.md regardless - this only trims
# what gets echoed back into the conversation.
$hasNews = ($conflicts.Count -gt 0) -or ($invalidSkillFolders.Count -gt 0) -or ($heldSkills.Count -gt 0) -or ($blockedAgents.Count -gt 0) -or
    ($missingStatus.Count -gt 0) -or ($unevidenced.Count -gt 0) -or
    ($legacyPromoted.Count -gt 0) -or
    ($staleHandoff.Count -gt 0) -or ($candidatesWaiting.Count -gt 0) -or
    ($memPushed -gt 0) -or ($memPulled -gt 0) -or
    ($codexResult.Pushed -gt 0) -or ($codexResult.Pulled -gt 0) -or ($codexResult.Normalized -gt 0) -or
    ($archivePushed -gt 0) -or ($archivePulled -gt 0) -or ($archiveNormalized -gt 0) -or $codexRulesPublished -or
    ($sourceChanges -gt 0) -or ($gitStatus -ne 'no changes') -or ($newHandoff.Count -gt 0)

if ($hasNews) {
    Write-Host ('Shared source: ' + $shared) -ForegroundColor Green
    Write-Host ('Skills synchronized: ' + $skillRecords.Count)
    Write-Host ('Agents synchronized: ' + $agentRecords.Count)
    Write-Host ('Memory source: ' + $memRoot)
    Write-Host ('Memory pushed/pulled: ' + $memPushed + '/' + $memPulled)
    Write-Host ('Mirror: ' + $gitStatus)
    Write-Host ('Memory without lifecycle status: ' + $missingStatus.Count)
    Write-Host ('Claimed verified without evidence: ' + $unevidenced.Count)
    Write-Host ('Promoted into the human vault: ' + $promoted.Count)
    Write-Host ('Legacy promoted status to migrate: ' + $legacyPromoted.Count)
    Write-Host ('Conflicts: ' + $conflicts.Count)
    Write-Host ('Invalid skill folders: ' + $invalidSkillFolders.Count)
    Write-Host ('Backups retained: ' + $KeepBackups)
    if ($newHandoff.Count) {
        Write-Host ('New handoff (unread on this machine): ' + ($newHandoff -join ', ')) -ForegroundColor Yellow
    }
} else {
    Write-Host 'Vault sync: no changes'
}

if ($Mode -eq 'Initialize') {
    # The counters above say what moved. They do not say what you now have, and a person
    # who has just installed this has no way to read one off the other. This block is the
    # answer to "so what did that do", printed at the only moment it is being asked.
    # Not in Sync: the Stop hook fires after every turn, and this would become wallpaper.
    $runtimeNames = @()
    if (Test-Path -LiteralPath $ClaudeHome) { $runtimeNames += 'Claude' }
    if ($hasCodex) { $runtimeNames += 'Codex' }
    if (Test-Path -LiteralPath $AntigravityHome) { $runtimeNames += 'Antigravity' }

    Write-Host ''
    Write-Host 'Installed. What you have now' -ForegroundColor Cyan
    if ($runtimeNames.Count -gt 1) {
        Write-Host ("  On this machine   {0} receive eligible assets from the vault." -f ($runtimeNames -join ', '))
        Write-Host '                    Check held bundles and blocked agents in the log.'
    } else {
        Write-Host ("  On this machine   Only {0} was found, so there is nothing to share with" -f ($runtimeNames -join ', '))
        Write-Host '                    yet. Install another runtime and run Initialize again.'
    }
    if ($syncService) {
        Write-Host ("  Between machines  Your vault is in {0}. A second computer pointed at" -f $syncService)
        Write-Host '                    the same folder can receive eligible assets once replication settles.'
    } else {
        # Say it again here rather than pointing upward. Initialize prints about forty
        # lines and a default console window holds thirty, so "see the warning above"
        # can refer to something no longer on screen - which is the one message in this
        # whole run that a person most needs to read.
        Write-Host ("  Between machines  Nothing yet. {0}" -f $VaultRoot)
        Write-Host ("                    does not look like a folder any of these carry between")
        Write-Host ("                    machines: {0}." -f (Get-SyncServiceExamples))
        Write-Host '                    So there is no second copy of it anywhere.'
        Write-Host '                    When you want one, run Initialize again with the vault'
        Write-Host '                    inside your own synced folder, for example:'
        Write-Host '                      -VaultRoot "$env:USERPROFILE\Google Drive\dotori-vault"'
        Write-Host '                    Nothing is lost by moving it later.'
    }
    Write-Host ''
    Write-Host 'What it does not do' -ForegroundColor Cyan
    Write-Host '  The session itself does not travel. Your conversation and whatever you were'
    Write-Host '  part-way through stay on the machine where they happened. To carry work over,'
    Write-Host '  write it down before you stop - handoff\ for an instruction to the other'
    Write-Host '  machine, projects\ for state that spans sessions. Nothing writes those for'
    Write-Host '  you; see docs/handoff.md.'
    Write-Host '  No human vault is created. That folder is yours, and this never touches it.'
    Write-Host ''
    # Last on screen, because it is the part that may need a person. Repeated here in full
    # rather than pointed at: Initialize prints more than a default console holds.
    Write-Host $installCheck[0] -ForegroundColor Cyan
    foreach ($line in @($installCheck | Select-Object -Skip 1)) {
        if ($line -match '^\[(OK|--)\]') { Write-Host ('  ' + $line) }
        elseif ($line -match '^\[') { Write-Host ('  ' + $line) -ForegroundColor Yellow }
        else { Write-Host ('  ' + $line) -ForegroundColor Green }
    }
    Write-Host ''
    Write-Host 'Next: do any [TODO] above, then just start a session. It runs itself from here on.'
    Write-Host ''
}
