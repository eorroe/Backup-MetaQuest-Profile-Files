try {
    $UserId = "10"                  # Replace with the User ID from 'pm list users'
    $Folder = ""   # Target subfolder (or "" to back up everything indexed)
    $Dest = if ($PSScriptRoot) { $PSScriptRoot } else { (Get-Location).Path }

    Write-Host "Querying Quest 3 (User $UserId)..." -ForegroundColor Cyan

    # Query MediaStore ID, internal path, and MTP format (12289 = Directory)
    $rawLines = adb shell content query --user $UserId --uri content://media/external/file --projection _id:_data:format 2>&1
    $allLines = @($rawLines | ForEach-Object { "$_".Trim() } | Where-Object { -not [string]::IsNullOrWhiteSpace($_) })

    # Filter target folder locally in PowerShell to avoid ADB quote-stripping bugs
    if ([string]::IsNullOrWhiteSpace($Folder)) {
        $lines = $allLines
    } else {
        $lines = @($allLines | Where-Object { $_ -like "*$Folder*" })
    }

    $totalLines = $lines.Count
    Write-Host "========================================"
    Write-Host "Total matching entries: $totalLines" -ForegroundColor Green
    Write-Host "Destination folder:     $Dest"
    Write-Host "========================================"
    Read-Host "Press Enter to start downloading (or Ctrl+C to cancel)"

    $totalDownloaded = 0
    $totalSkipped = 0
    $totalFolders = 0
    $totalFailed = 0
    $current = 0

    foreach ($line in $lines) {
        $current++
        Write-Host "[$current/$totalLines] RAW: $line"

        # Parse fields independently regardless of column order
        $idMatch = [regex]::Match($line, '_id=(\d+)')
        $formatMatch = [regex]::Match($line, 'format=(\d+)')
        $pathMatch = [regex]::Match($line, '_data=.*?/(?:emulated|media)/\d+/(.+?)(?:,\s*(?:_id|format)=\d+|$)')

        if (-not ($idMatch.Success -and $pathMatch.Success)) {
            Write-Host "  -> SKIPPED (Could not parse ID or path)" -ForegroundColor Yellow
            continue
        }

        $id = $idMatch.Groups[1].Value
        $format = if ($formatMatch.Success) { $formatMatch.Groups[1].Value } else { "" }
        $relPath = $pathMatch.Groups[1].Value.Trim() -replace '/', '\'
        $outPath = Join-Path $Dest $relPath

        # Create real folders for directory entries (format=12289)
        if ($format -eq "12289") {
            New-Item -ItemType Directory -Force -Path $outPath | Out-Null
            Write-Host "  -> FOLDER created: $relPath" -ForegroundColor DarkCyan
            $totalFolders++
            continue
        }

        # Skip if file already exists locally and is non-empty
        if ((Test-Path $outPath -PathType Leaf) -and ((Get-Item $outPath).Length -gt 0)) {
            Write-Host "  -> ALREADY EXISTS (Skipping): $relPath" -ForegroundColor DarkGray
            $totalSkipped++
            continue
        }

        # Ensure parent directory exists
        $outDir = Split-Path $outPath -Parent
        if ((Test-Path $outDir) -and -not (Test-Path $outDir -PathType Container)) {
            Remove-Item $outDir -Force
        }
        New-Item -ItemType Directory -Force -Path $outDir | Out-Null

        # Stream binary-safe file contents via cmd /c and adb exec-out
        Write-Host "  -> Downloading [ID: $id] to $relPath" -ForegroundColor Cyan
        cmd /c "adb exec-out content read --user $UserId --uri content://media/external/file/$id > `"$outPath`""

        # Verify non-empty file
        if ((Test-Path $outPath) -and ((Get-Item $outPath).Length -gt 0)) {
            $sizeMB = [math]::Round((Get-Item $outPath).Length / 1MB, 2)
            Write-Host "     OK ($sizeMB MB)" -ForegroundColor Green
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
    Write-Host "ERROR: $_" -ForegroundColor Red
}
finally {
    Read-Host "Press Enter to exit"
}