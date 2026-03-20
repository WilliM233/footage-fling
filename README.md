# footage-fling

Automatically flings your completed video recordings from a local drive to a NAS. Built for creators who burn through local storage with 4K recording sessions and need files moved safely without babysitting the process.

## Features

- **Robocopy-powered** — restartable transfers (`/Z`) and unbuffered I/O (`/J`) for large files over the network
- **Checksum verification** — MD5 hash comparison before deleting local copies (configurable)
- **Recording-safe** — skips files still being written using age threshold + file lock detection
- **Idle-triggered** — runs automatically when your PC has been idle for 10+ minutes
- **Manual trigger** — `Fling-Now.bat` for on-demand runs, pin it to your desktop or taskbar
- **Resumable** — network drops mid-transfer? Robocopy picks up where it left off
- **No secrets in repo** — real paths live in `config.local.json` (gitignored)

## Quick Start

1. **Clone the repo**
   ```
   git clone https://github.com/WilliM233/footage-fling.git
   ```

2. **Edit `config.json`** with your default settings (file patterns, age threshold, etc.)

3. **Install the scheduled task** (run as Administrator)
   ```powershell
   .\Install-Task.ps1
   ```
   This will prompt you to create `config.local.json` with your real source/destination paths.

4. **Done.** The task runs when your PC goes idle. Use `Fling-Now.bat` any time to trigger manually.

## Configuration

Settings are loaded from `config.json`, then merged with `config.local.json` (overrides). Only `config.local.json` should contain your real paths.

| Setting | Default | Description |
|---------|---------|-------------|
| `sourcePath` | `C:\Recordings` | Where recordings land locally |
| `destinationPath` | `D:\NAS\Recordings` | NAS mapped drive path |
| `destinationUNC` | `\\NAS-SERVER\share\Recordings` | UNC fallback if mapped drive is unavailable |
| `filePatterns` | `*.mp4, *.mkv, *.avi, *.mov, *.ts` | Video file extensions to match |
| `minAgeMinutes` | `10` | Ignore files modified less than N minutes ago |
| `robocopyRetries` | `5` | Retry count on failed copies |
| `robocopyWaitSeconds` | `30` | Wait between retries |
| `verifyChecksum` | `true` | MD5 verify before deleting source |
| `checksumAlgorithm` | `MD5` | Hash algorithm for verification |
| `logRetentionDays` | `90` | Auto-purge logs older than this |
| `preserveFolderStructure` | `true` | Mirror subdirectory layout on destination |

## Files

| File | Purpose |
|------|---------|
| `Move-Recordings.ps1` | Main script — find, copy, verify, delete |
| `config.json` | Default settings (safe to commit) |
| `config.local.json` | Your real paths (gitignored) |
| `Install-Task.ps1` | Create the Windows scheduled task (run as admin) |
| `Uninstall-Task.ps1` | Remove the scheduled task |
| `Fling-Now.bat` | Manual trigger — pin to desktop/taskbar |

## Logs

Logs are written to the `logs/` folder (gitignored):

- `footage-fling-YYYY-MM-DD.log` — what was found, skipped, moved, and why
- `robocopy-YYYY-MM-DD.log` — robocopy's native transfer output

## How It Decides What to Move

A file must pass **both** checks:

1. **Age check** — `LastWriteTime` must be older than `minAgeMinutes` (default 10 min)
2. **Lock check** — file must not be exclusively locked by recording software

If either check fails, the file is skipped and retried on the next run.

## License

[MIT](LICENSE)
