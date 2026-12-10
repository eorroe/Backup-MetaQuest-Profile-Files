# Prerequisite

### 1. Developer Mode Needs To Be Pre Enabled
### 2. Profile User Needs To Be Unlocked


# How To Use
### 1. Select Profile To Download Files From
### 2. Select Target Folder To Download From
### 3. Select File Type To Download
### 4. Start Download

### Keys
#### Enter - Skip File
#### P - Pause / Resume

# Problem & Solution

**The core problem is backing up files from a secondary profile on a Meta Quest 3 when `adb pull` is blocked from accessing its storage, which is solved by querying that user's MediaStore database and streaming each file over ADB—no profile switching or unlocking required.**

---

### 1. The Problem: Why Backing Up Secondary Profiles Fails
* **No Direct Filesystem Access:** On a non-rooted Meta Quest 3, the `adb` service runs exclusively under the primary device owner's permissions (User `0`).
* **Storage Isolation:** Android sandboxes secondary profiles into separate storage directories (e.g., `/storage/emulated/10`). Any attempt to run `adb pull`, `ls`, or `cp` against a secondary profile's directory fails with `Permission denied` or `No such file or directory`.
* **Scripting & Database Hurdles:** While Android's `content` tool *can* query and stream files directly from a secondary user's MediaStore database over ADB, backing up an entire folder cleanly requires handling three technical quirks:
  1. **Windows Quote & Encoding Bugs:** PowerShell strips inner quotes from `adb` arguments (breaking `--where` filters) and corrupts binary files if redirected directly with `>` instead of `cmd /c` + `adb exec-out`.
  2. **Unpredictable Output Order:** `content query` returns columns (`_id`, `_data`, `format`) in arbitrary order and often uses `/storage/emulated/0/` internally even for secondary users.
  3. **Mixed Folders & Files:** The MediaStore `file` table lists directories (`format=12289`) alongside actual files, which creates empty 0-byte files that block real folders unless handled separately.

---

### 2. The Solution: Step-by-Step Backup Guide

#### Step A: List Usernames and Find the Target User ID
Connect your Meta Quest 3 to your PC via USB (with Developer Mode enabled) and run:

```bash
adb shell pm list users
```

* **Example Output:**
  ```text
  Users:
      UserInfo{0:Owner:c13} running
      UserInfo{10:PlayerTwo:410}
  ```
* Note the numeric ID before the secondary profile's name (e.g., **`10`**).

#### Step B: Run the PowerShell Backup Script
Save the script below as **`pull_quest.ps1`** inside the exact folder on your Windows PC where you want the backup saved, then run `powershell -ExecutionPolicy Bypass -File .\pull_quest.ps1`:

```powershell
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
    Write-Host "Folders created:  $totalFolders" -ForegroundC
```

### How Each Piece Solves the Backup Roadblocks

| Step / Component | What It Solves |
| :--- | :--- |
| **`pm list users`** | Identifies the secondary user's numeric ID (`10`) without needing to log into the profile. |
| **`content query --user 10`** | Bypasses filesystem permission blocks by reading the secondary profile's MediaStore database directly. |
| **PowerShell `-like` filter** | Filters folder paths locally on your PC so Windows doesn't strip quotes from ADB commands. |
| **`[regex]::Match()`** | Extracts `_id`, `_data`, and `format` regardless of column order or whether Android lists `/emulated/0/` or `/emulated/10/`. |
| **`format -eq "12289"`** | Distinguishes folder entries from files so directories are created locally instead of 0-byte files. |
| **`cmd /c "adb exec-out ..."`** | Streams raw binary bytes to disk without PowerShell's UTF-16 text corruption. |
