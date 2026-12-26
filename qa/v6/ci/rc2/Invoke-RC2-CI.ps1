#requires -Version 5.1
[CmdletBinding()]
param()
Set-StrictMode -Version Latest
$ErrorActionPreference='Stop'
$branch='refs/heads/ci/combined-v6-rc2'
if ($env:GITHUB_ACTIONS -ne 'true' -or $env:GITHUB_REPOSITORY -ne 'jamesskala/wsjt-z' -or $env:GITHUB_REF -ne $branch) { throw 'RC2 must run only on its dedicated hosted CI branch.' }
$source=Join-Path $env:GITHUB_WORKSPACE 'source'
$work=[IO.Path]::GetFullPath($env:CI_WORKSPACE)
$diag=[IO.Path]::GetFullPath($env:CI_OUTPUT)
$msys=[IO.Path]::GetFullPath($env:CI_MSYS2_ROOT)
$bash=Join-Path $msys 'usr\bin\bash.exe'
$rc1='2c42583dd0410f695733a2f7c62ba55166d70130'
$merge='47141a2b82b5c774e961e3b4f5dcf3db8ef933f2'
$original=Join-Path $source 'qa\v6\ci\Build-WSJT-Z-Combined-v6-UCRT64.ps1'
$legacyLocal=Join-Path $source 'qa\v6\Build-WSJT-Z-Combined-v6-TailFollow.ps1'
$harness=Join-Path $source 'qa\v6\TailFollow-Policy-Harness.cpp'
$env:WSJTZ_RC2_CI_DIR_WIN=$PSScriptRoot
$env:WSJTZ_RC2_DIAG_WIN=$diag
New-Item -ItemType Directory -Path $work,$diag -Force | Out-Null
function Exec([string]$Exe,[string[]]$Arguments) { & $Exe @Arguments; if ($LASTEXITCODE -ne 0) { throw "$Exe exited $LASTEXITCODE" } }
function HashCheck([string]$File,[string]$Expected) {
    if ((Get-FileHash -LiteralPath $File -Algorithm SHA256).Hash -ine $Expected) { throw "Reviewed file differs: $File" }
}
function ReplaceOnce([string]$Text,[string]$Old,[string]$New) {
    $first=$Text.IndexOf($Old,[StringComparison]::Ordinal)
    if ($first -lt 0 -or $Text.IndexOf($Old,$first+$Old.Length,[StringComparison]::Ordinal) -ge 0) { throw 'Expected unique RC1 recipe marker missing or duplicated.' }
    $Text.Substring(0,$first)+$New+$Text.Substring($first+$Old.Length)
}
try {
    $head=(& git.exe -C $source rev-parse HEAD).Trim()
    if ($LASTEXITCODE -ne 0 -or $head -ne $env:GITHUB_SHA) { throw 'Wrong checkout revision.' }
    Exec 'git.exe' @('-C',$source,'merge-base','--is-ancestor',$rc1,$head)
    $changes=@(& git.exe -C $source diff --name-only --no-renames $rc1 $head)
    if ($LASTEXITCODE -ne 0) { throw 'Cannot inspect RC2 changes.' }
    foreach ($p in $changes) {
        if ($p -notmatch '^(qa/v6/ci/rc2/|\.github/workflows/wsjtz-v6-rc2-windows\.yml$)') { throw "RC2 cannot change the pinned application or RC1: $p" }
    }
    HashCheck $original '8ca81f7af057bcf0b1f636bb77590b4740283324a33ea691acab258e3e5839c0'
    HashCheck $legacyLocal '353607a47a7af4561f6ca46c909e74d64f36a1cf69b5289e941fe3698ea0cbd6'
    HashCheck $harness '7c18a500fb0a0204eeb2cc5bc7563c7d2b5094a63ccf47ea4e3c5665e73e36b3'
    @("RC2 workflow commit: $head","RC1 CI parent: $rc1","Application source: $merge","Runner: $env:ImageOS $env:ImageVersion",'Hamlib exact pin: 74c1043f0046edeb54ea41ea6bd8904c4a1daebf','Release hold: no binary installer or source bundle uploaded during TLS/license review.') | Set-Content -LiteralPath (Join-Path $diag 'provenance.txt') -Encoding UTF8
    # Derive isolated recipe from the exact verified RC1 bytes, preserving the original.
    $recipe=[IO.File]::ReadAllText($original).Replace("`r`n","`n")
    $recipe=ReplaceOnce $recipe 'refs/heads/ci/combined-v6' $branch
    # Run TLS preflight BEFORE compiling Hamlib/application; fail closed.
    $marker='echo "Verified combined V6 source, V5 decoder fix, TailFollow and unchanged TCI files."'
    $insert=@'
source "$(cygpath -u "$WSJTZ_RC2_CI_DIR_WIN")/Prepare-TLS.sh"
rc2_preflight
'@
    $recipe=ReplaceOnce $recipe $marker ($marker+"`n"+$insert+"`n")
    $marker='cmake "${CMAKE_ARGS[@]}"'
    $insert=@'
CMAKE_ARGS+=("-DWSJTZ_RC2_SSL_DLL:FILEPATH=$RC2_SSL_WIN" "-DWSJTZ_RC2_CRYPTO_DLL:FILEPATH=$RC2_CRYPTO_WIN")
'@
    $recipe=ReplaceOnce $recipe $marker ($insert+"`n"+$marker)
    # The rigctl utilities are built by Hamlib's Autotools/libtool, not Ninja.
    # Preserve the real commands from the fresh serial Hamlib build for review.
    $recipe=ReplaceOnce $recipe '    make -j"$HAMLIB_JOBS"' '    make V=1 -j"$HAMLIB_JOBS" 2>&1 | tee "$HAM_BUILD/verbose-build.log"'
    $builder=Join-Path $work 'Build-RC2-derived.ps1'
    [IO.File]::WriteAllText($builder,$recipe,(New-Object System.Text.UTF8Encoding($true)))
    Copy-Item -LiteralPath $builder -Destination $diag
    & $builder -PortRoot $env:GITHUB_WORKSPACE -Workspace $work -Msys2Root $msys -SkipMsysUpdate -NoAutoInstallMsys2 -HamlibRef '74c1043f0046' -Jobs 4 -RebuildHamlib
    $log=Join-Path $work 'build-combined-47141a2-v6-tailfollow.log'
    if (-not (Select-String -LiteralPath $log -SimpleMatch 'BUILD COMPLETE' -Quiet)) { throw 'Build completion marker missing.' }
    $hamSha=(& git.exe -C (Join-Path $work 'deps\hamlib-combined') rev-parse HEAD).Trim()
    if ($LASTEXITCODE -ne 0 -or $hamSha -ne '74c1043f0046edeb54ea41ea6bd8904c4a1daebf') { throw 'Hamlib pin mismatch.' }
    $env:MSYSTEM='UCRT64'; $env:CHERE_INVOKING='1'; $env:MSYS2_PATH_TYPE='inherit'
    $env:Path=(Join-Path $msys 'ucrt64\bin')+';'+$env:Path
    $gcc=Join-Path $msys 'ucrt64\bin\g++.exe'
    $testExe=Join-Path $work 'tailfollow-policy-harness.exe'
    Exec $gcc @('-std=c++17','-O2',$harness,'-o',$testExe)
    $cases=@(& $testExe); $testCode=$LASTEXITCODE
    $cases | Tee-Object -FilePath (Join-Path $diag 'policy-test-results.txt') | Out-Host
    if ($testCode -ne 0 -or -not ($cases -match '^TOTAL 34 policy cases passed$')) { throw 'Policy harness failed.' }
    $artifactDir=Join-Path $work 'artifacts\wsjtz-combined-47141a2-v6-tailfollow'
    $installers=@(Get-ChildItem -LiteralPath $artifactDir -Filter '*-combined-v6-tailfollow.exe' -File)
    if ($installers.Count -ne 1) { throw 'Expected exactly one candidate NSIS installer.' }
    $installer=$installers[0]
    "Installer SHA256: $((Get-FileHash -LiteralPath $installer.FullName -Algorithm SHA256).Hash)" | Set-Content -LiteralPath (Join-Path $diag 'installer-sha256.txt') -Encoding ASCII
    $seven=Join-Path $env:ProgramFiles '7-Zip\7z.exe'
    if (-not (Test-Path -LiteralPath $seven -PathType Leaf)) { $seven=(Get-Command 7z.exe -CommandType Application -ErrorAction Stop | Select-Object -First 1).Source }
    $extract=Join-Path $work 'rc2-installer-payload'
    New-Item -ItemType Directory -Path $extract | Out-Null
    & $seven x -y "-o$extract" $installer.FullName | Tee-Object -FilePath (Join-Path $diag 'installer-extraction.txt') | Out-Host
    if ($LASTEXITCODE -ne 0) { throw '7-Zip installer extraction failed.' }
    $env:WSJTZ_RC2_EXTRACT_WIN=$extract
    $env:WSJTZ_WORKSPACE_WIN=$work
    # Pass the script as a single native argument, as the successful RC1 builder does.
    # Windows PowerShell 5.1 strips embedded double quotes in bash -c command strings.
    $inspect=Join-Path $PSScriptRoot 'Inspect-Payload.sh'
    if (-not (Test-Path -LiteralPath $inspect -PathType Leaf)) { throw 'RC2 payload inspector missing.' }
    Exec $bash @('--login',($inspect.Replace('\','/')))
    'RC2 TECHNICAL GATE PASSED: candidate built and extracted; TLS, linker evidence and 34 policy tests passed. License/source and operator QA remain OPEN. Installer not uploaded.' | Set-Content -LiteralPath (Join-Path $diag 'CI-RESULT.txt') -Encoding UTF8
} catch {
    ("RC2 FAILED: "+$_.Exception.Message) | Set-Content -LiteralPath (Join-Path $diag 'CI-RESULT.txt') -Encoding UTF8
    throw
}
