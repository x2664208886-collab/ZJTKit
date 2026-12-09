# publish.ps1 - publish ZJTKit to GitHub via REST API and fetch build artifacts
# Usage:  .\scripts\publish.ps1 -Owner <user> -Repo ZJTKit -Tag v1.1.0 -Token <PAT>
param(
    [string]$Owner = "",
    [string]$Repo  = "ZJTKit",
    [string]$Tag   = "v1.1.0",
    [string]$Token = $env:GH_TOKEN,
    [int]$TimeoutMin = 40
)
$ErrorActionPreference = "Stop"
$root = Split-Path $PSScriptRoot -Parent
Set-Location $root
if (-not $Token) { throw "missing token: pass -Token or set GH_TOKEN" }

$script:Headers = @{
    Authorization          = "Bearer $Token"
    "User-Agent"           = "ZJTKit"
    Accept                 = "application/vnd.github+json"
    "X-GitHub-Api-Version" = "2022-11-28"
}

function Api([string]$method, [string]$path, $body) {
    $p = @{
        Uri        = "https://api.github.com$path"
        Method     = $method
        Headers    = $script:Headers
        TimeoutSec = 60
    }
    if ($null -ne $body) {
        $p.Body = ($body | ConvertTo-Json -Depth 10 -Compress)
        $p.ContentType = "application/json"
    }
    return Invoke-RestMethod @p
}

$me = Api GET '/user' $null
if (-not $Owner) { $Owner = $me.login }
Write-Host "account: $Owner" -ForegroundColor Cyan

# 1) repo
$exists = $true
try { $null = Api GET "/repos/$Owner/$Repo" $null } catch { $exists = $false }
if (-not $exists) {
    Write-Host "creating repo $Owner/$Repo"
    $null = Api POST '/user/repos' @{ name = $Repo; private = $false; auto_init = $true; description = 'ZJTKit local gate dylib' }
    Start-Sleep -Seconds 3
}

# 2) parent commit
$branch = 'main'
try { $ref = Api GET "/repos/$Owner/$Repo/git/ref/heads/main" $null }
catch {
    $branch = 'master'
    $ref = Api GET "/repos/$Owner/$Repo/git/ref/heads/master" $null
}
$parentSha = $ref.object.sha
$parent = Api GET "/repos/$Owner/$Repo/git/commits/$parentSha" $null
Write-Host "parent: $($parentSha.Substring(0,8)) on $branch"

# 3) blobs
$skip = @('[\\/]\.git[\\/]', '[\\/]build[\\/]', '[\\/]dist[\\/]', '[\\/]\.theos[\\/]', '[\\/]packages[\\/]', '\.DS_Store$')
$files = Get-ChildItem -Recurse -File | Where-Object {
    $rel = $_.FullName.Substring($root.Length + 1)
    -not ($skip | Where-Object { $rel -match $_ })
}
Write-Host "uploading $($files.Count) files"

$entries = @()
foreach ($f in $files) {
    $rel = $f.FullName.Substring($root.Length + 1).Replace('\', '/')
    $b64 = [Convert]::ToBase64String([IO.File]::ReadAllBytes($f.FullName))
    $blob = Api POST "/repos/$Owner/$Repo/git/blobs" @{ content = $b64; encoding = 'base64' }
    $entries += @{ path = $rel; mode = '100644'; type = 'blob'; sha = $blob.sha }
    Write-Host "  + $rel"
}

# 4) tree
$tree = Api POST "/repos/$Owner/$Repo/git/trees" @{ base_tree = $parent.tree.sha; tree = $entries }
Write-Host "tree: $($tree.sha.Substring(0,8))"

# 5) commit + ref
$commit = Api POST "/repos/$Owner/$Repo/git/commits" @{
    message = "ZJTKit $Tag"
    tree    = $tree.sha
    parents = @($parentSha)
}
$null = Api PATCH "/repos/$Owner/$Repo/git/refs/heads/$branch" @{ sha = $commit.sha; force = $true }
Write-Host "commit: $($commit.sha)" -ForegroundColor Green
Write-Host "repo:   https://github.com/$Owner/$Repo"

# 6) wait for run
Write-Host "waiting for Actions ..."
$run = $null
for ($i = 0; $i -lt 30; $i++) {
    Start-Sleep -Seconds 6
    $runs = Api GET "/repos/$Owner/$Repo/actions/runs?per_page=10" $null
    $run = $runs.workflow_runs | Where-Object { $_.head_sha -eq $commit.sha } | Select-Object -First 1
    if (-not $run) { $run = $runs.workflow_runs | Select-Object -First 1 }
    if ($run) { break }
}
if (-not $run) { Write-Host "no run found: https://github.com/$Owner/$Repo/actions" -ForegroundColor Yellow; exit 2 }
Write-Host "run #$($run.run_number): $($run.html_url)"

# 7) poll
$deadline = (Get-Date).AddMinutes($TimeoutMin)
while ($run.status -ne 'completed' -and (Get-Date) -lt $deadline) {
    Start-Sleep -Seconds 15
    $run = Api GET "/repos/$Owner/$Repo/actions/runs/$($run.id)" $null
    Write-Host "  $($run.status) / $($run.conclusion)"
}
if ($run.status -ne 'completed') { Write-Host "timeout" -ForegroundColor Yellow; exit 3 }

if ($run.conclusion -ne 'success') {
    Write-Host "BUILD $($run.conclusion): $($run.html_url)" -ForegroundColor Red
    $jobs = Api GET "/repos/$Owner/$Repo/actions/runs/$($run.id)/jobs" $null
    foreach ($j in $jobs.jobs) {
        Write-Host "  job [$($j.conclusion)] $($j.name)" -ForegroundColor Yellow
        foreach ($s in $j.steps) {
            if ($s.conclusion -eq 'failure') { Write-Host "      FAILED: $($s.name)" -ForegroundColor Red }
        }
    }
}

# 8) artifacts
New-Item -ItemType Directory -Force dist | Out-Null
$arts = Api GET "/repos/$Owner/$Repo/actions/runs/$($run.id)/artifacts" $null
if (-not $arts.artifacts) { Write-Host "no artifacts" -ForegroundColor Yellow; exit 4 }
foreach ($a in $arts.artifacts) {
    $out = "dist/$($a.name).zip"
    & curl.exe -sL -H "Authorization: Bearer $Token" -o $out $a.archive_download_url
    if (Test-Path $out) {
        $tmp = "dist/_$($a.name)"
        Expand-Archive -Path $out -DestinationPath $tmp -Force
        Get-ChildItem -Recurse -File $tmp | Copy-Item -Destination dist -Force
        Remove-Item -Recurse -Force $tmp, $out
        Write-Host "fetched $($a.name)" -ForegroundColor Green
    }
}
Write-Host "`nartifacts:" -ForegroundColor Cyan
Get-ChildItem dist -File | Format-Table Name, Length -AutoSize
