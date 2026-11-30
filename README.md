# GitHub Repo Downloader

Resumable, file-by-file downloader for large public GitHub repositories on Windows, especially useful on unstable connections. Downloads a snapshot without Git history.

## Requirements

- Windows PowerShell 5.1 or later
- `curl.exe` (included with modern Windows)
- Internet access to GitHub API and raw.githubusercontent.com

No Git or Python installation is required.

## Quick start

Download [Download-GitHubRepo.ps1](Download-GitHubRepo.ps1) into your preferred working directory and open PowerShell there.

```powershell
powershell.exe -ExecutionPolicy Bypass -File .\Download-GitHubRepo.ps1
```

Enter a GitHub URL or owner/repo when prompted. Or specify it directly:

```powershell
powershell.exe -ExecutionPolicy Bypass -File .\Download-GitHubRepo.ps1 "https://github.com/WurthElektronik/Altium-Library/tree/main"
```

By default, files are downloaded to a repository-named subdirectory of the current working directory, not the script directory.

## Graphical interface (optional)

For a simple local HTML interface, install Python 3.9+ on Windows and download or clone the complete downloader repository. From its folder run:

```powershell
py -3 gui.py
```

Alternatively double-click `Start-GUI.cmd`. The browser opens a local page with repository URL, destination, branch, retry settings, refresh option, file progress and live log. The default destination is relative to the launch working directory. Keep the server running during downloads; press Ctrl+C in its terminal to stop, and restart with the same destination to resume. The server binds only to loopback, and uses a per-session token. Opening the HTML file alone does not start the downloader. Python is only required for this optional interface. GUI runtime testing on Windows is pending.

## Parameters

| Parameter | Description |
| --- | --- |
| Repository | GitHub URL or owner/repo; prompted if omitted |
| Branch | Branch or ref; defaults to the repository default branch on first run |
| Destination | Custom output directory |
| Retries | Attempts per file, 1–30; default 6 |
| Refresh | Resolve the latest snapshot of the selected branch |
| Token | Optional API token; defaults to GITHUB_TOKEN environment variable |

```powershell
.\Download-GitHubRepo.ps1 -Repository "WurthElektronik/Altium-Library" -Destination "D:\Libraries\Wurth" -Retries 15
```

## Resume and verification

Rerun the same command after an interruption. Keep the sibling directory `<destination>.download-state`: it holds the pinned commit manifest, partial downloads and failure log. Completed files are checked using Git blob SHA-1 and size. Partial files resume when the server supports range requests; otherwise they restart. Retries use backoff. Truncated recursive Git trees are enumerated directory by directory.

Use `-Refresh` to fetch a new snapshot. It does not remove obsolete local files. Existing files at matching paths may be replaced if their content differs, so use a dedicated download directory. Do not run concurrent downloads into the same destination.

## Troubleshooting

- API rate limit: wait for the limit to reset or set a GitHub API token in your session using a secure method. Never commit your token. The token is used for API requests only.
- Interrupted connection: rerun the original command.
- Failed files: inspect `failures.txt` in the sibling state directory. Exit code 1 indicates failures.
- Script execution policy: the quick-start command bypasses policy only for that PowerShell process; inspect downloaded scripts before running them.

## Limitations

Designed for public GitHub repositories, not private raw downloads. Git LFS objects, submodules and symlinks are not supported. Windows-incompatible paths, case collisions and long paths can cause failures. A snapshot is not a Git clone. Branch URLs should identify a branch, not a subdirectory. Windows runtime testing is pending.

## License

[MIT](LICENSE).
