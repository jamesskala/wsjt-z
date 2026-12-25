#requires -Version 5.1
<#
.SYNOPSIS
  Check, apply, or reverse the reviewed two-file TailFollow source patch.
.DESCRIPTION
  Default mode is read-only Check. Apply and Rollback require exact source
  SHA-256 hashes. Use an independent Git feature worktree, not the V5 build
  copy. This script does not build, install, transmit, or push anything.
  The full V6 build script has the patch embedded and needs no manual Apply.
#>
[CmdletBinding()]
param(
    [string]$SourceRoot = (Join-Path $env:USERPROFILE 'wsjtz-pr175\src\wsjtz-combined-47141a2-v5'),
    [ValidateSet('Check','Apply','Rollback')][string]$Mode = 'Check',
    [string]$PatchFile = (Join-Path $PSScriptRoot 'WSJT-Z-AutoCall-TailFollow.patch'),
    [string]$GitExe = 'git.exe'
)
Set-StrictMode -Version Latest
$ErrorActionPreference = 'Stop'
$root = (Resolve-Path -LiteralPath $SourceRoot).ProviderPath
$patch = (Resolve-Path -LiteralPath $PatchFile).ProviderPath
$git = (Get-Command $GitExe -ErrorAction Stop).Source
$files = @('widgets/mainwindow.cpp','widgets/mainwindow.ui')
$before = @(
    'ed802c49c2139fabb9531b6cf1ee2129279d43f14bfc7ca1ae1d46254512cdcd',
    '5a3da62897f640d186ab2ed2a857091b3b61b2a62466f0731228215e2cf8490c'
)
$after = @(
    '4c1f1c4a25e5fb94680faa431829cb0d562b2ddb9167da7c141ce76b30b45ba9',
    'eb055995c1e890735226f2a64dad6e2b55f36bad55b823d6f6be3e83c5fdf4f3'
)
function Get-State([string]$Folder) {
    $b = $true; $a = $true
    for ($i=0; $i -lt $files.Count; $i++) {
        $f = Join-Path $Folder $files[$i]
        if (-not (Test-Path -LiteralPath $f -PathType Leaf)) { throw "Missing source file: $f" }
        $h = (Get-FileHash -LiteralPath $f -Algorithm SHA256).Hash
        if ($h -ne $before[$i]) { $b = $false }
        if ($h -ne $after[$i]) { $a = $false }
    }
    if ($b) { return 'Baseline' }
    if ($a) { return 'Patched' }
    return 'Unknown'
}
function Invoke-GitPatch([string]$Folder,[bool]$Reverse,[bool]$Check) {
    $argsList = @('-C',$Folder,'apply')
    if ($Reverse) { $argsList += '--reverse' }
    if ($Check) { $argsList += '--check' }
    $argsList += @('--',$patch)
    & $git @argsList | Out-Host
    if ($LASTEXITCODE -ne 0) { throw "Git patch operation failed (exit $LASTEXITCODE)." }
}
# Refuse direct source changes inside protected V5 staging. Check is allowed.
if ($Mode -ne 'Check' -and (Split-Path -Leaf $root) -ieq 'wsjtz-combined-47141a2-v5') {
    throw 'Do not modify the V5 source copy. Use the V6 build script or an independent Git feature worktree.'
}
$state = Get-State $root
Write-Host "Source: $root"
Write-Host "State : $state"
if ($state -eq 'Unknown') { throw 'Source bytes do not match the exact reviewed baseline or candidate. No source changes made.' }
$temp = Join-Path ([IO.Path]::GetTempPath()) ('wsjtz-tailfollow-check-' + [Guid]::NewGuid().ToString('N'))
try {
    New-Item -ItemType Directory -Path (Join-Path $temp 'widgets') -Force | Out-Null
    foreach ($f in $files) { Copy-Item -LiteralPath (Join-Path $root $f) -Destination (Join-Path $temp $f) }
    $reverse = ($state -eq 'Patched')
    $expected = if ($reverse) { 'Baseline' } else { 'Patched' }
    Invoke-GitPatch $temp $reverse $true
    Invoke-GitPatch $temp $reverse $false
    if ((Get-State $temp) -ne $expected) { throw 'Patch output failed SHA-256 verification.' }
    Write-Host "Verified $state -> $expected in temporary directory."
    if ($Mode -eq 'Check') {
        Write-Host 'CHECK PASSED. Source unchanged.'
        return
    }
    if ($Mode -eq 'Apply' -and $state -eq 'Patched') { Write-Host 'Already patched; no changes.'; return }
    if ($Mode -eq 'Rollback' -and $state -eq 'Baseline') { Write-Host 'Already at baseline; no changes.'; return }
    if ((Get-State $root) -ne $state) { throw 'Source changed while verifying; stop and retry after reviewing changes.' }
    Invoke-GitPatch $root $reverse $true
    Invoke-GitPatch $root $reverse $false
    if ((Get-State $root) -ne $expected) { throw 'Source state verification failed. Review git diff; no automatic overwrite attempted.' }
    Write-Host "SUCCESS: $expected. Review git diff before commit."
}
finally {
    if (Test-Path -LiteralPath $temp) { Remove-Item -LiteralPath $temp -Recurse -Force }
}
