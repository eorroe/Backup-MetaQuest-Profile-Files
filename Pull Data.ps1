Add-Type -TypeDefinition @"
using System;
using System.Runtime.InteropServices;

public class ProcessPauser {
    [DllImport("ntdll.dll", PreserveSig = false)]
    public static extern void NtSuspendProcess(IntPtr processHandle);

    [DllImport("ntdll.dll", PreserveSig = false)]
    public static extern void NtResumeProcess(IntPtr processHandle);
}
"@

function Set-TreePauseState {
    param([int]$ParentPid, [bool]$Pause)
    $children = Get-CimInstance Win32_Process -Filter "ParentProcessId = $ParentPid" -ErrorAction SilentlyContinue
    foreach ($child in $children) {
        try {
            $p = [System.Diagnostics.Process]::GetProcessById($child.ProcessId)
            if ($Pause) { [ProcessPauser]::NtSuspendProcess($p.Handle) }
            else { [ProcessPauser]::NtResumeProcess($p.Handle) }
        } catch {}
    }
}

try {
    $Dest = if ($PSScriptRoot) { $PSScriptRoot } else { (Get-Location).Path }

    Write-Host "========================================" -ForegroundColor Cyan
    Write-Host "  Meta Quest 3 Profile Backup Utility" -ForegroundColor Cyan
    Write-Host "========================================" -ForegroundColor Cyan

    # Step 1: List users on the headset
    Write-Host "Fetching profiles from Quest 3..." -ForegroundColor Cyan
    $userRaw = adb shell pm list users 2>&1
    $userLines = @($userRaw | ForEach-Object { "$_".Trim() } | Where-Object { -not [string]::IsNullOrWhiteSpace($_) })

    Write-Host "`nDetected Profiles:" -ForegroundColor Green
    $detectedIds = @()
    foreach ($uLine in $userLines) {
        $uMatch = [regex]::Match($uLine, 'UserInfo\{(\d+):([^:}]+):')
        if ($uMatch.Success) {
            $uId   = $uMatch.Groups[1].Value
            $uName = $uMatch.Groups[2].Value
            $detectedIds += $uId
            Write-Host "  [ID: $uId]  $uName" -ForegroundColor White
        } else {
            Write-Host "  $uLine" -ForegroundColor DarkGray
        }
    }

    if ($detectedIds.Count -eq 0) {
        throw "No users detected. Make sure your Quest 3 is connected, unlocked, and USB debugging is allowed."
    }

    # Prompt for User ID (defaults to first non-0 user if available, otherwise 0)
    $defaultUser = ($detectedIds | Where-Object { $_ -ne "0" } | Select-Object -First 1)
    if (-not $defaultUser) { $defaultUser = "0" }

    Write-Host ""
    $inputUser = Read-Host "Enter User ID to back up (press Enter for default: $defaultUser)"
    $UserId    = if ([string]::IsNullOrWhiteSpace($inputUser)) { $defaultUser } else { $inputUser.Trim() }

    # Step 2: Prompt for directory and file type
    $inputFolder = Read-Host "Enter folder path (e.g. sdcard/emulated/X/Downloads) or press Enter for ALL files"
    $Folder      = $inputFolder.Trim()

    $inputType   = Read-Host "Enter file type(s) (e.g. mp4 or mp4, jpg) or press Enter / * for ALL"
    $FileType    = if ([string]::IsNullOrWhiteSpace($inputType)) { "*" } else { $inputType.Trim() }

    Write-Host "`nQuerying Quest 3 (User $UserId)..." -ForegroundColor Cyan

    # Include _size (in bytes) alongside _id, _data, and format
    $rawLines = adb shell content query --user $UserId --uri content://media/external/file --projection _id:_data:format:_size 2>&1
    $allLines = @($rawLines | ForEach-Object { "$_".Trim() } | Where-Object { -not [string]::IsNullOrWhiteSpace($_) })

    # Filter target folder locally in PowerShell
    if ([string]::IsNullOrWhiteSpace($Folder)) {
        $lines = $allLines
    } else {
        $lines = @($allLines | Where-Object { $_ -like "*$Folder*" })
    }

    # Normalize allowed extensions list if $FileType is not "*" or empty
    $filterAll = [string]::IsNullOrWhiteSpace($FileType) -or ($FileType -eq "*")
    $allowedExts = @()
    if (-not $filterAll) {
        $allowedExts = @(
            $FileType -split ',' |
            ForEach-Object { $_.Trim().ToLower() } |
            Where-Object { $_ -ne "" } |
            ForEach-Object { if ($_.StartsWith(".")) { $_ } else { ".$_" } }
        )
    }

    # Parse all rows into structured objects and apply file type filter
    $items = @()
    foreach ($line in $lines) {
        $idMatch     = [regex]::Match($line, '_id=(\d+)')
        $formatMatch = [regex]::Match($line, 'format=(\d+)')
        $sizeMatch   = [regex]::Match($line, '_size=(\d+)')
        $pathMatch   = [regex]::Match($line, '_data=.*?/(?:emulated|media)/\d+/(.+?)(?:,\s*(?:_id|format|_size)=\d+|$)')

        if ($idMatch.Success -and $pathMatch.Success) {
            $format  = if ($formatMatch.Success) { $formatMatch.Groups[1].Value } else { "" }
            $relPath = ($pathMatch.Groups[1].Value.Trim() -replace '/', '\')

            # Apply extension filter to files (skip empty folder entries when filtering specific types)
            if (-not $filterAll) {
                if ($format -eq "12289") { continue }
                $ext = [System.IO.Path]::GetExtension($relPath).ToLower()
                if ($allowedExts -notcontains $ext) { continue }
            }

            $items += [PSCustomObject]@{
                Id      = $idMatch.Groups[1].Value
                Format  = $format
                Size    = if ($sizeMatch.Success) { [int64]$sizeMatch.Groups[1].Value } else { [int64]0 }
                RelPath = $relPath
                Raw     = $line
            }
        }
    }

    # Sort largest to smallest
    $items = @($items | Sort-Object -Property Size -Descending)

    $totalItems  = $items.Count
    $totalSizeMB = [math]::Round(($items | Measure-Object -Property Size -Sum).Sum / 1MB, 2)
    $folderLabel = if ([string]::IsNullOrWhiteSpace($Folder)) { "All (*)" } else { $Folder }
    $typeLabel   = if ($filterAll) { "All (*)" } else { $allowedExts -join ", " }

    Write-Host "========================================"
    Write-Host "Selected User ID:       $UserId" -ForegroundColor Cyan
    Write-Host "Target folder:          $folderLabel" -ForegroundColor Cyan
    Write-Host "File type filter:       $typeLabel" -ForegroundColor Cyan
    Write-Host "Total matching entries: $totalItems ($totalSizeMB MB total)" -ForegroundColor Green
    Write-Host "Order:                  Largest -> Smallest" -ForegroundColor Cyan
    Write-Host "Destination folder:     $Dest"
    Write-Host "========================================"
    Read-Host "Press Enter to start downloading (or Ctrl+C to cancel)"

    # Clear any leftover keypresses from the input buffer
    while ([Console]::KeyAvailable) { [void][Console]::ReadKey($true) }

    $totalDownloaded = 0
    $totalSkipped    = 0
    $totalFolders    = 0
    $totalFailed     = 0
    $current         = 0

    foreach ($item in $items) {
        $current++
        $sizeMB  = [math]::Round($item.Size / 1MB, 2)
        $outPath = Join-Path $Dest $item.RelPath

        Write-Host "[$current/$totalItems] ($sizeMB MB) $($item.RelPath)"

        # Create real folders for directory entries (format=12289)
        if ($item.Format -eq "12289") {
            New-Item -ItemType Directory -Force -Path $outPath | Out-Null
            Write-Host "  -> FOLDER created" -ForegroundColor DarkCyan
            $totalFolders++
            continue
        }

        # Skip if file already exists locally with matching byte size (or non-empty if Quest reported 0)
        if (Test-Path $outPath -PathType Leaf) {
            $localSize = (Get-Item $outPath).Length
            if (($item.Size -gt 0 -and $localSize -eq $item.Size) -or ($item.Size -eq 0 -and $localSize -gt 0)) {
                Write-Host "  -> ALREADY EXISTS (Skipping)" -ForegroundColor DarkGray
                $totalSkipped++
                continue
            }
        }

        # Ensure parent directory exists
        $outDir = Split-Path $outPath -Parent
        if ((Test-Path $outDir) -and -not (Test-Path $outDir -PathType Container)) {
            Remove-Item $outDir -Force
        }
        New-Item -ItemType Directory -Force -Path $outDir | Out-Null

        # Launch download asynchronously so we can listen for Enter keypress to skip
        Write-Host "  -> Downloading [ID: $($item.Id)]... (Press Enter to skip)" -ForegroundColor Cyan
        $cmdArgs = "/c `"adb exec-out content read --user $UserId --uri content://media/external/file/$($item.Id) > `"`"$outPath`"`"`""
        $proc = Start-Process -FilePath "cmd.exe" -ArgumentList $cmdArgs -NoNewWindow -PassThru

        $userSkipped = $false
        $isPaused    = $false

        while (-not $proc.HasExited) {
            if ([Console]::KeyAvailable) {
                $key = [Console]::ReadKey($true)

                if ($key.Key -eq [ConsoleKey]::P) {
                    $isPaused = -not $isPaused
                    Set-TreePauseState -ParentPid $proc.Id -Pause $isPaused
                    if ($isPaused) {
                        $curMB = if (Test-Path $outPath) { [math]::Round((Get-Item $outPath).Length / 1MB, 2) } else { 0 }
                        Write-Host "     [PAUSED at $curMB MB] Press [P] to resume or [Enter] to skip..." -ForegroundColor Magenta
                    } else {
                        Write-Host "     [RESUMED] Downloading..." -ForegroundColor Cyan
                    }
                }
                elseif ($key.Key -eq [ConsoleKey]::Enter) {
                    $userSkipped = $true
                    if ($isPaused) { Set-TreePauseState -ParentPid $proc.Id -Pause $false }
                    Start-Process -FilePath "taskkill.exe" -ArgumentList "/PID $($proc.Id) /T /F" -NoNewWindow -Wait | Out-Null
                    break
                }
            }
            Start-Sleep -Milliseconds 100
        }

        if ($userSkipped) {
            Write-Host "     SKIPPED BY USER (Deleted partial file)" -ForegroundColor Yellow
            if (Test-Path $outPath) { Remove-Item $outPath -Force -ErrorAction SilentlyContinue }
            $totalSkipped++
            continue
        }

        # Verify non-empty file
        if ((Test-Path $outPath) -and ((Get-Item $outPath).Length -gt 0)) {
            $actualMB = [math]::Round((Get-Item $outPath).Length / 1MB, 2)
            Write-Host "     OK ($actualMB MB)" -ForegroundColor Green
            $totalDownloaded++
        } else {
            Write-Host "     FAILED (0 bytes written - access denied or empty)" -ForegroundColor Red
            if (Test-Path $outPath) { Remove-Item $outPath -Force }
            $totalFailed++
        }
    }

    Write-Host "========================================"
    Write-Host "Folders created:  $totalFolders" -ForegroundColor DarkCyan
    Write-Host "Files downloaded: $totalDownloaded" -ForegroundColor Green
    Write-Host "Files skipped:    $totalSkipped" -ForegroundColor DarkGray
    Write-Host "Files failed:     $totalFailed" -ForegroundColor Red
    Write-Host "========================================"
}
catch {
    Write-Host "ERROR: $_" -ForegroundColor Red }
finally {
    Read-Host "Press Enter to exit"
}
