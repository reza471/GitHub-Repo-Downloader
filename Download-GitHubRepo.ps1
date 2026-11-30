# Requires Windows PowerShell 5.1+ and curl.exe (included in modern Windows).
[CmdletBinding()]
param(
    [Parameter(Position=0)][string]$Repository,
    [string]$Branch,
    [string]$Destination,
    [ValidateRange(1,30)][int]$Retries = 6,
    [switch]$Refresh,
    [string]$Token = $env:GITHUB_TOKEN
)
$ErrorActionPreference = 'Stop'
$ProgressPreference = 'SilentlyContinue'
if (!$Repository) { $Repository = Read-Host 'GitHub repository URL or owner/repo' }
$Repository = $Repository.Trim().TrimEnd('/')
if ($Repository -match '^https?://github\.com/([^/]+)/([^/]+)(?:/tree/(.+))?$') {
    $owner = $Matches[1]; $name = $Matches[2] -replace '\.git$',''
    if (!$Branch -and $Matches[3]) { $Branch = [Uri]::UnescapeDataString($Matches[3]) }
} elseif ($Repository -match '^([\w.-]+)/([\w.-]+)$') {
    $owner = $Matches[1]; $name = $Matches[2] -replace '\.git$',''
} else { throw 'Use https://github.com/OWNER/REPO or OWNER/REPO (optionally /tree/BRANCH).' }
if ($owner -notmatch '^[\w-]+$' -or $name -notmatch '^[\w.-]+$' -or $name -in '.', '..') { throw 'Invalid repository name.' }
$repo = "$owner/$name"
if (!$Destination) { $Destination = Join-Path (Get-Location).Path $name }
$Destination = $ExecutionContext.SessionState.Path.GetUnresolvedProviderPathFromPSPath($Destination)
$state = "$Destination.download-state"
if (!(Get-Command curl.exe -ErrorAction SilentlyContinue)) { throw 'curl.exe not found. Install curl or use a current Windows version.' }
[Net.ServicePointManager]::SecurityProtocol = [Net.ServicePointManager]::SecurityProtocol -bor [Net.SecurityProtocolType]::Tls12
$headers = @{ 'User-Agent'='Resumable-GitHub-Downloader'; 'Accept'='application/vnd.github+json' }
if ($Token) { $headers.Authorization = "Bearer $Token" }
function Get-Api([string]$url) {
    for ($i=1; $i -le $Retries; $i++) {
        try { return Invoke-RestMethod -Uri $url -Headers $headers -TimeoutSec 120 }
        catch {
            $response = $_.Exception.Response
            if ($response -and [int]$response.StatusCode -in 401,404) { throw }
            if ($response -and [int]$response.StatusCode -in 403,429) { throw 'GitHub denied the request or API rate limit reached. Retry later or set GITHUB_TOKEN.' }
            if ($i -eq $Retries) { throw }
            Start-Sleep -Seconds ([Math]::Min(60,5*$i))
        }
    }
}
function Get-GitHash([string]$path) {
    $s = [IO.File]::OpenRead($path); $h = [Security.Cryptography.SHA1]::Create()
    try {
        $p = [Text.Encoding]::ASCII.GetBytes("blob $($s.Length)`0")
        [void]$h.TransformBlock($p,0,$p.Length,$p,0)
        $b = New-Object byte[] 1048576
        while (($n=$s.Read($b,0,$b.Length)) -gt 0) { [void]$h.TransformBlock($b,0,$n,$b,0) }
        [void]$h.TransformFinalBlock($b,0,0)
        return ([BitConverter]::ToString($h.Hash)).Replace('-','').ToLowerInvariant()
    } finally { $s.Dispose(); $h.Dispose() }
}
function Test-Blob($path,$f) {
    return ((Test-Path -LiteralPath $path -PathType Leaf) -and (Get-Item -LiteralPath $path).Length -eq $f.size -and (Get-GitHash $path) -eq $f.sha)
}
function Get-Tree([string]$sha,[string]$prefix) {
    $tree = Get-Api "https://api.github.com/repos/$repo/git/trees/$sha"
    if ($tree.truncated) { throw "Non-recursive tree truncated: $prefix" }
    foreach ($e in $tree.tree) {
        $p = "$prefix$($e.path)"
        if ($e.type -eq 'tree') { Get-Tree $e.sha "$p/" }
        else { [pscustomobject]@{path=$p;sha=$e.sha;size=$e.size;type=$e.type;mode=$e.mode} }
    }
}
function Get-SafePath([string]$root,[string]$relative) {
    foreach ($segment in ($relative -split '/')) {
        if (!$segment -or $segment -in '.', '..' -or $segment -match '[\\<>:"|?*\x00-\x1f]' -or $segment -match '[ .]$' -or $segment -match '^(CON|PRN|AUX|NUL|COM[1-9]|LPT[1-9])(\.|$)') { throw "Windows-incompatible path: $relative" }
    }
    $p = $root
    foreach ($segment in ($relative -split '/')) {
        $p = Join-Path $p $segment
        if (Test-Path -LiteralPath $p) {
            if ((Get-Item -LiteralPath $p -Force).Attributes -band [IO.FileAttributes]::ReparsePoint) { throw "Refusing to follow reparse point: $p" }
        }
    }
    return $p
}
New-Item -ItemType Directory -Force -Path $Destination,$state | Out-Null
foreach ($root in @($Destination,$state)) { if ((Get-Item -LiteralPath $root -Force).Attributes -band [IO.FileAttributes]::ReparsePoint) { throw "Refusing reparse point: $root" } }
$manifest = Join-Path $state 'manifest.json'
if (Test-Path -LiteralPath $manifest) {
    $m = Get-Content -LiteralPath $manifest -Raw | ConvertFrom-Json
    if ($m.repo -ne $repo -or ($Branch -and $Branch -cne $m.branch)) { throw 'Destination belongs to another repository or branch. Choose a new destination.' }
    if (!$Branch) { $Branch=$m.branch }
}
if (!(Test-Path -LiteralPath $manifest) -or $Refresh) {
    if (!$Branch) { $Branch=(Get-Api "https://api.github.com/repos/$repo").default_branch }
    $ref=[Uri]::EscapeDataString($Branch)
    $commit=Get-Api "https://api.github.com/repos/$repo/commits/$ref"
    $sha=$commit.commit.tree.sha
    $tree=Get-Api "https://api.github.com/repos/$repo/git/trees/${sha}?recursive=1"
    if ($tree.truncated) { Write-Host 'Large tree: enumerating subdirectories...'; $entries=@(Get-Tree $sha '') }
    else { $entries=@($tree.tree | Where-Object {$_.type -ne 'tree'}) }
    $m=[pscustomobject]@{repo=$repo;branch=$Branch;commit=$commit.sha;files=$entries}
    $m | ConvertTo-Json -Depth 8 | Set-Content -LiteralPath "$manifest.tmp" -Encoding UTF8
    Move-Item -LiteralPath "$manifest.tmp" -Destination $manifest -Force
}
$files=@($m.files); $total=$files.Count; $done=0; $failed=0; $ok=0
$log=Join-Path $state 'failures.txt'
Set-Content -LiteralPath $log -Value '' -Encoding UTF8
$seen=New-Object 'System.Collections.Generic.HashSet[string]' ([StringComparer]::OrdinalIgnoreCase)
$parts=Join-Path $state 'parts'; New-Item -ItemType Directory -Force -Path $parts | Out-Null
Write-Host "Repository: $repo | Branch: $($m.branch) | Commit: $($m.commit) | Files: $total"
Write-Host "Destination: $Destination"
foreach ($f in $files) {
    $done++
    try {
        if (!$seen.Add($f.path)) { throw 'Case-insensitive Windows filename collision' }
        if ($f.type -ne 'blob' -or $f.mode -eq '120000') { throw 'Submodule or symbolic link is not supported' }
        $target=Get-SafePath $Destination $f.path
        if (Test-Blob $target $f) { $ok++; Write-Host "[$done/$total] Verified: $($f.path)"; continue }
        New-Item -ItemType Directory -Force -Path ([IO.Path]::GetDirectoryName($target)) | Out-Null
        $part=Get-SafePath $parts "$($f.sha).part"
        $encoded=(($f.path -split '/') | ForEach-Object {[Uri]::EscapeDataString($_)}) -join '/'
        $url="https://raw.githubusercontent.com/$repo/$($m.commit)/$encoded"
        $success=$false
        for ($i=1;$i -le $Retries;$i++) {
            try {
                if ((Test-Path -LiteralPath $part) -and (Get-Item -LiteralPath $part).Length -gt $f.size) { Remove-Item -LiteralPath $part -Force }
                if ($f.size -eq 0 -and !(Test-Path -LiteralPath $part)) { [IO.File]::WriteAllBytes($part,[byte[]]@()) }
                if (!(Test-Path -LiteralPath $part) -or (Get-Item -LiteralPath $part).Length -ne $f.size) {
                    & curl.exe --fail --location --silent --show-error --connect-timeout 20 --speed-limit 1024 --speed-time 60 --continue-at - --output $part $url
                    $code=$LASTEXITCODE
                    if ($code -ne 0) { if ($code -in 33,36) { Remove-Item -LiteralPath $part -Force -ErrorAction SilentlyContinue }; throw "curl exit $code" }
                }
                if (!(Test-Blob $part $f)) { Remove-Item -LiteralPath $part -Force; throw 'Blob checksum/size mismatch (possibly Git LFS)' }
                Move-Item -LiteralPath $part -Destination $target -Force
                $success=$true; $ok++; Write-Host "[$done/$total] Downloaded: $($f.path)"; break
            } catch { Write-Warning "Attempt ${i}: $($f.path): $_"; if ($i -lt $Retries) { Start-Sleep -Seconds ([Math]::Min(60,5*$i)) } }
        }
        if (!$success) { throw 'Retries exhausted' }
    } catch { $failed++; Add-Content -LiteralPath $log -Value "$($f.path) : $_"; Write-Warning "FAILED: $($f.path): $_" }
}
Write-Host "Finished: $ok/$total verified; $failed failed. Destination: $Destination"
if ($failed) { Write-Host "Run again to retry. Failure log: $log"; exit 1 }
