<#
=============================================================================
 GigaHack MV/MZ - installer (Windows)
-----------------------------------------------------------------------------
 Usage:
   .\gigahack-install.ps1 [-Path <game folder>] [-Uninstall] [-Verify] [-DryRun]
                          [-All] [-Pick]

 With no -Path it asks where the games are - type a path, or drag the folder
 into the window; Enter on its own uses the games found next to the installer.
 It then lists each game with what is installed in it, and asks which ones to
 install into:

   2  1 3  2-4   switch those games on or off
   +2  -2        turn game 2 on / off
   +  -          turn every game on / off
   Enter         go ahead with the ticked games      q   quit, change nothing

 -All uses every game found without asking; -Pick asks even when -Path is
 given. With no console to ask in, every game found is used, as -All does.

 Discovery, not a hardcoded list: a hardcoded list is wrong the moment a copy
 of the game exists that is not on it, and that failure has no symptom - the
 installer reports success for the folders it knows about while the copy
 actually being played keeps whatever it had.

 WHAT THIS TOUCHES
   <root>\js\plugins\GigaHack_*.js         copied in (new files, ours)
   <root>\js\plugins.js                    one entry per module, between markers
   <root>\js\plugins.js.gigahack-backup    the original, kept forever

 Nothing else is written, ever. -Uninstall restores the file byte for byte.

 WHY IT APPENDS RATHER THAN PREPENDS
   Every GigaHack alias must be outermost, or a plugin loading later wraps
   ours and can intercept or undo what we do. Being last in plugins.js is what
   guarantees that. The mod re-checks at runtime and says so when a game
   update has changed it.
=============================================================================
#>
[CmdletBinding()]
param(
    [string[]] $Path,
    [switch] $Uninstall,
    [switch] $Verify,
    [switch] $DryRun,
    [switch] $All,
    [switch] $Pick
)

$ErrorActionPreference = 'Stop'
$Version      = '2.3.0'
$BeginMark    = "// >>> GigaHack $Version BEGIN - installed automatically; edit at your own risk"
$AnyBegin     = '// >>> GigaHack'
$EndMark      = '// <<< GigaHack END'
$BackupSuffix = '.gigahack-backup'

$Here = Split-Path -Parent $MyInvocation.MyCommand.Path

# Find the payload by MANIFEST, never by the presence of js\plugins.
#
# Every RPG Maker game has a js\plugins folder, so testing for one cannot tell
# "the GigaHack release folder" from "the game the user dropped this script
# into". It used to, and the consequence was worse than a wrong guess: on a
# flat-layout game the installer adopted the GAME's own plugins folder as its
# payload, backed up plugins.js - actually modifying the game - and only then
# failed on the missing manifest, leaving a stray backup behind.
#
# manifest.json sitting next to js\plugins\GigaHack_Core.js is unambiguous.
# Both are required, so a half-copied folder is caught here rather than
# halfway through an install.
#
# Every path below goes through -LiteralPath. Plain -Path treats [ and ] as a
# wildcard, so a game in "[RJ01234567] Title" - the normal name for a DLsite
# release - tested as absent and was reported as not a game folder.
function Test-Payload ($dir) {
    if (-not $dir) { return $false }
    return (Test-Path -LiteralPath (Join-Path $dir 'manifest.json')) -and
           (Test-Path -LiteralPath (Join-Path $dir 'js\plugins\GigaHack_Core.js'))
}

$Payload = $null; $Manifest = $null
foreach ($cand in @(
    $Here,                                  # the release folder, script beside the payload
    (Join-Path $Here '..'),                 # one level up
    (Join-Path $Here 'gigahack'),           # a source checkout, run from the repo root
    (Join-Path $Here '..\gigahack')         # a source checkout, run from install\
)) {
    if (Test-Payload $cand) {
        $root     = (Resolve-Path -LiteralPath $cand).Path
        $Payload  = Join-Path $root 'js\plugins'
        $Manifest = Join-Path $root 'manifest.json'
        break
    }
}

if (-not $Payload) {
    Write-Host ''
    Write-Host 'The GigaHack files are not next to this installer.'
    Write-Host ''
    Write-Host "  This script is in:  $Here"
    Write-Host '  It needs manifest.json and js\plugins\GigaHack_Core.js beside it.'
    Write-Host ''

    # The specific mistake, named. Anyone who lands here has almost certainly
    # copied the installer INTO their game, which is the one place it must not
    # be - the installer has to keep its own files to copy FROM.
    $looksLikeGame = (Test-Path -LiteralPath (Join-Path $Here 'index.html')) -or
                     (Test-Path -LiteralPath (Join-Path $Here 'js\plugins.js')) -or
                     (Test-Path -LiteralPath (Join-Path $Here 'www\index.html'))
    if ($looksLikeGame) {
        Write-Host '  This folder looks like the GAME, not the GigaHack folder.'
        Write-Host '  The installer does not go inside the game. Leave it in the folder'
        Write-Host '  you unzipped, and run it from there - it will find this game on its'
        Write-Host '  own, or you can point it straight at one:'
        Write-Host ''
        Write-Host "      .\gigahack-install.ps1 -Path `"$Here`""
        Write-Host ''
    }

    Write-Host '  The unzipped folder should contain:'
    Write-Host ''
    Write-Host "      GigaHack-$Version\"
    Write-Host '        manifest.json'
    Write-Host '        js\plugins\GigaHack_Core.js   (and the rest)'
    Write-Host '        profiles\'
    Write-Host '        gigahack-install.bat'
    Write-Host '        gigahack-install.ps1'
    Write-Host ''
    Write-Host '  If those are missing, the zip did not unpack fully - some tools extract'
    Write-Host '  only the top-level files. Unzip it again with Windows Explorer or 7-Zip.'
    Write-Host ''
    exit 1
}

$script:Ok = 0; $script:Failed = 0; $script:Skipped = 0
function Say  ($m) { Write-Host $m }
function Step ($m) { Write-Host "  $m" }
function Bad  ($m) { Write-Host "  ! $m" -ForegroundColor Yellow }

#-----------------------------------------------------------------------------
# Module list - read from the manifest so the installer and the mod can never
# disagree about what a complete install is. Load order is significant, so a
# missing manifest is a refusal, not a guess: alphabetical order would load
# Boot before Core and nothing would work.
#-----------------------------------------------------------------------------
function Get-Modules {
    if (-not (Test-Path -LiteralPath $Manifest)) {
        Write-Error "$Manifest is missing and load order cannot be guessed."
        exit 1
    }
    $json = Get-Content -LiteralPath $Manifest -Raw -Encoding UTF8 | ConvertFrom-Json
    return @($json.modules | ForEach-Object { $_.name })
}

#-----------------------------------------------------------------------------
# Discovery
#-----------------------------------------------------------------------------
function Test-GameRoot ($dir) {
    return (Test-Path -LiteralPath (Join-Path $dir 'index.html')) -and
           (Test-Path -LiteralPath (Join-Path $dir 'js\plugins.js')) -and
           (Test-Path -LiteralPath (Join-Path $dir 'js\plugins') -PathType Container)
}

function Get-Engine ($dir) {
    if (Test-Path -LiteralPath (Join-Path $dir 'js\rmmz_core.js')) { return 'MZ' }
    if (Test-Path -LiteralPath (Join-Path $dir 'js\rpg_core.js'))  { return 'MV' }
    return 'unknown'
}

function Find-Games ($base) {
    # The folder itself, the folders in it and the folders in those - "Games\
    # Title\Title v1.2\" is how a game unpacked into a folder of its own
    # usually looks - each also with a www\ deploy inside.
    $out = New-Object System.Collections.Generic.List[string]
    $candidates = @($base, (Join-Path $base 'www'))
    Get-ChildItem -LiteralPath $base -Directory -ErrorAction SilentlyContinue | ForEach-Object {
        $candidates += $_.FullName
        $candidates += (Join-Path $_.FullName 'www')
        Get-ChildItem -LiteralPath $_.FullName -Directory -ErrorAction SilentlyContinue | ForEach-Object {
            $candidates += $_.FullName
            $candidates += (Join-Path $_.FullName 'www')
        }
    }
    foreach ($c in $candidates) {
        if ((Test-Path -LiteralPath $c -PathType Container) -and (Test-GameRoot $c)) {
            $full = (Resolve-Path -LiteralPath $c).Path
            if (-not $out.Contains($full)) { $out.Add($full) }
        }
    }
    # Sorted by path, ordinal: the same folders get the same numbers in the
    # list on every machine, and in the shell installer, which sorts the same.
    $out.Sort([System.StringComparer]::Ordinal)
    return ,$out
}

#-----------------------------------------------------------------------------
# Choosing the games
#
# Discovery finds every game under two folders, and that is rarely the same
# thing as every game somebody wants a mod menu in. So the list is shown with
# what each one is and what is in it, and the player ticks the ones they mean.
# Same answers as the macOS/Linux installer. ASCII only in this file's strings:
# Windows PowerShell 5.1 reads a BOM-less script as the ANSI code page.
#-----------------------------------------------------------------------------
function Get-Title ($dir) {
    # The name a player knows the game by: gameTitle from data\System.json,
    # else the folder - for a www\ deploy, the folder that holds www.
    $sys = Join-Path $dir 'data\System.json'
    try {
        if (Test-Path -LiteralPath $sys) {
            $t = (Get-Content -LiteralPath $sys -Raw -Encoding UTF8 | ConvertFrom-Json).gameTitle
            if ($t) { return [string]$t }
        }
    } catch { }
    $leaf = Split-Path -Leaf $dir
    if ($leaf -eq 'www') { $leaf = Split-Path -Leaf (Split-Path -Parent $dir) }
    return $leaf
}

function Get-InstalledVersion ($dir) {
    # '' when GigaHack is not listed, '?' for a block with no version on it.
    try {
        $text = [string](Get-Content -LiteralPath (Join-Path $dir 'js\plugins.js') -Raw -Encoding UTF8)
    } catch { return '' }
    if (-not $text.Contains($AnyBegin)) { return '' }
    $m = [regex]::Match($text, '// >>> GigaHack ([0-9][0-9A-Za-z.\-]*) BEGIN')
    if ($m.Success) { return $m.Groups[1].Value }
    return '?'
}

# One line of an answer: Read-Host when a person is at the console; the raw
# stream when input is redirected, where ReadLine answers $null at the end
# instead of waiting for a key that will never come.
function Read-Answer {
    Write-Host -NoNewline '> '
    if ([Console]::IsInputRedirected) { return [Console]::In.ReadLine() }
    return (Read-Host)
}

# A path as typed - or as the console pastes a folder dragged into it, which
# wraps a path with spaces in double quotes. Quotes are undone, and a leading
# ~ is the user's home folder.
function Get-CleanPath ($raw) {
    $p = ([string]$raw).Trim()
    if ($p.Length -ge 2 -and (($p.StartsWith('"') -and $p.EndsWith('"')) -or ($p.StartsWith("'") -and $p.EndsWith("'")))) {
        $p = $p.Substring(1, $p.Length - 2)
    }
    if ($p -eq '~') { $p = $HOME }
    elseif ($p.StartsWith('~\') -or $p.StartsWith('~/')) { $p = Join-Path $HOME $p.Substring(2) }
    return $p
}

# Where the games are. Asked before which of them, so the installer can be
# started from anywhere - a double-click in Downloads - and pointed at the game
# instead of having to be unzipped next to it.
function Read-GameFolder {
    $near = New-Object System.Collections.Generic.List[string]
    foreach ($b in @((Get-Location).Path, (Split-Path -Parent (Get-Location).Path))) {
        if (-not $b) { continue }
        foreach ($g in (Find-Games $b)) { if (-not $near.Contains($g)) { $near.Add($g) } }
    }
    while ($true) {
        Say 'Where is the game? Type the path of its folder - or of a folder holding'
        Say 'several games - or drag the folder into this window, then press Enter.'
        if ($near.Count) { Say "Enter on its own: use the $($near.Count) game(s) found next to this installer." }
        Say 'q: quit without changing anything.'
        $raw = Read-Answer
        if ($null -eq $raw) { Say ''; Say 'No answer - nothing was changed.'; exit 0 }
        $p = Get-CleanPath $raw
        if ($p -match '^(q|quit|exit)$') { Say 'Nothing was changed.'; exit 0 }
        if ($p -eq '') {
            if ($near.Count) { return ,$near }
            Say '  No game was found next to this installer, so a folder is needed.'
            Say ''
            continue
        }
        if (-not (Test-Path -LiteralPath $p -PathType Container)) {
            Say "  There is no folder at: $p"
            Say ''
            continue
        }
        $full = (Resolve-Path -LiteralPath $p).Path
        $found = New-Object System.Collections.Generic.List[string]
        if (Test-GameRoot $full) { $found.Add($full) }
        else { foreach ($g in (Find-Games $full)) { $found.Add($g) } }
        if ($found.Count) { return ,$found }
        Say "  No RPG Maker MV/MZ game in $p, or in the folders inside it."
        Say '  A game folder holds index.html next to js\.'
        Say ''
    }
}

function Select-Games ($found) {
    $mode = if ($Uninstall) {'uninstall'} elseif ($DryRun) {'dryrun'} else {'install'}
    $verb = switch ($mode) { 'uninstall' {'remove GigaHack from'} 'dryrun' {'show what would change in'} default {'install into'} }
    $games = @()
    foreach ($r in $found) {
        $eng = Get-Engine $r; $ver = Get-InstalledVersion $r
        $can = $true; $on = $true; $note = ''
        if ($eng -eq 'unknown') { $can = $false; $note = 'not an MV or MZ game (no rpg_core.js or rmmz_core.js)' }
        elseif ($mode -eq 'uninstall') {
            if (-not $ver) { $can = $false; $note = 'GigaHack is not installed here' }
            else { $note = "GigaHack $ver installed" }
        }
        elseif (-not $ver)        { $note = 'not installed' }
        elseif ($ver -eq $Version) { $on = $false; $note = "GigaHack $ver installed, up to date" }
        else                      { $note = "GigaHack $ver installed - updates to $Version" }
        if (-not $can) { $on = $false }
        $games += [pscustomobject]@{ Root = $r; Engine = $eng; Title = (Get-Title $r); Note = $note; Can = $can; On = $on }
    }

    Say "Found $($games.Count) RPG Maker game(s):"
    while ($true) {
        Say ''
        for ($i = 0; $i -lt $games.Count; $i++) {
            $g = $games[$i]
            $box = if (-not $g.Can) {'[-]'} elseif ($g.On) {'[x]'} else {'[ ]'}
            Say ('  {0} {1,2}  {2}  [{3}]  {4}' -f $box, ($i + 1), $g.Title, $g.Engine, $g.Note)
            Say ('            ' + $g.Root)
        }
        Say ''
        Say 'Type numbers to tick or untick games (2, 1 3, 2-4), +2 / -2 to turn one'
        Say 'on / off, + / - for all of them.'
        Say "Enter: $verb the ticked games.   q: quit without changing anything."
        $ans = Read-Answer
        if ($null -eq $ans) { Say ''; Say 'No answer - nothing was changed.'; exit 0 }
        $ans = ($ans -replace '[,\t]', ' ').Trim()
        if ($ans -eq '') { break }
        if ($ans -match '^(q|quit|exit)$') { Say 'Nothing was changed.'; exit 0 }

        $unknown = @(); $locked = @()
        foreach ($tok in ($ans -split '\s+')) {
            if ($tok -match '^(\+|a|all|\*)$') { foreach ($g in $games) { if ($g.Can) { $g.On = $true } };  continue }
            if ($tok -match '^(-|n|none)$')    { foreach ($g in $games) { if ($g.Can) { $g.On = $false } }; continue }
            $op = 'toggle'; $t = $tok
            if ($t.StartsWith('+'))     { $op = 'on';  $t = $t.Substring(1) }
            elseif ($t.StartsWith('-')) { $op = 'off'; $t = $t.Substring(1) }
            $m = [regex]::Match($t, '^(\d+)(?:-(\d+))?$')
            if (-not $m.Success) { $unknown += $tok; continue }
            $lo = [int]$m.Groups[1].Value
            $hi = if ($m.Groups[2].Success) { [int]$m.Groups[2].Value } else { $lo }
            if ($lo -gt $hi) { $x = $lo; $lo = $hi; $hi = $x }
            if ($lo -lt 1 -or $hi -gt $games.Count) { $unknown += $tok; continue }
            for ($j = $lo; $j -le $hi; $j++) {
                $g = $games[$j - 1]
                if (-not $g.Can) { $locked += $j; continue }
                $g.On = switch ($op) { 'on' {$true} 'off' {$false} default {-not $g.On} }
            }
        }
        if ($unknown.Count) { Say ('  not understood: ' + ($unknown -join ' ')) }
        if ($locked.Count)  { Say ('  cannot be ticked: ' + ($locked -join ' ') + ' - the reason is beside it') }
    }

    $picked = New-Object System.Collections.Generic.List[string]
    foreach ($g in $games) { if ($g.On) { $picked.Add($g.Root) } }
    if (-not $picked.Count) { Say 'No game ticked - nothing was changed.'; exit 0 }
    Say ''
    return ,$picked
}

#-----------------------------------------------------------------------------
# plugins.js surgery
#
# The file is `var $plugins = [ {...}, {...} ];`. It is not parsed as
# JavaScript - a game may have reformatted or minified it, and a parser that
# is wrong about one game is worse than no parser. Instead: strip any previous
# GigaHack block, find the LAST ']' (which closes the array on every real
# plugins.js whatever the formatting), look at the last significant character
# before it to decide whether a separating comma is needed, and insert there.
#-----------------------------------------------------------------------------
function Remove-Block ($text) {
    # Removes the block AND the separating comma in front of it. Dropping the
    # comma is not tidiness: `[{"A"},,{"B"}]` is a legal array literal with a
    # HOLE in it, PluginManager reads plugin.name off the undefined slot and
    # throws during boot - a red screen, from a file that looks fine in a diff.
    #
    # This also normalises CRLF to LF across the whole file. JavaScript does
    # not care, and preserving them would mean detecting and reapplying the
    # original ending per line for no benefit. The shell installer preserves
    # them; this one does not, and that is the only behavioural difference
    # between the two.
    $lines = $text -split "`r?`n", 0
    $out = New-Object System.Collections.Generic.List[string]
    $inBlock = $false
    $prev = $null
    foreach ($line in $lines) {
        if ($line -match '^//\s*>>>\s*GigaHack') {
            if ($null -ne $prev) {
                # The comma may be on its own line (formatted) or at the end of
                # the preceding line (minified).
                $prev = $prev -replace ',[ \t\r]*$', ''
                if ($prev -match '^[ \t\r]*$') { $prev = $null }
            }
            $inBlock = $true
            continue
        }
        if ($inBlock) {
            if ($line -match '^//\s*<<<\s*GigaHack END') { $inBlock = $false }
            continue
        }
        if ($null -ne $prev) { $out.Add($prev) }
        $prev = $line
    }
    if ($null -ne $prev) { $out.Add($prev) }
    return ($out -join "`n")
}

function New-Entries {
    $sb = New-Object System.Text.StringBuilder
    [void]$sb.AppendLine($BeginMark)
    $mods = Get-Modules
    for ($i = 0; $i -lt $mods.Count; $i++) {
        $line = '{"name":"' + $mods[$i] + '","status":true,"description":"GigaHack ' + $Version + '","parameters":{}}'
        if ($i -lt $mods.Count - 1) { $line += ',' }
        [void]$sb.AppendLine($line)
    }
    [void]$sb.Append($EndMark)
    return $sb.ToString()
}

function Add-Block ($text, $entries) {
    $pos = $text.LastIndexOf(']')
    if ($pos -lt 0) { throw 'NO_ARRAY' }
    $head = $text.Substring(0, $pos)
    $tail = $text.Substring($pos)

    $sep = $null
    for ($i = $head.Length - 1; $i -ge 0; $i--) {
        $c = $head[$i]
        if ($c -eq ' ' -or $c -eq "`t" -or $c -eq "`n" -or $c -eq "`r") { continue }
        if     ($c -eq '}') { $sep = ",`n" }   # a plugin precedes us
        elseif ($c -eq ',') { $sep = "`n" }    # trailing comma already there
        elseif ($c -eq '[') { $sep = "`n" }    # empty array
        else { throw "ODD_CHAR:$c" }
        break
    }
    if ($null -eq $sep) { throw 'NO_ARRAY' }
    # The newline before $tail is load-bearing: the END marker is a line
    # comment, so without it the closing "];" lands on the commented line and
    # the whole array disappears.
    return $head + $sep + $entries + "`n" + $tail
}

#-----------------------------------------------------------------------------
# Operations
#-----------------------------------------------------------------------------
function Invoke-Verify ($root, $quiet) {
    $eng = Get-Engine $root
    if (-not $quiet) { Say "$root  [$eng]" }
    $mods = Get-Modules
    $missing = @(); $n = 0
    foreach ($m in $mods) {
        $n++
        $f = Join-Path $root "js\plugins\$m.js"
        if (-not (Test-Path -LiteralPath $f)) { $missing += $m; continue }
        try { [void][System.IO.File]::ReadAllBytes($f) }
        catch {
            # A file the game cannot READ is invisible, not broken: an
            # existence check needs only directory permission, so presence,
            # size and checksum all report fine while every read fails.
            Bad "present but NOT READABLE by the game: $m"
            $missing += $m
        }
    }
    $pj = Join-Path $root 'js\plugins.js'
    $text = [string](Get-Content -LiteralPath $pj -Raw -Encoding UTF8)
    $listed = $text.Contains($AnyBegin)
    $last = $true
    if ($listed) {
        $after = $text.Substring($text.IndexOf($EndMark) + $EndMark.Length)
        if ($after -match '"name"') { $last = $false }
    }
    if ($missing.Count) { Bad ("missing or unreadable: " + ($missing -join ', ')) }
    if (-not $listed) {
        Bad 'js\plugins.js does not list GigaHack.'
        Bad 'If the game was updated it may have replaced that file - re-run this installer.'
    } elseif (-not $last) {
        Bad 'GigaHack is listed but NOT LAST in js\plugins.js.'
        Bad 'Plugins after it wrap our hooks and can undo what the menu does. Re-run this installer.'
    }
    if (-not $missing.Count -and $listed -and $last) {
        if (-not $quiet) { Step "ok - $n modules present and readable, listed last in js\plugins.js" }
        return $true
    }
    return $false
}

function Invoke-Install ($root, $dry) {
    $eng = Get-Engine $root
    Say "$root  [$eng]"
    if ($eng -eq 'unknown') {
        Bad 'no js\rpg_core.js or js\rmmz_core.js - this does not look like an MV or MZ game.'
        $script:Skipped++; return
    }
    $pj = Join-Path $root 'js\plugins.js'
    $pluginsDir = Join-Path $root 'js\plugins'

    try { $probe = Join-Path $pluginsDir '.gigahack-write-probe'
          [System.IO.File]::WriteAllText($probe, 'ok'); Remove-Item -LiteralPath $probe -Force }
    catch {
        Bad 'js\plugins\ is not writable.'
        Bad 'A Steam install may need the game folder made writable first, or copy the game elsewhere.'
        $script:Failed++; return
    }

    # Back up the original ONCE, and never overwrite that backup - the point of
    # it is to hold the file as the game shipped it, and a second run would
    # otherwise capture our own edit as the "original".
    #
    # The exception is a plugins.js with no GigaHack block in it: that is the
    # game's own file as it stands NOW - a game update replaced it - so it
    # supersedes the old backup. Keeping the old one would make a later
    # uninstall put back the plugin list from before the update.
    $backup = $pj + $BackupSuffix
    $current = [string](Get-Content -LiteralPath $pj -Raw -Encoding UTF8)
    if (-not (Test-Path -LiteralPath $backup)) {
        if ($dry) { Step 'would back up js\plugins.js' }
        else {
            try { Copy-Item -LiteralPath $pj -Destination $backup -Force }
            catch { Bad "could not back up js\plugins.js - nothing was changed: $($_.Exception.Message)"; $script:Failed++; return }
            Step "backed up js\plugins.js -> plugins.js$BackupSuffix"
        }
    } elseif (-not $current.Contains($AnyBegin)) {
        if ($dry) { Step "would refresh the backup (js\plugins.js has no GigaHack entries, so it is the game's current file)" }
        else {
            try { Copy-Item -LiteralPath $pj -Destination $backup -Force }
            catch { Bad "could not refresh plugins.js$BackupSuffix - nothing was changed: $($_.Exception.Message)"; $script:Failed++; return }
            Step "backup refreshed - js\plugins.js had no GigaHack entries, so it is the game's current file"
        }
    } else { Step 'backup already exists (kept from the first install)' }

    $mods = Get-Modules
    foreach ($m in $mods) {
        $src = Join-Path $Payload "$m.js"
        if (-not (Test-Path -LiteralPath $src)) { Bad "payload is incomplete: $m.js is missing from $Payload"; $script:Failed++; return }
        if (-not $dry) {
            try { Copy-Item -LiteralPath $src -Destination (Join-Path $pluginsDir "$m.js") -Force }
            catch { Bad "could not copy $m.js into js\plugins\ - js\plugins.js was left untouched: $($_.Exception.Message)"; $script:Failed++; return }
        }
    }
    Step (($(if ($dry) {'would copy'} else {'copied'})) + " $($mods.Count) modules into js\plugins\")

    $text = [string](Get-Content -LiteralPath $pj -Raw -Encoding UTF8)
    try { $new = Add-Block (Remove-Block $text) (New-Entries) }
    catch {
        switch -Wildcard ($_.Exception.Message) {
            '*NO_ARRAY*'  { Bad 'js\plugins.js has no "]" - it is not the array this expects. Left untouched.' }
            '*ODD_CHAR*'  { Bad "js\plugins.js ends in a shape this installer does not recognise ($($_.Exception.Message)). Left untouched." }
            default       { Bad "could not rewrite js\plugins.js: $($_.Exception.Message)" }
        }
        Bad "Add the entries by hand, or restore plugins.js$BackupSuffix and report this."
        $script:Failed++; return
    }

    # Sanity-check BEFORE replacing anything. A plugins.js that does not parse
    # is a red screen on next launch.
    $got = ([regex]::Matches($new, '"GigaHack_')).Count
    if (-not $new.Contains('$plugins')) { Bad 'the rewritten js\plugins.js lost its $plugins declaration. Left untouched.'; $script:Failed++; return }
    if ($got -ne $mods.Count) { Bad "the rewritten js\plugins.js has $got GigaHack entries, expected $($mods.Count). Left untouched."; $script:Failed++; return }

    if ($dry) { Step "would write js\plugins.js with $($mods.Count) entries appended at the end" }
    else {
        # UTF-8 with no BOM. A BOM before `var $plugins` is a parse error in
        # some NW.js builds, and the file looks perfectly normal in an editor.
        [System.IO.File]::WriteAllText($pj, $new, (New-Object System.Text.UTF8Encoding $false))
        Step "js\plugins.js updated - $($mods.Count) entries, appended last"
        if (Invoke-Verify $root $true) { Step 'verified' }
        else { Bad 'verification failed after install - run with -Verify for detail'; $script:Failed++; return }
    }
    $script:Ok++
}

function Invoke-Uninstall ($root) {
    Say $root
    $pj = Join-Path $root 'js\plugins.js'
    $mods = Get-Modules

    # plugins.js FIRST, and the module files only once it no longer lists
    # them. The other order left a plugins.js naming deleted files - a red
    # screen on launch - whenever the restore failed.
    $backup = $pj + $BackupSuffix
    try {
        if (Test-Path -LiteralPath $backup) {
            Copy-Item -LiteralPath $backup -Destination $pj -Force
            Remove-Item -LiteralPath $backup -Force
            Step 'js\plugins.js restored from the backup, byte for byte'
        } else {
            $text = [string](Get-Content -LiteralPath $pj -Raw -Encoding UTF8)
            if ($text.Contains($AnyBegin)) {
                [System.IO.File]::WriteAllText($pj, (Remove-Block $text), (New-Object System.Text.UTF8Encoding $false))
                Step 'GigaHack entries removed from js\plugins.js (no backup was present)'
            } else { Step 'js\plugins.js had no GigaHack entries' }
        }
    } catch {
        Bad "could not restore js\plugins.js - no module file was removed: $($_.Exception.Message)"
        $script:Failed++; return
    }

    $n = 0; $stuck = @()
    foreach ($m in $mods) {
        $f = Join-Path $root "js\plugins\$m.js"
        if (Test-Path -LiteralPath $f) {
            try { Remove-Item -LiteralPath $f -Force; $n++ } catch { $stuck += $m }
        }
    }
    Step "removed $n module files"
    # Harmless to the game now that plugins.js no longer lists them, but said.
    if ($stuck.Count) { Bad ("could not remove: " + ($stuck -join ', ')) }
    $script:Ok++
}

#-----------------------------------------------------------------------------
# Main
#-----------------------------------------------------------------------------
Say "GigaHack $Version installer"
Say ''

# Ask where the games are - and then which of them - when nobody named a
# folder and there is someone to ask: a console, or -Pick. Verify changes
# nothing, so it never asks; -Path is an answer already; and with no console a
# script keeps the old behaviour of using every game found next to the
# installer, said rather than silent.
$interactive = [Environment]::UserInteractive -and -not [Console]::IsInputRedirected
$Ask = (-not $Path) -and (-not $Verify) -and (-not $All) -and ($Pick -or $interactive)

$roots = New-Object System.Collections.Generic.List[string]
if ($Ask) {
    $roots = Read-GameFolder
} elseif ($Path) {
    foreach ($p in $Path) {
        if (-not (Test-Path -LiteralPath $p -PathType Container)) { Bad "$p does not exist."; $script:Skipped++; continue }
        if (Test-GameRoot $p) { $roots.Add((Resolve-Path -LiteralPath $p).Path) }
        else {
            $found = Find-Games (Resolve-Path -LiteralPath $p).Path
            if ($found.Count) { $found | ForEach-Object { $roots.Add($_) } }
            else {
                Bad "$p is not an RPG Maker MV/MZ game folder, and none was found inside it."
                Bad 'Expected index.html, js\plugins.js and js\plugins\ together.'
                $script:Skipped++
            }
        }
    }
} else {
    (Find-Games (Get-Location).Path)        | ForEach-Object { if (-not $roots.Contains($_)) { $roots.Add($_) } }
    $parent = Split-Path -Parent (Get-Location).Path
    if ($parent) {
        (Find-Games $parent) | ForEach-Object { if (-not $roots.Contains($_)) { $roots.Add($_) } }
    }
}

if (-not $roots.Count) {
    Say 'No RPG Maker MV/MZ game folder found.'
    Say ''
    Say 'Run this from inside the game folder, or pass the path:'
    Say '    .\gigahack-install.ps1 -Path "C:\Games\YourGame"'
    Say ''
    Say 'The game folder is the one holding index.html next to js\.'
    exit 1
}

# Which of the games - see $Ask above; -Pick also asks over -Path folders.
if ($Ask -or ($Pick -and -not $Verify -and -not $All)) {
    $roots = Select-Games $roots
} elseif (-not $Path -and -not $Verify -and -not $All) {
    Say "Found $($roots.Count) game(s). No console to ask in, so all of them are used -"
    Say 'pass -Path, or -Pick, to choose.'
    Say ''
}

foreach ($root in $roots) {
    if     ($Uninstall) { Invoke-Uninstall $root }
    elseif ($Verify)    { if (Invoke-Verify $root) { $script:Ok++ } else { $script:Failed++ } }
    else                { Invoke-Install $root ([bool]$DryRun) }
    Say ''
}

$mode = if ($Uninstall) {'uninstall'} elseif ($Verify) {'verify'} elseif ($DryRun) {'dry run'} else {'install'}
Say "$($mode): $script:Ok ok, $script:Failed failed, $script:Skipped skipped"
if (-not $Uninstall -and -not $Verify -and -not $DryRun -and $script:Ok -gt 0) {
    Say ''
    Say 'Launch the game and press the menu key - the default is derived from'
    Say "which keys the game's own plugins have already claimed, and the boot"
    Say 'log names it. If nothing happens, open the developer console and look'
    Say 'for lines beginning [GigaHack].'
}
if ($script:Failed -gt 0) { exit 1 }
