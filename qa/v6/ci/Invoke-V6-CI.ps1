#requires -Version 5.1
[CmdletBinding()]
param()
Set-StrictMode -Version Latest
$ErrorActionPreference='Stop'
if ($env:GITHUB_ACTIONS -ne 'true' -or $env:GITHUB_REPOSITORY -ne 'jamesskala/wsjt-z' -or $env:GITHUB_REF -ne 'refs/heads/ci/combined-v6') {
 throw 'This wrapper is for the dedicated V6 pilot on the hosted GitHub runner only.'
}
$merge='47141a2b82b5c774e961e3b4f5dcf3db8ef933f2'
$base='94e98800c7b951ca2ce8293aaf69669005e00ac0'
$parents='7d763ca7e7d31467a65ddbd26b765efdb5f0241c 250aadecd611a09c715adee6e84a4d23e6ad85e6'
$source=Join-Path $env:GITHUB_WORKSPACE 'source'
$work=[IO.Path]::GetFullPath($env:CI_WORKSPACE)
$out=[IO.Path]::GetFullPath($env:CI_OUTPUT)
$diag=Join-Path $out 'diagnostics'
$delivery=Join-Path $out 'deliverable'
$artifactDir=Join-Path $work 'artifacts\wsjtz-combined-47141a2-v6-tailfollow'
$installed=Join-Path $work 'install\wsjtz-combined-47141a2-v6-tailfollow\bin'
$buildSource=Join-Path $work 'src\wsjtz-combined-47141a2-v6-tailfollow'
$originalBuilder=Join-Path $source 'qa\v6\Build-WSJT-Z-Combined-v6-TailFollow.ps1'
$builder=Join-Path $source 'qa\v6\ci\Build-WSJT-Z-Combined-v6-UCRT64.ps1'
$harness=Join-Path $source 'qa\v6\TailFollow-Policy-Harness.cpp'
$msys=[IO.Path]::GetFullPath($env:CI_MSYS2_ROOT)
$bash=Join-Path $msys 'usr\bin\bash.exe'
$log=Join-Path $work 'build-combined-47141a2-v6-tailfollow.log'
foreach ($p in @($diag,$delivery,$work)) { New-Item -ItemType Directory -Path $p -Force | Out-Null }
function GitText([string]$Folder,[string[]]$Arguments) {
 $lines=@(& git.exe -C $Folder @Arguments)
 if ($LASTEXITCODE -ne 0) { throw "Git command failed: $($Arguments[0])" }
 return ([string]::Join([string][char]10,[string[]]$lines)).Trim()
}
function CheckHash([string]$File,[string]$Expected) {
 if ((Get-FileHash -LiteralPath $File -Algorithm SHA256).Hash -ine $Expected) { throw "Reviewed file differs: $File" }
}
function Exec([string]$Exe,[string[]]$Arguments) {
 & $Exe @Arguments
 if ($LASTEXITCODE -ne 0) { throw "$Exe exited $LASTEXITCODE" }
}
$head=GitText $source @('rev-parse','HEAD')
if ($head -ne $env:GITHUB_SHA) { throw 'Checkout is not the triggering revision.' }
Exec 'git.exe' @('-C',$source,'merge-base','--is-ancestor',$base,'HEAD')
if ((GitText $source @('show','-s','--format=%P',$merge)) -ne $parents) { throw 'Original merge parent IDs differ.' }
$changed=GitText $source @('diff','--name-only','--no-renames',$base,'HEAD')
foreach ($p in @($changed.Split([char]10) | Where-Object { $_ })) {
 if ($p -notmatch '^(\.github/workflows/|qa/v6/ci/|qa/v6/ci-archive/)') { throw "Pilot cannot build a different application revision: $p" }
}
CheckHash $originalBuilder '353607a47a7af4561f6ca46c909e74d64f36a1cf69b5289e941fe3698ea0cbd6'
CheckHash $builder '8ca81f7af057bcf0b1f636bb77590b4740283324a33ea691acab258e3e5839c0'
CheckHash $harness '7c18a500fb0a0204eeb2cc5bc7563c7d2b5094a63ccf47ea4e3c5665e73e36b3'
if (-not (Test-Path -LiteralPath $bash -PathType Leaf)) { throw 'MSYS2 action did not provide bash.exe.' }
@("Workflow commit: $head","V6 contribution baseline: $base","App source merge: $merge",
 "Merge parents: $parents","Runner image: $env:ImageOS $env:ImageVersion",
 "Requested Hamlib revision: 74c1043f0046 (prefix from successful local build)",
 'Toolchain: UCRT64, rolling MSYS2 packages recorded after build; not the local MINGW64 ABI',
 'Hamlib: full static build, optional rigctl/rotctl Readline support disabled (CI run 51846590421)',
 'Radio, GUI, PTT, CAT/TCI and decoder runtime remain operator tests; no RF is used here.') |
 Set-Content -LiteralPath (Join-Path $diag 'provenance.txt') -Encoding UTF8
try {
 # The builder re-archives the same exact pinned merged Git blob set. Do not switch
 # it to HEAD: the CI branch contains QA/workflow files and source contributions.
 & $builder -PortRoot $env:GITHUB_WORKSPACE -Workspace $work -Msys2Root $msys -SkipMsysUpdate -NoAutoInstallMsys2 -HamlibRef '74c1043f0046' -Jobs 4 -RebuildHamlib
 if (-not (Select-String -LiteralPath $log -SimpleMatch 'BUILD COMPLETE' -Quiet)) { throw 'Build completion marker missing.' }
 foreach ($f in @('wsjtx.exe','jt9.exe','libfftw3f_threads-3.dll')) {
  $p=Join-Path $installed $f
  if (-not (Test-Path -LiteralPath $p -PathType Leaf) -or (Get-Item -LiteralPath $p).Length -le 0) { throw "Missing staged binary/dependency: $f" }
 }
 $hamRepo=Join-Path $work 'deps\hamlib-combined'
 $hamSha=GitText $hamRepo @('rev-parse','HEAD')
 if ($hamSha -notmatch '^74c1043f0046[0-9a-f]{28}$') { throw "Hamlib differs from the successful local build prefix: $hamSha" }
 Add-Content -LiteralPath (Join-Path $diag 'provenance.txt') -Value "Hamlib actual commit: $hamSha"
 # Record actual MSYS2 packages in CI (rolling repository).
 $env:MSYSTEM='UCRT64'; $env:CHERE_INVOKING='1'; $env:MSYS2_PATH_TYPE='inherit'
 $packages=@(& $bash --login -c 'pacman -Q')
 if ($LASTEXITCODE -ne 0) { throw 'Cannot record installed package inventory.' }
 $packages | Set-Content -LiteralPath (Join-Path $diag 'msys2-packages.txt') -Encoding UTF8
 # Re-run the previously reviewed simulated C++ policy harness; not a Qt/radio test.
 $env:Path=(Join-Path $msys 'ucrt64\bin')+';'+$env:Path
 $gcc=Join-Path $msys 'ucrt64\bin\g++.exe'
 $testExe=Join-Path $work 'tailfollow-policy-harness.exe'
 Exec $gcc @('-std=c++17','-O2',$harness,'-o',$testExe)
 $cases=@(& $testExe)
 $testCode=$LASTEXITCODE
 $cases | Tee-Object -FilePath (Join-Path $diag 'policy-test-results.txt') | Out-Host
 if ($testCode -ne 0 -or -not ($cases -match '^TOTAL 34 policy cases passed$')) { throw 'TailFollow policy harness failed or unexpected case count.' }
 # Candidate distribution bundle: installer, source/build recipe, evidence, and hashes.
 $installers=@(Get-ChildItem -LiteralPath $artifactDir -Filter '*-combined-v6-tailfollow.exe' -File)
 if ($installers.Count -ne 1) { throw "Expected one NSIS installer, found $($installers.Count)." }
 Copy-Item -LiteralPath $installers[0].FullName -Destination (Join-Path $delivery ($installers[0].BaseName+'-ucrt64-ci.exe'))
 Copy-Item -LiteralPath $builder -Destination $delivery
 Copy-Item -LiteralPath $originalBuilder -Destination $delivery
 Copy-Item -LiteralPath $harness -Destination $delivery
 Copy-Item -LiteralPath (Join-Path $source 'qa\v6\REPRODUCE.md') -Destination $delivery
 Copy-Item -LiteralPath (Join-Path $source 'qa\v6\ci\README.md') -Destination (Join-Path $delivery 'CI-README.md')
 Copy-Item -LiteralPath (Join-Path $source 'qa\v6\ci\Invoke-V6-CI.ps1') -Destination $delivery
 Copy-Item -LiteralPath (Join-Path $source '.github\workflows\wsjtz-v6-windows.yml') -Destination $delivery
 # The build copy has generated compatibility edits. Archive it plus pristine merge
 # and the external Hamlib source used; original builder documents temporary link edit.
 Exec 'tar.exe' @('-czf',(Join-Path $delivery 'wsjtz-v6-build-source.tar.gz'),'-C',$buildSource,'.')
 Exec 'git.exe' @('-C',$source,'archive','--format=tar.gz',('--output='+(Join-Path $delivery 'wsjtz-pinned-merge-source.tar.gz')),$merge)
 Exec 'git.exe' @('-C',$hamRepo,'archive','--format=tar.gz',('--output='+(Join-Path $delivery 'hamlib-source.tar.gz')),$hamSha)
 foreach ($p in @('FT8-argument-fix.diff','tailfollow-baseline.sha256','tailfollow-patched.sha256','source.txt','FT8-argument-before.txt','FT8-argument-after.txt')) {
  $f=Join-Path $artifactDir $p
  if (Test-Path -LiteralPath $f -PathType Leaf) { Copy-Item -LiteralPath $f -Destination $diag }
 }
 $tlb=Join-Path $work 'deps\omnirig\OmniRig.tlb'
 if (Test-Path -LiteralPath $tlb) { "OmniRig TLB SHA256: $((Get-FileHash -LiteralPath $tlb -Algorithm SHA256).Hash)" | Add-Content -LiteralPath (Join-Path $diag 'provenance.txt') }
 $binaryHashes=@(foreach ($f in @('wsjtx.exe','jt9.exe','libfftw3f_threads-3.dll')) {
  $hash=Get-FileHash -LiteralPath (Join-Path $installed $f) -Algorithm SHA256
  "$($hash.Hash.ToLowerInvariant())  $f"
 })
 $binaryHashes | Set-Content -LiteralPath (Join-Path $diag 'staged-binary-sha256.txt') -Encoding ASCII
 Copy-Item -LiteralPath $log -Destination $diag
 'CI BUILD AND SIMULATED POLICY TESTS PASSED. Candidate only; no release or on-air validation.' | Set-Content -LiteralPath (Join-Path $diag 'CI-RESULT.txt') -Encoding ASCII
 Copy-Item -LiteralPath $diag -Destination (Join-Path $delivery 'build-evidence') -Recurse
 $hashLines=@(Get-ChildItem -LiteralPath $delivery -File | ForEach-Object {
  "$((Get-FileHash -LiteralPath $_.FullName -Algorithm SHA256).Hash.ToLowerInvariant())  $($_.Name)"
 })
 $hashLines | Set-Content -LiteralPath (Join-Path $delivery 'SHA256SUMS.txt') -Encoding ASCII
} catch {
 ("CI FAILED: "+$_.Exception.Message) | Set-Content -LiteralPath (Join-Path $diag 'CI-RESULT.txt') -Encoding UTF8
 throw
}
