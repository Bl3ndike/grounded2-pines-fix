#requires -Version 5.1
<#
.SYNOPSIS
  Grounded 2 - Signals and Stashes / Pines trigger repair (Windows x64, Steam).
.DESCRIPTION
  Tested format: 0.6.0.5. Uses the open-source ooz v7.0 Kraken decoder (no game DLL).
  Automatically locates the trigger by its serialized class path, not a fixed
  save offset. Only resets the consumed trigger flag when the known 7/8 quest
  state matches. Does not complete or skip the quest.
  Default: analysis and confirmation. -CheckOnly never modifies the save; temporary decode files are cleaned up.
  -SavePath accepts a World.csav file or its save folder.
  -OozPath accepts a trusted local ooz x64 executable. Otherwise the script
  offers to download the official release temporarily from its GitHub repository.
.EXAMPLE
  .\Grounded2-PinesFix-v1.1.ps1
.EXAMPLE
  .\Grounded2-PinesFix-v1.1.ps1 -SavePath 'D:\Backup\World.csav' -CheckOnly
.NOTES
  Close the game and disable Steam Cloud before patching.
  Only the official ooz archive is downloaded after explicit consent.
  Save contents never leave the computer. Use only your own trusted game saves.
  Backup is stored outside the save tree. Windows PowerShell 5.1 or PS 7 x64.
#>
[CmdletBinding()]
param(
    [string]$SavePath,
    [string]$OozPath,
    [string]$BackupRoot = (Join-Path ([Environment]::GetFolderPath('MyDocuments')) 'Grounded2-PinesFix-Backups'),
    [switch]$CheckOnly
)

Set-StrictMode -Version Latest
$ErrorActionPreference = 'Stop'
$script:StatusCode = 0

$QuestId = 'Augusta_MQ_02A_Signals_Stash'
$QuestTable = '/Game/Blueprints/Quests/Table_Quests_ALL.Table_Quests_ALL'
$ActorPath = '/Game/_Augusta/Quests/MainStoryQuest/MQ02_A_FTUE_To_StatueLab/BP_Trigger_Approach_MolarStash.BP_Trigger_Approach_MolarStash_C'
$BlockSize = 262144
$KnownVersion = '0.6.0.5'
$Latin = [Text.Encoding]::GetEncoding(28591)

function Say([string]$Message, [ConsoleColor]$Color = 'Gray') {
    Write-Host $Message -ForegroundColor $Color
}
function Require([bool]$Condition, [string]$Message) {
    if (-not $Condition) { throw $Message }
}
function Read-U32([byte[]]$Data, [int]$At) {
    Require ($At -ge 0 -and $At -le $Data.Length - 4) 'Truncated or invalid save structure.'
    return [BitConverter]::ToUInt32($Data, $At)
}
function Hash-Bytes([byte[]]$Data) {
    $sha = [Security.Cryptography.SHA256]::Create()
    try { return ([BitConverter]::ToString($sha.ComputeHash($Data))).Replace('-','') }
    finally { $sha.Dispose() }
}
function Find-All([string]$Haystack, [string]$Needle) {
    $hits = New-Object 'System.Collections.Generic.List[int]'
    $pos = 0
    while ($pos -lt $Haystack.Length) {
        $at = $Haystack.IndexOf($Needle,$pos,[StringComparison]::Ordinal)
        if ($at -lt 0) { break }
        $hits.Add($at)
        $pos = $at + $Needle.Length
    }
    return ,($hits.ToArray())
}
function Read-SaveVersion([string]$World) {
    $header = Join-Path (Split-Path -Parent $World) 'SaveGameHeaderData.savheader'
    Require (Test-Path -LiteralPath $header -PathType Leaf) 'SaveGameHeaderData.savheader not found in the selected save folder. Select a complete save slot.'
    $b = [IO.File]::ReadAllBytes($header)
    Require ($b.Length -ge 16) 'Invalid save header.'
    $n = [int](Read-U32 $b 8)
    Require ($n -gt 1 -and $n -le 50 -and 12+$n -le $b.Length -and $b[12+$n-1] -eq 0) 'Unknown save header format.'
    return [Text.Encoding]::ASCII.GetString($b,12,$n-1)
}
function Find-World {
    if ($SavePath) {
        $p = (Resolve-Path -LiteralPath $SavePath).ProviderPath
        if (Test-Path -LiteralPath $p -PathType Container) { $p = Join-Path $p 'World.csav' }
        Require (Test-Path -LiteralPath $p -PathType Leaf) 'World.csav was not found.'
        Require ([IO.Path]::GetFileName($p) -ieq 'World.csav') 'Please select World.csav, not a player save.'
        return $p
    }
    $base = Join-Path $env:USERPROFILE 'Saved Games\Grounded2'
    $items = @()
    if (Test-Path -LiteralPath $base -PathType Container) {
        $items = @(Get-ChildItem -LiteralPath $base -Filter 'World.csav' -Recurse -ErrorAction SilentlyContinue | Where-Object { -not $_.PSIsContainer } | Sort-Object LastWriteTime -Descending | Select-Object -First 12)
    }
    if ($items.Count -gt 0) {
        Say 'Choose the save slot to inspect (latest first):' Cyan
        for ($i=0; $i -lt $items.Count; $i++) {
            Say (' [{0}] {1:yyyy-MM-dd HH:mm:ss}   {2}' -f ($i+1),$items[$i].LastWriteTime,$items[$i].DirectoryName)
        }
        Say ' [P] Enter a different full World.csav path'
        $choice = Read-Host 'Select a number or P'
        if ($choice -match '^\d+$' -and [int]$choice -ge 1 -and [int]$choice -le $items.Count) {
            return $items[[int]$choice-1].FullName
        }
        Require ($choice -ieq 'P') 'No save selected.'
    }
    $path = (Read-Host 'Full path to World.csav (or its folder)').Trim().Trim('"')
    Require ($path.Length -gt 0) 'No save path provided.'
    $p = (Resolve-Path -LiteralPath $path).ProviderPath
    if (Test-Path -LiteralPath $p -PathType Container) { $p = Join-Path $p 'World.csav' }
    Require ((Test-Path -LiteralPath $p -PathType Leaf) -and [IO.Path]::GetFileName($p) -ieq 'World.csav') 'World.csav not found.'
    return $p
}
# Official upstream release, explicitly pinned to v7.0, GitHub commit 0503806.
# Source: https://github.com/powzix/ooz/tree/v7.0
# No game DLL or installer is needed. The decoder is not fuzz-safe.
$OozUrl = 'https://github.com/powzix/ooz/releases/download/v7.0/ooz-7.0.zip'
$script:ToolTemp = $null
function Test-X64Executable([string]$Path) {
    $stream=[IO.File]::OpenRead($Path)
    try {
        $reader=New-Object IO.BinaryReader($stream)
        if ($stream.Length -lt 128 -or $reader.ReadUInt16() -ne 0x5a4d) { return $false }
        $stream.Position=0x3c
        $pe=$reader.ReadUInt32()
        if ($pe -gt $stream.Length-24) { return $false }
        $stream.Position=$pe
        return ($reader.ReadUInt32() -eq 0x4550 -and $reader.ReadUInt16() -eq 0x8664)
    } finally { $stream.Dispose() }
}
function Find-Ooz {
    if ($OozPath) {
        $p=(Resolve-Path -LiteralPath $OozPath).ProviderPath
        Require ((Test-Path -LiteralPath $p -PathType Leaf) -and [IO.Path]::GetFileName($p) -match '^ooz.*\.exe$') 'Specify a trusted local ooz executable.'
        Require (Test-X64Executable $p) 'The executable is not a Windows x64 PE file.'
        return $p
    }

    Say 'No game Oodle DLL required. This tool uses the upstream open-source ooz v7.0 executable.' Cyan
    Say "Official download: $OozUrl"
    Say 'The external decoder is an unsigned third-party program. It is not fuzz-safe: use only your own trusted local game saves.' Yellow
    Say 'The ZIP and decoder will be downloaded to a temporary directory, run locally and removed when this script exits.'
    Say 'Alternatively, cancel and use -OozPath with an independently obtained trusted x64 ooz.exe.'
    $answer=Read-Host 'Type DOWNLOAD to download and run the official release'
    Require ($answer -ceq 'DOWNLOAD') 'Download declined. No save files were modified.'
    $script:ToolTemp=Join-Path ([IO.Path]::GetTempPath()) ('G2-PinesFix-ooz-'+[Guid]::NewGuid().ToString('N'))
    [void][IO.Directory]::CreateDirectory($script:ToolTemp)
    $zip=Join-Path $script:ToolTemp 'ooz-7.0.zip'
    $dest=Join-Path $script:ToolTemp 'release'
    $oldProtocol=[Net.ServicePointManager]::SecurityProtocol
    try {
        [Net.ServicePointManager]::SecurityProtocol=$oldProtocol -bor [Net.SecurityProtocolType]::Tls12
        Invoke-WebRequest -UseBasicParsing -Uri $OozUrl -OutFile $zip -TimeoutSec 120
    } finally {
        [Net.ServicePointManager]::SecurityProtocol=$oldProtocol
    }
    Require ((Get-Item -LiteralPath $zip).Length -le 52428800) 'Unexpected archive size.'
    Say ('Downloaded archive SHA256: '+(Get-FileHash -LiteralPath $zip -Algorithm SHA256).Hash)
    Expand-Archive -LiteralPath $zip -DestinationPath $dest
    $exes=@(Get-ChildItem -LiteralPath $dest -Recurse -Filter 'ooz*.exe' | Where-Object { -not $_.PSIsContainer -and (Test-X64Executable $_.FullName) })
    Require ($exes.Count -eq 1) 'Expected exactly one x64 ooz executable in the release. Extract the official ZIP manually and use -OozPath.'
    return $exes[0].FullName
}
function Decode-CSAV([string]$Executable, [byte[]]$Packed) {
    Require ($Packed.Length -ge 10 -and $Packed.Length -le 268435464) 'Invalid or oversized CSAV.'
    $n=[int](Read-U32 $Packed 0)
    Require ($n -gt 0 -and $n -le 268435456) 'Invalid or oversized decompressed CSAV.'
    # Reject unexpected block framing before the external decoder sees the file.
    $null=Parse-Blocks $Packed $n
    $temp=Join-Path ([IO.Path]::GetTempPath()) ('G2-PinesFix-raw-'+[Guid]::NewGuid().ToString('N'))
    [void][IO.Directory]::CreateDirectory($temp)
    try {
        $inputFile=Join-Path $temp 'input.ooz'
        $output=Join-Path $temp 'output.raw'
        # CSAV = [u32 raw size][u32 compressed size][Kraken payload].
        # ooz = [u64 raw size][Kraken payload]. Only the temporary header changes.
        $wrapped=[byte[]]$Packed.Clone()
        [Array]::Clear($wrapped,4,4)
        [IO.File]::WriteAllBytes($inputFile,$wrapped)
        $psi=New-Object Diagnostics.ProcessStartInfo
        $psi.FileName=$Executable
        $psi.Arguments='-d input.ooz output.raw'
        $psi.WorkingDirectory=$temp
        $psi.UseShellExecute=$false
        $psi.CreateNoWindow=$true
        $psi.RedirectStandardOutput=$true
        $psi.RedirectStandardError=$true
        $proc=New-Object Diagnostics.Process
        try {
            $proc.StartInfo=$psi
            Require ($proc.Start()) 'Could not start ooz.'
            $stdout=$proc.StandardOutput.ReadToEndAsync()
            $stderr=$proc.StandardError.ReadToEndAsync()
            if (-not $proc.WaitForExit(60000)) {
                $proc.Kill()
                $proc.WaitForExit()
                throw 'ooz timed out.'
            }
            $proc.WaitForExit()
            Require ($proc.ExitCode -eq 0) ('ooz decode failed: '+$stderr.Result)
            Require (Test-Path -LiteralPath $output -PathType Leaf) 'ooz did not produce an output file.'
            Require ((Get-Item -LiteralPath $output).Length -eq $n) 'Decoded size does not match CSAV header.'
            return ,([IO.File]::ReadAllBytes($output))
        } finally { $proc.Dispose() }
    } finally {
        Remove-Item -LiteralPath $temp -Recurse -Force -ErrorAction SilentlyContinue
    }
}

function Locate-Trigger([byte[]]$Raw) {
    $contents = $Latin.GetString($Raw)
    $prefix = [string]$QuestTable + [char]0 + $Latin.GetString([BitConverter]::GetBytes([int]($QuestId.Length+1))) + $QuestId + [char]0
    $q = Find-All $contents $prefix
    Require ($q.Length -eq 9) ('Expected exactly 9 records (1 quest + 8 objectives), found {0}. No modification.' -f $q.Length)
    $parent = $q[0] + $prefix.Length
    $started = Read-U32 $Raw $parent
    $finished = Read-U32 $Raw ($parent+4)
    Require ((Read-U32 $Raw ($parent+8)) -eq 8 -and (Read-U32 $Raw ($parent+12)) -eq 2) 'Unknown quest record layout.'
    $done = 0
    $values = New-Object 'System.Collections.Generic.List[int]'
    for ($i=0; $i -lt 8; $i++) {
        $at = $q[$i+1] + $prefix.Length
        $id = Read-U32 $Raw $at
        $progress = Read-U32 $Raw ($at+8)
        Require ($id -eq $i -and $progress -le 1 -and (Read-U32 $Raw ($at+12)) -eq 1) 'Unknown objective structure.'
        $values.Add([int]$progress)
        if ($progress -eq 1) { $done++ }
        Say ('  Objective {0}/8: {1}' -f ($i+1),$(if ($progress -eq 1) { 'COMPLETE' } else { 'INCOMPLETE' })) $(if ($progress -eq 1) { 'Green' } else { 'Yellow' })
    }
    if ($finished -eq 1 -or $done -eq 8) { Say 'Quest is already complete. No modification needed.' Green; return -1 }
    Require ($started -eq 1 -and $finished -eq 0 -and $done -eq 7 -and $values[2] -eq 0) 'Not the specific known Pines 7/8 issue. No file was modified.'
    $needle = $ActorPath + [char]0
    $hits = Find-All $contents $needle
    Require ($hits.Length -eq 1) ('Expected exactly 1 Molar Stash trigger, found {0}.' -f $hits.Length)
    $start = $hits[0]
    Require ((Read-U32 $Raw ($start-4)) -eq $needle.Length) 'Trigger string length marker did not match.'
    $end = $start + $needle.Length
    # Actor record in 0.6.0.5: 10 doubles (transform), 2 zero bytes, DWORD flag.
    Require ($end+96 -lt $Raw.Length -and $Raw[$end+80] -eq 0 -and $Raw[$end+81] -eq 0) 'Trigger record does not match the known layout.'
    $quatNorm = 0.0
    for ($i=0; $i -lt 10; $i++) {
        $v = [BitConverter]::ToDouble($Raw,$end+8*$i)
        Require (-not [double]::IsNaN($v) -and -not [double]::IsInfinity($v)) 'Invalid trigger transform.'
        if ($i -lt 4) { $quatNorm += $v*$v }
        if ($i -ge 7) { Require ($v -gt 0 -and $v -lt 1000) 'Invalid trigger scale.' }
    }
    Require ([Math]::Abs($quatNorm-1.0) -lt 0.01) 'Unexpected trigger rotation; refusing to alter the save.'
    $flagOffset = $end+82
    $flag = Read-U32 $Raw $flagOffset
    Require ($flag -le 1) 'Trigger flag is not a known Boolean.'
    Say ('  Trigger location: 0x{0:X8} (found dynamically)' -f $flagOffset) Cyan
    if ($flag -eq 0) { Say 'Trigger is already reset. Re-enter the stash area; no file changes needed.' Yellow; return -1 }
    Say '  Trigger state: consumed (1). Safe candidate for reset (0).' Cyan
    return $flagOffset
}

function Parse-Blocks([byte[]]$Packed, [int]$RawLen) {
    Require ((Read-U32 $Packed 0) -eq $RawLen -and (Read-U32 $Packed 4) -eq $Packed.Length-8) 'Invalid CSAV size header.'
    $blocks = New-Object 'System.Collections.Generic.List[object]'
    $pos=8
    for ($off=0; $off -lt $RawLen; $off+=$BlockSize) {
        $n=[Math]::Min($BlockSize,$RawLen-$off)
        Require ($pos+2 -le $Packed.Length) 'Truncated Oodle block.'
        $a=[int]$Packed[$pos]; $b=[int]$Packed[$pos+1]
        Require (($a -band 0x3f) -eq 0x0c -and ($b -band 0x7f) -eq 6) 'Unsupported Oodle block format (expected Kraken type 6).'
        $q=$pos+2
        if (($a -band 0x40) -ne 0) {
            $q+=$n
        } else {
            Require ($q+3 -le $Packed.Length) 'Truncated Oodle quantum header.'
            $h=([int]$Packed[$q] -shl 16) -bor ([int]$Packed[$q+1] -shl 8) -bor [int]$Packed[$q+2]
            $size=$h -band 0x3ffff
            if ($size -eq 0x3ffff) {
                Require (($h -shr 18) -eq 1) 'Unknown Kraken special quantum.'
                $q+=4
            } else {
                $q+=3+$size+1
                if (($b -band 0x80) -ne 0) { $q+=3 }
            }
        }
        Require ($q -gt $pos -and $q -le $Packed.Length) 'Corrupt Oodle block length.'
        $blocks.Add([pscustomobject]@{Offset=$off; RawLength=$n; Start=$pos; Length=$q-$pos; Header=$a})
        $pos=$q
    }
    Require ($pos -eq $Packed.Length) 'Oodle block walk did not consume the full save.'
    return ,($blocks.ToArray())
}
function Make-Patch([byte[]]$Original, [byte[]]$Expected, [object[]]$Blocks, [int]$At, [bool]$RawSuffix) {
    $target=[int][Math]::Floor($At/$BlockSize)
    $ms=New-Object IO.MemoryStream
    try {
        $ms.Write([byte[]](0,0,0,0,0,0,0,0),0,8)
        for ($i=0; $i -lt $Blocks.Length; $i++) {
            $blk=$Blocks[$i]
            if ($i -eq $target -or ($RawSuffix -and $i -ge $target)) {
                # Use standard stored/uncompressed Kraken block. Keep restart flag.
                $ms.WriteByte([byte](0x4c -bor ($blk.Header -band 0x80)))
                $ms.WriteByte(6)
                $ms.Write($Expected,$blk.Offset,$blk.RawLength)
            } else {
                $ms.Write($Original,$blk.Start,$blk.Length)
            }
        }
        $out=$ms.ToArray()
        [Buffer]::BlockCopy([BitConverter]::GetBytes([int]$Expected.Length),0,$out,0,4)
        [Buffer]::BlockCopy([BitConverter]::GetBytes([int]($out.Length-8)),0,$out,4,4)
        return ,$out
    } finally { $ms.Dispose() }
}

function Assert-GameClosed {
    $running = @(Get-Process -ErrorAction SilentlyContinue | Where-Object { $_.ProcessName -match '^(Augusta|Grounded2|Grounded 2)([-_].*)?$' })
    Require ($running.Count -eq 0) 'Grounded 2 appears to be running. Close it before patching.'
}
try {
    Require ($env:OS -eq 'Windows_NT' -and [Environment]::Is64BitProcess) 'Use 64-bit PowerShell on Windows.'
    Say '============================================================' Cyan
    Say '   GROUNDED 2 | PINES QUEST REPAIR v1.1' Cyan
    Say '   Signals and Stashes - one-byte trigger reset' Cyan
    Say '============================================================' Cyan
    if (-not $CheckOnly) { Assert-GameClosed }
    $world = Find-World
    $version = Read-SaveVersion $world
    Say "Save: $world"
    Say "Save version: $version"
    Require ($version -eq $KnownVersion) "Unsupported game/save version. This release intentionally supports $KnownVersion only."
    $packed = [IO.File]::ReadAllBytes($world)
    $sourceHash = Hash-Bytes $packed
    Require ($packed.Length -ge 10 -and $packed.Length -le 268435464) 'Invalid or oversized CSAV.'
    $rawLength=[int](Read-U32 $packed 0)
    Require ($rawLength -gt 0 -and $rawLength -le 268435456) 'Invalid or oversized decompressed CSAV.'
    $blocks=Parse-Blocks $packed $rawLength
    $ooz = Find-Ooz
    Say "Decoder: $ooz"
    Say ('Decoder SHA256: '+(Get-FileHash -LiteralPath $ooz -Algorithm SHA256).Hash)
    $raw = Decode-CSAV $ooz $packed
    Say ('Decoded {0:N0} bytes.' -f $raw.Length) Green
    $at = Locate-Trigger $raw
    if ($at -lt 0) { return }
    $expected = [byte[]]$raw.Clone()
    $expected[$at]=0
    $expectedHash=Hash-Bytes $expected
    $candidate=Make-Patch $packed $expected $blocks $at $false
    $decoded=$null
    try { $decoded=Decode-CSAV $ooz $candidate }
    catch { Say ('First candidate decode failed: '+$_.Exception.Message) Yellow }
    if ($null -eq $decoded -or (Hash-Bytes $decoded) -ne $expectedHash) {
        Say 'A later compressed block refers to the changed data. Repacking remaining blocks safely.' Yellow
        $candidate=Make-Patch $packed $expected $blocks $at $true
        $decoded=Decode-CSAV $ooz $candidate
    }
    Require ($decoded.Length -eq $raw.Length -and (Hash-Bytes $decoded) -eq $expectedHash) 'Full re-decode validation failed. No files written.'
    $decoded[$at]=1
    Require ((Hash-Bytes $decoded) -eq (Hash-Bytes $raw)) 'Changes were not limited to one byte. No files written.'
    Say 'VERIFIED: exactly 1 decompressed byte changed (01 -> 00).' Green
    if ($CheckOnly) { Say 'CHECK ONLY: no file was modified.' Green; return }
    Say 'Close Grounded 2, disable Steam Cloud, and keep the game closed until this finishes.' Yellow
    $confirm=Read-Host 'Type FIX to back up and patch this exact save slot'
    if ($confirm -cne 'FIX') { Say 'Cancelled. No files modified.' Yellow; return }

    Assert-GameClosed
    Require ((Hash-Bytes ([IO.File]::ReadAllBytes($world))) -eq $sourceHash) 'Save changed since analysis. Stop and run the tool again.'
    $saveDir=Split-Path -Parent $world
    $saveRoot=[IO.Path]::GetFullPath((Join-Path $env:USERPROFILE 'Saved Games\Grounded2')).TrimEnd('\')+'\'
    $backupBase=[IO.Path]::GetFullPath($BackupRoot).TrimEnd('\')+'\'
    $slotBase=[IO.Path]::GetFullPath($saveDir).TrimEnd('\')+'\'
    Require (-not $backupBase.StartsWith($saveRoot,[StringComparison]::OrdinalIgnoreCase) -and -not $backupBase.StartsWith($slotBase,[StringComparison]::OrdinalIgnoreCase)) 'Backup must live outside the save slot and Steam Cloud save root.'
    $backup=Join-Path $BackupRoot ('{0:yyyyMMdd-HHmmssfff}-{1}' -f (Get-Date),([Guid]::NewGuid().ToString('N').Substring(0,8)))
    [void](New-Item -ItemType Directory -Path $backup -Force)
    $backupWorld=Join-Path $backup 'World.csav'
    # Copy the whole selected slot, including header and player files.
    Get-ChildItem -LiteralPath $saveDir -Force | ForEach-Object {
        Copy-Item -LiteralPath $_.FullName -Destination $backup -Recurse -Force
    }
    Require ((Hash-Bytes ([IO.File]::ReadAllBytes($backupWorld))) -eq $sourceHash) 'Backup validation failed. Original save untouched.'
    Say "Backup: $backup" Green

    $temp=Join-Path $saveDir ('World.pinesfix-{0}.tmp' -f [Guid]::NewGuid().ToString('N'))
    try {
        [IO.File]::WriteAllBytes($temp,$candidate)
        Require ((Hash-Bytes ([IO.File]::ReadAllBytes($temp))) -eq (Hash-Bytes $candidate)) 'Temporary write verification failed.'
        Assert-GameClosed
        Require ((Hash-Bytes ([IO.File]::ReadAllBytes($world))) -eq $sourceHash) 'Save changed before replacement. Stop and retry.'
        # Atomic replacement on the same volume; never write into the original in place.
        [IO.File]::Replace($temp,$world,[NullString]::Value)
        Require ((Hash-Bytes ([IO.File]::ReadAllBytes($world))) -eq (Hash-Bytes $candidate)) 'Final verification failed; restore the backup before playing.'
    } finally {
        if (Test-Path -LiteralPath $temp -PathType Leaf) { Remove-Item -LiteralPath $temp -Force -ErrorAction SilentlyContinue }
    }
    Say 'SUCCESS: trigger reset and verified. Other save data is unchanged.' Green
    Say 'Load the repaired slot without mods. Leave the Pine Hill Milk Molar stash area and re-enter.' Cyan
    Say 'If the quest completes, make a NEW manual save, quit the game, and then re-enable Steam Cloud.'
    Say 'If anything is wrong, close the game and restore the whole saved backup folder.' Yellow
} catch {
    Say ('STOPPED: '+$_.Exception.Message) Red
    if (Get-Variable -Name backup -Scope Script -ErrorAction SilentlyContinue) { Say 'A backup may exist: check the backup path printed above.' Yellow }
    $script:StatusCode=1
} finally {
    if ($script:ToolTemp -and (Test-Path -LiteralPath $script:ToolTemp)) {
        Remove-Item -LiteralPath $script:ToolTemp -Recurse -Force -ErrorAction SilentlyContinue
    }
}
if ($script:StatusCode -ne 0) { exit 1 }
