# Collect the exact previously verified MSYS2 source-only archives locally.
# PowerShell 5.1+; does NOT execute recipes, install software or publish anything.
[CmdletBinding()]
param(
    [ValidateSet('Plan','Collect','Verify')][string]$Mode = 'Plan',
    [string]$Destination = (Join-Path $env:USERPROFILE 'wsjtz-rc2-source-cache'),
    [string]$LockPath = (Join-Path $PSScriptRoot 'verified-source-lock.tsv')
)
Set-StrictMode -Version Latest
$ErrorActionPreference = 'Stop'
$Origin = 'https://mirror.msys2.org/mingw/sources/'
$Fallback = 'https://repo.msys2.org/mingw/sources/'
$Target = [IO.Path]::GetFullPath($Destination)
$Lock = [IO.Path]::GetFullPath($LockPath)

function Assert([bool]$Condition, [string]$Message) {
    if (-not $Condition) { throw $Message }
}
function Get-SHA256([string]$Path) {
    (Get-FileHash -LiteralPath $Path -Algorithm SHA256).Hash.ToLowerInvariant()
}
Assert (Test-Path -LiteralPath $Lock -PathType Leaf) 'Verified source lock not found.'
# This is the exact lock consumed by successful source collection run 52010549058.
$expectedLockHash = '8c597b1015f9c49fd4e1b4a7784af971180cee035e007803381365002d9097cb'
$actualLockHash = Get-SHA256 $Lock
if ($actualLockHash -ne $expectedLockHash) {
    # Git for Windows may check the text file out with CRLF endings.
    # Accept only this normalization if it reproduces the exact canonical LF hash.
    $utf8 = [System.Text.UTF8Encoding]::new($false,$true)
    $raw = [IO.File]::ReadAllBytes($Lock)
    $canonical = $utf8.GetBytes($utf8.GetString($raw).Replace("`r`n","`n"))
    $h = [Security.Cryptography.SHA256]::Create()
    try { $actualLockHash = ([BitConverter]::ToString($h.ComputeHash($canonical))).Replace('-','').ToLowerInvariant() }
    finally { $h.Dispose() }
    Assert ($actualLockHash -eq $expectedLockHash) 'Source lock SHA256 differs from reviewed file.'
    Write-Host 'Verified canonical LF lock after Windows CRLF-only normalization.'
}
$rows = @(Import-Csv -LiteralPath $Lock -Delimiter "`t")
Assert ($rows.Count -eq 38) 'Expected 38 reviewed dependency package records.'
Assert (@($rows.Package | Sort-Object -Unique).Count -eq 38) 'Duplicate package identity.'
foreach ($r in $rows) {
    Assert ($r.Status -ceq 'PACKAGE_AND_RECIPE_VERIFIED') 'Unverified package source record.'
    Assert ($r.SourceOnlySHA256 -cmatch '^[a-f0-9]{64}$') 'Invalid source digest.'
    Assert ($r.IncludedRecipeSHA256 -ceq $r.BuildInfoRecipeSHA256 -and $r.IncludedRecipeSHA256 -cmatch '^[a-f0-9]{64}$') 'Recipe digest mismatch.'
    Assert ($r.PackageBase -cmatch '^[A-Za-z0-9_.+~:-]+$') 'Invalid package base.'
    Assert ($r.SourceOnlyURL.StartsWith($Origin,[StringComparison]::Ordinal)) 'Unapproved URL.'
}
$groups = @($rows | Group-Object -Property PackageBase,Version)
Assert ($groups.Count -eq 32) 'Expected 32 unique source bases.'
$plan = @(
    foreach ($g in $groups) {
        $r = $g.Group[0]
        foreach ($x in $g.Group) {
            Assert ($x.SourceOnlySHA256 -ceq $r.SourceOnlySHA256 -and $x.SourceOnlyURL -ceq $r.SourceOnlyURL -and $x.IncludedRecipeSHA256 -ceq $r.IncludedRecipeSHA256) 'Conflicting source identity within split packages.'
        }
        $suffix = $r.SourceOnlyURL.Substring($Origin.Length)
        $name = [Uri]::UnescapeDataString($suffix)
        Assert ($name -cmatch '^[A-Za-z0-9_.+~-]+\.src\.tar\.zst$' -and -not $name.Contains('..')) 'Unexpected archive filename.'
        Assert ($suffix -cmatch '^[A-Za-z0-9_.+~%-]+\.src\.tar\.zst$') 'Unexpected URL suffix.'
        [PSCustomObject]@{ PackageBase=$r.PackageBase; Version=$r.Version; FileName=$name; SHA256=$r.SourceOnlySHA256; URL=$r.SourceOnlyURL; FallbackURL=($Fallback+$suffix); RecipeSHA256=$r.IncludedRecipeSHA256 }
    }
)
Assert (@($plan.FileName | Sort-Object -Unique).Count -eq 32) 'Source archive file names are not unique.'
Assert (@($plan.SHA256 | Sort-Object -Unique).Count -eq 32) 'Source archive hashes are not unique.'
Write-Host "RC2 exact source cache - $Mode"
Write-Host "Lock SHA256: $expectedLockHash"
Write-Host "Destination: $Target"
$plan | Select-Object PackageBase,Version,FileName | Format-Table -AutoSize
if ($Mode -eq 'Plan') {
    Write-Host 'PLAN PASSED. No downloads, directories or files created.'
    return
}
# Use a dedicated cache directory (separate from installation and Git worktrees).
if ($Mode -eq 'Collect') {
    $curl = Get-Command curl.exe -CommandType Application -ErrorAction Stop
    [IO.Directory]::CreateDirectory($Target) | Out-Null
}
elseif (-not (Test-Path -LiteralPath $Target -PathType Container)) {
    throw 'Source cache directory not found. Run Collect first.'
}
$results = @(
    foreach ($r in $plan) {
        $file = Join-Path $Target $r.FileName
        $status = 'MISSING'
        $size = 0
        $actual = ''
        $detail = ''
        try {
            if (Test-Path -LiteralPath $file) {
                Assert ((Test-Path -LiteralPath $file -PathType Leaf)) 'Archive path is not a regular file.'
                $actual = Get-SHA256 $file
                $size = (Get-Item -LiteralPath $file).Length
                Assert ($actual -ceq $r.SHA256) 'Existing archive does not match; preserved without overwrite. Move it manually and retry.'
                $status = 'VERIFIED'
            }
            elseif ($Mode -eq 'Collect') {
                foreach ($url in @($r.URL,$r.FallbackURL)) {
                    $temp = $file + '.partial-' + [Guid]::NewGuid().ToString('N')
                    try {
                        Write-Host "Downloading $($r.FileName)"
                        & $curl.Source --fail --silent --show-error --location --proto '=https' --proto-redir '=https' --connect-timeout 30 --max-time 1800 --retry 2 --output $temp $url
                        if ($LASTEXITCODE -ne 0) { throw "curl returned $LASTEXITCODE" }
                        Assert (Test-Path -LiteralPath $temp -PathType Leaf) 'Downloaded file missing.'
                        $actual = Get-SHA256 $temp
                        Assert ($actual -ceq $r.SHA256) 'Exact locked SHA256 mismatch.'
                        # File.Move intentionally fails if a destination file appeared concurrently.
                        [IO.File]::Move($temp,$file)
                        $size = (Get-Item -LiteralPath $file).Length
                        $status = 'VERIFIED'
                        $detail = ''
                        break
                    } catch {
                        $detail = $_.Exception.Message
                    } finally {
                        if (Test-Path -LiteralPath $temp -PathType Leaf) { Remove-Item -LiteralPath $temp -Force }
                    }
                }
                if ($status -ne 'VERIFIED') { $status = 'DOWNLOAD_FAILED' }
            }
        } catch {
            $status = 'OPEN'
            $detail = $_.Exception.Message
        }
        Write-Host "$status : $($r.FileName)"
        [PSCustomObject]@{ PackageBase=$r.PackageBase; Version=$r.Version; FileName=$r.FileName; ExpectedSHA256=$r.SHA256; ActualSHA256=$actual; Bytes=$size; Status=$status; Detail=$detail; SourceURL=$r.URL; IncludedRecipeSHA256=$r.RecipeSHA256 }
    }
)
$passed = @($results | Where-Object { $_.Status -eq 'VERIFIED' }).Count
if ($Mode -eq 'Collect') {
    $receipt = Join-Path $Target ("source-cache-review-{0}-{1}.tsv" -f (Get-Date -Format 'yyyyMMdd-HHmmss'),[Guid]::NewGuid().ToString('N').Substring(0,8))
    $results | Export-Csv -LiteralPath $receipt -Delimiter "`t" -NoTypeInformation -Encoding UTF8
    Write-Host "Local receipt: $receipt"
}
Write-Host "Exact archives verified: $passed / 32"
Write-Host 'RELEASE HOLD. Source archives are retained locally, not installed or uploaded. Final application/Hamlib/OmniRig sources, licenses and rebuild/relink review are separate.'
if ($passed -ne 32) { throw 'Source cache incomplete. Review any missing or mismatched archives.' }
