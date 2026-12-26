#requires -Version 5.1
[CmdletBinding()]
param(
    [ValidateSet('Validate','Build')][string]$Mode='Validate',
    [switch]$AllowDependencyVersionDrift
)
Set-StrictMode -Version Latest
$ErrorActionPreference='Stop'
$branch='refs/heads/main'
$privateRepo='jamesskala/wsjt-z-private-builds'
$sourcePin='f0f564a05efd04b0aa5c0711d819874aa6a34fd8'
if ($env:GITHUB_ACTIONS -ne 'true' -or $env:GITHUB_REPOSITORY -ne $privateRepo -or $env:GITHUB_REF -ne $branch -or $env:GITHUB_EVENT_NAME -ne 'workflow_dispatch') { throw 'Private RC2: wrong repository, branch or event.' }
$event=Get-Content -LiteralPath $env:GITHUB_EVENT_PATH -Raw | ConvertFrom-Json
if ($event.repository.full_name -ne $privateRepo -or $event.repository.private -ne $true) { throw 'Private RC2: repository is not verified private.' }
if ($event.inputs.mode -ne $Mode) { throw 'Dispatch mode does not match script mode.' }
if ($Mode -eq 'Build' -and $event.inputs.confirm_build -ne 'true') { throw 'Explicit private build confirmation required.' }
if ($Mode -eq 'Build' -and ($AllowDependencyVersionDrift.IsPresent -ne ($event.inputs.allow_dependency_drift -eq 'true'))) { throw 'Dispatch dependency drift acknowledgement mismatch.' }
$source=Join-Path $env:GITHUB_WORKSPACE 'source'
$work=[IO.Path]::GetFullPath($env:CI_WORKSPACE)
$diag=[IO.Path]::GetFullPath($env:CI_OUTPUT)
if ($Mode -eq 'Build') {
    $msys=[IO.Path]::GetFullPath($env:CI_MSYS2_ROOT)
    $bash=Join-Path $msys 'usr\bin\bash.exe'
}
$rc1='2c42583dd0410f695733a2f7c62ba55166d70130'
$merge='47141a2b82b5c774e961e3b4f5dcf3db8ef933f2'
$original=Join-Path $source 'qa\v6\ci\Build-WSJT-Z-Combined-v6-UCRT64.ps1'
$legacyLocal=Join-Path $source 'qa\v6\Build-WSJT-Z-Combined-v6-TailFollow.ps1'
$harness=Join-Path $source 'qa\v6\TailFollow-Policy-Harness.cpp'
$helperDir=Join-Path $source 'qa\v6\ci\rc2'
$env:WSJTZ_RC2_CI_DIR_WIN=$helperDir
if ($AllowDependencyVersionDrift.IsPresent) { $env:WSJTZ_RC2_PRIVATE_ALLOW_DRIFT='YES' } else { $env:WSJTZ_RC2_PRIVATE_ALLOW_DRIFT='NO' }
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
    if ($LASTEXITCODE -ne 0 -or $head -ne $sourcePin) { throw 'Wrong checkout revision.' }
    Exec 'git.exe' @('-C',$source,'merge-base','--is-ancestor',$rc1,$head)
    $changes=@(& git.exe -C $source diff --name-only --no-renames $rc1 $head)
    if ($LASTEXITCODE -ne 0) { throw 'Cannot inspect RC2 changes.' }
    foreach ($p in $changes) {
        if ($p -notmatch '^(qa/v6/ci/rc2/|\.github/workflows/wsjtz-v6-rc2-windows\.yml$)') { throw "RC2 cannot change the pinned application or RC1: $p" }
    }
    HashCheck $original '8ca81f7af057bcf0b1f636bb77590b4740283324a33ea691acab258e3e5839c0'
    HashCheck $legacyLocal '353607a47a7af4561f6ca46c909e74d64f36a1cf69b5289e941fe3698ea0cbd6'
    HashCheck $harness '7c18a500fb0a0204eeb2cc5bc7563c7d2b5094a63ccf47ea4e3c5665e73e36b3'
    HashCheck (Join-Path $helperDir 'Prepare-TLS.sh') '19e9823fba7c4e4af66ff615e69547cd9b77dd97c98015da58ebe85e5b526529'
    HashCheck (Join-Path $helperDir 'TlsProbe.cpp') '134401e5b6cc44ec94630aad9eb213dd9ef97762d2d5f825abf229c5f7ac9e53'
    HashCheck (Join-Path $helperDir 'Inspect-Payload.sh') '30c0a77ec15421f00aac945b2bdba62b7a1a55b9f8a4f7724ad9037fcf56341a'
    HashCheck (Join-Path $helperDir 'Collect-Link-Evidence.sh') 'dbbb2750d17bc315e9d010f81648412ea7afaa66fa2b0c960a67e524ad24d800'
    $tree=(& git.exe -C $source rev-parse "$merge^{tree}").Trim()
    if ($LASTEXITCODE -ne 0 -or $tree -ne '42d3ef9fea828bc03edde7324606593020480ab3') { throw 'Pinned source tree differs.' }
    $parents=(& git.exe -C $source show -s --format=%P $merge).Trim()
    if ($LASTEXITCODE -ne 0 -or $parents -ne '7d763ca7e7d31467a65ddbd26b765efdb5f0241c 250aadecd611a09c715adee6e84a4d23e6ad85e6') { throw 'Pinned merge parents differ.' }
    @("Private controller commit: $env:GITHUB_SHA","Public RC2 source commit: $head","RC1 CI parent: $rc1","Application source: $merge","Runner: $env:ImageOS $env:ImageVersion",'Hamlib exact pin: 74c1043f0046edeb54ea41ea6bd8904c4a1daebf','Private operator QA only; public release and installer distribution remain on hold.') | Set-Content -LiteralPath (Join-Path $diag 'provenance.txt') -Encoding UTF8
    # Derive isolated recipe from the exact verified RC1 bytes, preserving the original.
    $recipe=[IO.File]::ReadAllText($original).Replace("`r`n","`n")
    $recipe=ReplaceOnce $recipe 'refs/heads/ci/combined-v6' $branch
    $recipe=ReplaceOnce $recipe 'jamesskala/wsjt-z' $privateRepo
    # Check the actual newly provisioned package versions before compilation.
    $marker='step "Checking compiler and Qt toolchain"'
    $insert=@'
step "Compare historical RC2 package versions (not binary equivalence)"
printf 'Package\tHistoricalVersion\tRunnerVersion\tStatus\n' > "$WORK/rc2-dependency-drift.tsv"
drift=0
while read -r pkg historical; do
    actual="$(pacman -Q "$pkg" 2>/dev/null | cut -d' ' -f2- || true)"
    [[ -n "$actual" ]] || actual=MISSING
    status=MATCH
    if [[ "$actual" != "$historical" ]]; then status=DIFFERENT; drift=$((drift+1)); fi
    printf '%s\t%s\t%s\t%s\n' "$pkg" "$historical" "$actual" "$status" >> "$WORK/rc2-dependency-drift.tsv"
done <<'RC2_HISTORICAL_VERSIONS'
mingw-w64-ucrt-x86_64-boost 1.93.0-2
mingw-w64-ucrt-x86_64-boost-libs 1.93.0-2
mingw-w64-ucrt-x86_64-brotli 1.2.1-2
mingw-w64-ucrt-x86_64-bzip2 1.0.8-4
mingw-w64-ucrt-x86_64-crt 14.0.0.r777.g38da246f8-2
mingw-w64-ucrt-x86_64-double-conversion 3.4.0-1
mingw-w64-ucrt-x86_64-fftw 3.3.11-2
mingw-w64-ucrt-x86_64-freetype 2.15.0-1
mingw-w64-ucrt-x86_64-gettext-runtime 1.0-1
mingw-w64-ucrt-x86_64-glib2 2.90.3-1
mingw-w64-ucrt-x86_64-graphite2 1.3.15-1
mingw-w64-ucrt-x86_64-harfbuzz 15.2.0-3
mingw-w64-ucrt-x86_64-headers 14.0.0.r777.g38da246f8-2
mingw-w64-ucrt-x86_64-icu 79.1-1
mingw-w64-ucrt-x86_64-libgcc 16.2.0-8
mingw-w64-ucrt-x86_64-libgfortran 16.2.0-8
mingw-w64-ucrt-x86_64-libgomp 16.2.0-8
mingw-w64-ucrt-x86_64-libiconv 1.19.1-1
mingw-w64-ucrt-x86_64-libjpeg-turbo 3.2.2-1
mingw-w64-ucrt-x86_64-libpng 1.6.59-2
mingw-w64-ucrt-x86_64-libquadmath 16.2.0-8
mingw-w64-ucrt-x86_64-libstdc++ 16.2.0-8
mingw-w64-ucrt-x86_64-libusb 1.0.30-1
mingw-w64-ucrt-x86_64-libwinpthread 14.0.0.r777.g38da246f8-2
mingw-w64-ucrt-x86_64-md4c 0.6.0-1
mingw-w64-ucrt-x86_64-nsis 3.13-3
mingw-w64-ucrt-x86_64-openssl 4.1.1-3
mingw-w64-ucrt-x86_64-pcre2 10.50-2
mingw-w64-ucrt-x86_64-portaudio 1~19.7.0-7
mingw-w64-ucrt-x86_64-qt5-activeqt 5.15.19-1
mingw-w64-ucrt-x86_64-qt5-base 5.15.19+kde+r96-4
mingw-w64-ucrt-x86_64-qt5-multimedia 5.15.19-1
mingw-w64-ucrt-x86_64-qt5-serialport 5.15.19-1
mingw-w64-ucrt-x86_64-qt5-websockets 5.15.19+kde+r2-1
mingw-w64-ucrt-x86_64-sqlite 3.55.0-1
mingw-w64-ucrt-x86_64-winpthreads 14.0.0.r777.g38da246f8-2
mingw-w64-ucrt-x86_64-zlib 1.4-3
mingw-w64-ucrt-x86_64-zstd 1.6.0-1
RC2_HISTORICAL_VERSIONS
echo "Historical package version differences: $drift/38"
[[ "$drift" == 0 || "${WSJTZ_RC2_PRIVATE_ALLOW_DRIFT:-NO}" == YES ]] || die "Review dependency drift; explicitly acknowledge in private workflow if acceptable"
'@
    $recipe=ReplaceOnce $recipe $marker ($insert+"`n"+$marker)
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
step "Verify exact preconfigure source tree against reviewed 1833-file replay"
export LC_ALL=C
(cd "$SRC" && find . -type f -print0 | sort -z | xargs -0 sha256sum -b) > "$RC2_DIAG/actual-preconfigure-files.sha256"
[[ "$(wc -l < "$RC2_DIAG/actual-preconfigure-files.sha256")" -eq 1833 ]] || die "Unexpected preconfigure source file count"
actual_manifest="$(sha256sum "$RC2_DIAG/actual-preconfigure-files.sha256" | cut -d' ' -f1)"
[[ "$actual_manifest" == b9c61c3d734d729ee0b870f79a17cd7a24d174fc867c2af7bea9e82ac67e265b ]] || die "Preconfigure source differs from reviewed Windows CI and local replay"
echo "PASS: all 1833 preconfigure file hashes and paths matched validated source replay." > "$RC2_DIAG/SOURCE-RESULT.txt"
tar -czf "$WORK/wsjtz-rc2-actual-build-source.tar.gz" -C "$SRC" .
sha256sum -b "$WORK/wsjtz-rc2-actual-build-source.tar.gz" > "$RC2_DIAG/actual-build-source-sha256.txt"
printf '%s\n' "${CMAKE_ARGS[@]}" > "$RC2_DIAG/cmake-arguments.txt"
'@
    $recipe=ReplaceOnce $recipe $marker ($insert+"`n"+$marker)
    # The rigctl utilities are built by Hamlib's Autotools/libtool, not Ninja.
    # Preserve the real commands from the fresh serial Hamlib build for review.
    $recipe=ReplaceOnce $recipe '    make -j"$HAMLIB_JOBS"' '    make V=1 -j"$HAMLIB_JOBS" 2>&1 | tee "$HAM_BUILD/verbose-build.log"'
    $marker='HAM_COMMIT="$(git -C "$HAM_SRC" rev-parse HEAD)"'
    $recipe=ReplaceOnce $recipe $marker ($marker+"`n"+'[[ "$HAM_COMMIT" == 74c1043f0046edeb54ea41ea6bd8904c4a1daebf ]] || die "Hamlib pin mismatch before compilation"')
    # Validate generated PowerShell on Windows before executing anything.
    $tokens=$null; $errors=$null
    $null=[System.Management.Automation.Language.Parser]::ParseInput($recipe,[ref]$tokens,[ref]$errors)
    if (@($errors).Count -gt 0) { throw ("Derived recipe parse error: "+($errors -join '; ')) }
    $builder=Join-Path $work 'Build-RC2-derived.ps1'
    [IO.File]::WriteAllText($builder,$recipe,(New-Object System.Text.UTF8Encoding($true)))
    Copy-Item -LiteralPath $builder -Destination $diag
    if ($Mode -eq 'Validate') {
        'PASS: private guard, exact public source pin, original recipe, upstream merge parents, helper hashes and derived PowerShell syntax. No compile or installer.' | Set-Content -LiteralPath (Join-Path $diag 'CI-RESULT.txt') -Encoding UTF8
        Get-Content -LiteralPath (Join-Path $diag 'CI-RESULT.txt')
        return
    }
    # Pin OmniRig source, never download master or use locally registered COM.
    $tlb=Join-Path $work 'OmniRig.tlb'
    Invoke-WebRequest -UseBasicParsing -Uri 'https://raw.githubusercontent.com/VE3NEA/OmniRig/da3720cef146e63f8f9ddcfcecf07d3d41c3f7b5/OmniRig.tlb' -OutFile $tlb
    HashCheck $tlb '9b050dd111ea9b181a99be1732cbdb1a5572c752a8edfe5a73f704bd4af7e66e'
    & $builder -PortRoot $env:GITHUB_WORKSPACE -Workspace $work -Msys2Root $msys -SkipMsysUpdate -NoAutoInstallMsys2 -HamlibRef '74c1043f0046edeb54ea41ea6bd8904c4a1daebf' -Jobs 4 -RebuildHamlib -OmniRigTypeLib $tlb -NoAutoOmniRigTypeLib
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
    $inspect=Join-Path $helperDir 'Inspect-Payload.sh'
    if (-not (Test-Path -LiteralPath $inspect -PathType Leaf)) { throw 'RC2 payload inspector missing.' }
    Exec $bash @('--login',($inspect.Replace('\','/')))
    foreach ($name in @('SOURCE-RESULT.txt','LINK-EVIDENCE-RESULT.txt','TLS-RESULT.txt')) {
        if (-not (Test-Path -LiteralPath (Join-Path $diag $name) -PathType Leaf)) { throw "Missing audit evidence: $name" }
    }
    $owners=@(Import-Csv -LiteralPath (Join-Path $diag 'payload-package-owners.tsv') -Delimiter "`t")
    if ($owners.Count -eq 0 -or @($owners | Where-Object Status -ne 'EXACT_MATCH').Count -gt 0) { throw 'Missing or unresolved DLL package provenance.' }
    $out=[IO.Path]::GetFullPath($env:CI_PRIVATE_CANDIDATE)
    New-Item -ItemType Directory -Path $out | Out-Null
    Copy-Item -LiteralPath $installer.FullName -Destination $out
    Copy-Item -LiteralPath (Join-Path $work 'wsjtz-rc2-actual-build-source.tar.gz') -Destination $out
    $hashes=@(Get-ChildItem -LiteralPath $out -File | Sort-Object Name | ForEach-Object { "{0}  {1}" -f (Get-FileHash -LiteralPath $_.FullName -Algorithm SHA256).Hash.ToLowerInvariant(),$_.Name })
    $hashes | Set-Content -LiteralPath (Join-Path $out 'SHA256SUMS.txt') -Encoding ASCII
    $result='PASS: RC2 private candidate built and extracted; exact source replay, TLS, linker evidence, DLL ownership and 34 policy tests passed. Unsigned installer; manual radio QA and public release remain on HOLD.'
    $result | Set-Content -LiteralPath (Join-Path $diag 'CI-RESULT.txt') -Encoding UTF8
    Copy-Item -LiteralPath (Join-Path $diag 'CI-RESULT.txt') -Destination $out
    Copy-Item -LiteralPath (Join-Path $diag 'provenance.txt') -Destination $out
    Get-Content -LiteralPath (Join-Path $diag 'CI-RESULT.txt')
} catch {
    ("RC2 FAILED: "+$_.Exception.Message) | Set-Content -LiteralPath (Join-Path $diag 'CI-RESULT.txt') -Encoding UTF8
    throw
}
