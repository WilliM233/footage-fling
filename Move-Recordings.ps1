#Requires -Version 5.1
<#
.SYNOPSIS
    footage-fling: Moves completed video recordings from a local drive to a NAS.

.DESCRIPTION
    Enumerates video files in the source directory, checks they are not actively
    being recorded (age + lock checks), copies them to the NAS via robocopy with
    restartable mode, verifies integrity via checksum, then deletes the local copy.

.NOTES
    Configuration is loaded from config.json (defaults/placeholders) merged with
    config.local.json (real paths, gitignored). Run Install-Task.ps1 to set up
    the Windows Scheduled Task, or use Fling-Now.bat to run manually.
#>

[CmdletBinding()]
param()

Set-StrictMode -Version Latest
$ErrorActionPreference = 'Stop'

#region ── Configuration ──────────────────────────────────────────────────────

function Load-Config {
    $configPath = Join-Path $PSScriptRoot 'config.json'
    $localPath  = Join-Path $PSScriptRoot 'config.local.json'

    if (-not (Test-Path $configPath)) {
        throw "config.json not found at $configPath"
    }

    $config = Get-Content $configPath -Raw | ConvertFrom-Json

    if (Test-Path $localPath) {
        $local = Get-Content $localPath -Raw | ConvertFrom-Json
        # Merge local overrides onto base config
        foreach ($prop in $local.PSObject.Properties) {
            $config | Add-Member -MemberType NoteProperty -Name $prop.Name -Value $prop.Value -Force
        }
    }

    return $config
}

#endregion

#region ── Logging ────────────────────────────────────────────────────────────

$script:logFile = $null

function Initialize-Logging {
    param([string]$LogDir)

    if (-not (Test-Path $LogDir)) {
        New-Item -ItemType Directory -Path $LogDir -Force | Out-Null
    }

    $date = Get-Date -Format 'yyyy-MM-dd'
    $script:logFile = Join-Path $LogDir "footage-fling-$date.log"
}

function Write-Log {
    param(
        [string]$Message,
        [ValidateSet('INFO','WARN','ERROR')]
        [string]$Level = 'INFO'
    )

    $timestamp = Get-Date -Format 'yyyy-MM-dd HH:mm:ss'
    $entry = "[$timestamp] [$Level] $Message"
    Add-Content -Path $script:logFile -Value $entry

    switch ($Level) {
        'ERROR' { Write-Warning $Message }
        'WARN'  { Write-Warning $Message }
        default { Write-Host $entry }
    }
}

function Remove-OldLogs {
    param([string]$LogDir, [int]$RetentionDays)

    $cutoff = (Get-Date).AddDays(-$RetentionDays)
    Get-ChildItem -Path $LogDir -Filter '*.log' |
        Where-Object { $_.LastWriteTime -lt $cutoff } |
        ForEach-Object {
            Write-Log "Purging old log: $($_.Name)"
            Remove-Item $_.FullName -Force
        }
}

#endregion

#region ── File Safety Checks ─────────────────────────────────────────────────

function Test-FileLocked {
    param([string]$Path)
    try {
        $stream = [System.IO.File]::Open(
            $Path,
            [System.IO.FileMode]::Open,
            [System.IO.FileAccess]::ReadWrite,
            [System.IO.FileShare]::None
        )
        $stream.Close()
        $stream.Dispose()
        return $false
    }
    catch {
        return $true
    }
}

function Get-EligibleFiles {
    param(
        [string]$SourcePath,
        [string[]]$FilePatterns,
        [int]$MinAgeMinutes
    )

    $cutoff = (Get-Date).AddMinutes(-$MinAgeMinutes)
    $eligible = @()

    foreach ($pattern in $FilePatterns) {
        $files = Get-ChildItem -Path $SourcePath -Filter $pattern -Recurse -File -ErrorAction SilentlyContinue

        foreach ($file in $files) {
            # Age check (cheap, runs first)
            if ($file.LastWriteTime -gt $cutoff) {
                Write-Log "SKIP (too recent, last write $($file.LastWriteTime)): $($file.FullName)" -Level WARN
                continue
            }

            # Lock check
            if (Test-FileLocked -Path $file.FullName) {
                Write-Log "SKIP (file locked, likely recording): $($file.FullName)" -Level WARN
                continue
            }

            $eligible += $file
        }
    }

    # Deduplicate in case multiple patterns match the same file
    $eligible = $eligible | Sort-Object FullName -Unique
    return $eligible
}

#endregion

#region ── Transfer & Verification ────────────────────────────────────────────

function Copy-WithRobocopy {
    param(
        [System.IO.FileInfo]$File,
        [string]$SourceRoot,
        [string]$DestRoot,
        [int]$Retries,
        [int]$WaitSeconds,
        [string]$RobocopyLogPath
    )

    $sourceDir = $File.DirectoryName
    $relativePath = $File.FullName.Substring($SourceRoot.TrimEnd('\').Length)
    $relativeDir = Split-Path $relativePath -Parent
    $destDir = Join-Path $DestRoot $relativeDir

    $robocopyArgs = @(
        $sourceDir
        $destDir
        $File.Name
        '/Z'
        '/J'
        "/R:$Retries"
        "/W:$WaitSeconds"
        '/NP'
        '/NDL'
        "/LOG+:$RobocopyLogPath"
    )

    Write-Log "Robocopy: robocopy `"$sourceDir`" `"$destDir`" `"$($File.Name)`" /Z /J /R:$Retries /W:$WaitSeconds /NP /NDL /LOG+:$RobocopyLogPath"

    $destFile = Join-Path $destDir $File.Name
    $totalBytes = $File.Length
    $totalGB = [math]::Round($totalBytes / 1GB, 2)
    $copyStart = Get-Date

    # Background timer that polls dest file size and updates progress bar
    $progressTimer = New-Object System.Timers.Timer
    $progressTimer.Interval = 2000
    $progressTimer.AutoReset = $true
    # Share state via synchronized hashtable (thread-safe)
    $progressState = [hashtable]::Synchronized(@{
        DestFile   = $destFile
        TotalBytes = $totalBytes
        TotalGB    = $totalGB
        FileName   = $File.Name
        StartTime  = $copyStart
    })
    $null = Register-ObjectEvent -InputObject $progressTimer -EventName Elapsed -Action {
        try {
            $s = $Event.MessageData
            if (Test-Path $s.DestFile) {
                $copied = (Get-Item $s.DestFile -ErrorAction SilentlyContinue).Length
                $copiedGB = [math]::Round($copied / 1GB, 2)
                $pct = [math]::Min(99, [math]::Floor(($copied / $s.TotalBytes) * 100))
                $elapsed = (Get-Date) - $s.StartTime
                if ($copied -gt 0 -and $elapsed.TotalSeconds -gt 2) {
                    $rate = $copied / $elapsed.TotalSeconds
                    $rateMB = [math]::Round($rate / 1MB, 1)
                    $remaining = ($s.TotalBytes - $copied) / $rate
                    $eta = [TimeSpan]::FromSeconds([math]::Max(0, $remaining))
                    $msg = "$copiedGB / $($s.TotalGB) GB  |  $rateMB MB/s  |  ~$($eta.ToString('mm\:ss')) left"
                } else {
                    $msg = "$copiedGB / $($s.TotalGB) GB  |  Starting..."
                }
                Write-Progress -Id 1 -ParentId 0 `
                    -Activity "Flinging: $($s.FileName)" `
                    -Status $msg -PercentComplete $pct
            }
        } catch { }
    } -MessageData $progressState
    $progressTimer.Start()

    # Run robocopy synchronously — splatting works perfectly in the same process
    & robocopy @robocopyArgs
    $exitCode = $LASTEXITCODE

    # Stop progress polling
    $progressTimer.Stop()
    $progressTimer.Dispose()
    Get-EventSubscriber | Where-Object SourceObject -eq $progressTimer |
        Unregister-Event -ErrorAction SilentlyContinue
    Write-Progress -Id 1 -ParentId 0 -Activity "Flinging: $($File.Name)" -Completed

    # Log transfer stats
    $elapsed = (Get-Date) - $copyStart
    $avgRate = [math]::Round(($totalBytes / 1MB) / [math]::Max(1, $elapsed.TotalSeconds), 1)
    Write-Log "  Transfer took $($elapsed.ToString('mm\:ss')) at ~$avgRate MB/s avg"

    # Robocopy exit codes: 0-7 = success/info, 8+ = errors
    if ($exitCode -ge 8) {
        Write-Log "Robocopy FAILED (exit $exitCode) for: $($File.FullName)" -Level ERROR
        return $false
    }

    Write-Log "Robocopy OK (exit $exitCode) for: $($File.Name)"
    return $true
}

function Get-FileChecksum {
    param(
        [string]$Path,
        [string]$Algorithm = 'MD5'
    )

    $hash = (Get-FileHash -Path $Path -Algorithm $Algorithm).Hash
    return $hash
}

#endregion

#region ── Destination Resolution ─────────────────────────────────────────────

function Resolve-Destination {
    param(
        [string]$MappedPath,
        [string]$UNCPath
    )

    if (Test-Path $MappedPath) {
        Write-Log "Destination reachable via mapped drive: $MappedPath"
        return $MappedPath
    }

    Write-Log "Mapped drive unavailable, trying UNC: $UNCPath" -Level WARN
    if (Test-Path $UNCPath) {
        Write-Log "Destination reachable via UNC: $UNCPath"
        return $UNCPath
    }

    return $null
}

#endregion

#region ── Main ───────────────────────────────────────────────────────────────

function Invoke-FootageFling {
    $startTime = Get-Date

    # Load config
    try {
        $config = Load-Config
    }
    catch {
        Write-Error "Failed to load configuration: $_"
        exit 1
    }

    # Initialize logging
    $logDir = Join-Path $PSScriptRoot 'logs'
    Initialize-Logging -LogDir $logDir

    Write-Log '══════════════════════════════════════════════════════════════'
    Write-Log 'footage-fling: Starting run'
    Write-Log '══════════════════════════════════════════════════════════════'

    # Purge old logs
    Remove-OldLogs -LogDir $logDir -RetentionDays $config.logRetentionDays

    # Preflight: source
    if (-not (Test-Path $config.sourcePath)) {
        Write-Log "Source path not found: $($config.sourcePath). Exiting." -Level ERROR
        exit 1
    }
    Write-Log "Source: $($config.sourcePath)"

    # Preflight: destination
    $destination = Resolve-Destination -MappedPath $config.destinationPath -UNCPath $config.destinationUNC
    if (-not $destination) {
        Write-Log "Destination unreachable (tried mapped drive and UNC). Exiting." -Level ERROR
        exit 1
    }

    # Find eligible files
    $eligible = @(Get-EligibleFiles `
        -SourcePath $config.sourcePath `
        -FilePatterns $config.filePatterns `
        -MinAgeMinutes $config.minAgeMinutes)

    if ($eligible.Count -eq 0) {
        Write-Log 'No eligible files found. Nothing to fling!'
        Write-Log "Run complete in $((Get-Date) - $startTime)"
        exit 0
    }

    Write-Log "Found $($eligible.Count) eligible file(s) to fling"

    # Pre-compute checksums if verification enabled
    $checksums = @{}
    if ($config.verifyChecksum) {
        Write-Log "Computing source checksums ($($config.checksumAlgorithm))..."
        foreach ($file in $eligible) {
            $relativePath = $file.FullName.Substring($config.sourcePath.TrimEnd('\').Length)
            Write-Log "  Hashing: $($file.Name) ($([math]::Round($file.Length / 1MB, 1)) MB)"
            $checksums[$relativePath] = Get-FileChecksum -Path $file.FullName -Algorithm $config.checksumAlgorithm
        }
    }

    # Transfer
    $robocopyLog = Join-Path $logDir "robocopy-$(Get-Date -Format 'yyyy-MM-dd').log"
    $moved = 0
    $failed = 0
    $totalBytes = [long]0
    $fileIndex = 0

    foreach ($file in $eligible) {
        $fileIndex++
        $relativePath = $file.FullName.Substring($config.sourcePath.TrimEnd('\').Length)
        $fileSize = $file.Length
        $fileSizeGB = [math]::Round($fileSize / 1GB, 2)

        Write-Log "[$fileIndex/$($eligible.Count)] Flinging: $($file.Name) ($fileSizeGB GB)"
        Write-Progress -Id 0 `
            -Activity "footage-fling [$fileIndex/$($eligible.Count)]" `
            -Status "$($file.Name) ($fileSizeGB GB)" `
            -PercentComplete ([math]::Floor(($fileIndex - 1) / $eligible.Count * 100))

        $copyOk = Copy-WithRobocopy `
            -File $file `
            -SourceRoot $config.sourcePath `
            -DestRoot $destination `
            -Retries $config.robocopyRetries `
            -WaitSeconds $config.robocopyWaitSeconds `
            -RobocopyLogPath $robocopyLog

        if (-not $copyOk) {
            $failed++
            continue
        }

        # Verify & delete
        if ($config.verifyChecksum) {
            $relativeDir = Split-Path $relativePath -Parent
            $destFile = Join-Path $destination (Join-Path $relativeDir $file.Name)

            Write-Log "  Verifying checksum of destination copy..."
            $destHash = Get-FileChecksum -Path $destFile -Algorithm $config.checksumAlgorithm

            if ($destHash -ne $checksums[$relativePath]) {
                Write-Log "CHECKSUM MISMATCH for $($file.Name)! Source kept. Dest: $destHash, Expected: $($checksums[$relativePath])" -Level ERROR
                $failed++
                continue
            }

            Write-Log "  Checksum verified. Deleting local copy."
            Remove-Item -Path $file.FullName -Force
        }
        else {
            # Without checksum, robocopy already copied. Delete source manually
            # (we don't use /MOV so we control deletion)
            Remove-Item -Path $file.FullName -Force
            Write-Log "  Deleted local copy (checksum verification disabled)."
        }

        $moved++
        $totalBytes += $fileSize
    }

    Write-Progress -Id 0 -Activity 'footage-fling' -Completed

    # Clean up empty directories in source
    Get-ChildItem -Path $config.sourcePath -Directory -Recurse |
        Sort-Object { $_.FullName.Length } -Descending |
        Where-Object { (Get-ChildItem $_.FullName -Recurse -File).Count -eq 0 } |
        ForEach-Object {
            Write-Log "Removing empty directory: $($_.FullName)"
            Remove-Item $_.FullName -Force -Recurse
        }

    # Summary
    $elapsed = (Get-Date) - $startTime
    Write-Log '──────────────────────────────────────────────────────────────'
    Write-Log "Run complete in $($elapsed.ToString('hh\:mm\:ss'))"
    Write-Log "  Flung:   $moved file(s) ($([math]::Round($totalBytes / 1GB, 2)) GB)"
    Write-Log "  Skipped: $($eligible.Count - $moved - $failed) file(s) (in-progress)"
    Write-Log "  Failed:  $failed file(s)"
    Write-Log '──────────────────────────────────────────────────────────────'

    if ($failed -gt 0) {
        exit 1
    }
    exit 0
}

# Run
Invoke-FootageFling

#endregion
