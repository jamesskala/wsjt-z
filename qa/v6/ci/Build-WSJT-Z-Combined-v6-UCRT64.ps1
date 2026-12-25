<#
.SYNOPSIS
 Build WSJT-Z Combined V6 (Auto Call: follow caller TX frequency).
.DESCRIPTION
 CI-only UCRT64 adaptation of the reviewed V6 Windows recipe (merge 47141a2).
 Original local MINGW64 recipe remains unchanged. This derivative uses a new
 workspace and rebuilds dependencies with the UCRT runtime. Do not mix DLLs.
 Preserves the V5 FT8 ABI fix, SNR fix, RR73 repeat, PR175 TCI changes and
 Windows OpenMP build. Adds a default-off FT8/FT4 Auto Call feature, stored
 per profile. Only the new isolated V6 source/build/install/artifacts tree is
 written. V5, V1, merge checkout and installed application are not modified.
 The embedded patch is verified against exact SHA-256 hashes from the supplied
 V5 source and reapplied reproducibly from the merge's pristine Git blobs.
.EXAMPLE
 .\Build-WSJT-Z-Combined-v6-TailFollow.ps1 -SkipMsysUpdate
.EXAMPLE
 .\Build-WSJT-Z-Combined-v6-TailFollow.ps1 -SkipMsysUpdate -NoPackage
#>
[CmdletBinding()]
param(
    [string]$PortRoot = (Join-Path $env:USERPROFILE 'wsjtz-combined\merge-20261222-083635-dd6769e8'),
    [string]$Workspace = (Join-Path $env:USERPROFILE 'wsjtz-pr175'),

    [string]$OmniRigTypeLib = '',

    [string]$Msys2Root = 'C:\msys64',

    # Hamlib 5 (master) is a development ABI/API line.  WSJT-Z/WSJT-X-style
    # Windows builds should stay on the stable 4.7 line unless the application
    # explicitly adopts Hamlib 5.
    [string]$HamlibRef = 'Hamlib-4.7',

    [ValidateRange(1, 256)]
    [int]$Jobs = [Environment]::ProcessorCount,

    [switch]$Clean,

    [switch]$NoPackage,
    [switch]$DecoderOnly,

    [switch]$SkipMsysUpdate,

    [switch]$NoAutoInstallMsys2,

    [switch]$NoAutoOmniRigTypeLib,

    [switch]$RebuildHamlib
)

Set-StrictMode -Version Latest
$ErrorActionPreference = 'Stop'
if ($env:GITHUB_ACTIONS -ne 'true' -or $env:GITHUB_REPOSITORY -ne 'jamesskala/wsjt-z' -or $env:GITHUB_REF -ne 'refs/heads/ci/combined-v6') {
    throw 'This UCRT64 adaptation is for the dedicated hosted CI branch only.'
}
if ([IO.Path]::GetFullPath($Workspace) -ne [IO.Path]::GetFullPath($env:CI_WORKSPACE) -or -not $RebuildHamlib -or -not $SkipMsysUpdate -or -not $NoAutoInstallMsys2) {
    throw 'Use Invoke-V6-CI.ps1 with its isolated CI workspace and fresh Hamlib rebuild.'
}
if ($DecoderOnly) { throw 'V6 changes the GUI; -DecoderOnly cannot exercise this feature. Run the full build.' }


function Write-Step {
    param([Parameter(Mandatory)][string]$Message)
    Write-Host ""
    Write-Host "================================================================"
    Write-Host $Message
    Write-Host "================================================================"
}

function Invoke-MsysCommand {
    param(
        [Parameter(Mandatory)]
        [string]$Command,

        [switch]$AllowFailure
    )

    $env:MSYSTEM = 'UCRT64'
    $env:CHERE_INVOKING = '1'
    $env:MSYS2_PATH_TYPE = 'inherit'

    # Out-Host keeps the command output visible while preventing it from becoming
    # part of this function's return value. That keeps $updateCode an integer.
    & $script:BashExe --login -c $Command | Out-Host
    $exitCode = $LASTEXITCODE

    if (($exitCode -ne 0) -and (-not $AllowFailure)) {
        throw "MSYS2 command failed with exit code $exitCode.`nCommand: $Command"
    }

    return $exitCode
}

# ---------------------------------------------------------------------------
# Locate / install MSYS2
# ---------------------------------------------------------------------------

function Test-Msys2Root {
    param([Parameter(Mandatory)][string]$Root)

    try {
        $fullRoot = [System.IO.Path]::GetFullPath($Root)
    }
    catch {
        return $false
    }

    return (Test-Path -LiteralPath (Join-Path $fullRoot 'usr\bin\bash.exe'))
}

function Find-ExistingMsys2 {
    param([Parameter(Mandatory)][string]$PreferredRoot)

    $candidates = New-Object System.Collections.Generic.List[string]
    $candidates.Add($PreferredRoot)

    if (-not [string]::IsNullOrWhiteSpace($env:MSYS2_ROOT)) {
        $candidates.Add($env:MSYS2_ROOT)
    }

    $candidates.Add('C:\msys64')
    $candidates.Add('C:\tools\msys64')

    if (-not [string]::IsNullOrWhiteSpace($env:LOCALAPPDATA)) {
        $candidates.Add((Join-Path $env:LOCALAPPDATA 'MSYS2'))
        $candidates.Add((Join-Path $env:LOCALAPPDATA 'Programs\MSYS2'))
    }

    foreach ($candidate in ($candidates | Select-Object -Unique)) {
        if ([string]::IsNullOrWhiteSpace($candidate)) {
            continue
        }

        if (Test-Msys2Root -Root $candidate) {
            return [System.IO.Path]::GetFullPath($candidate)
        }
    }

    return $null
}

function Install-Msys2Automatically {
    param([Parameter(Mandatory)][string]$InstallRoot)

    Write-Step "MSYS2 not found - installing it automatically"
    Write-Host "Install path: $InstallRoot"
    Write-Host ""

    $installed = $false
    $winget = Get-Command 'winget.exe' -ErrorAction SilentlyContinue

    if ($null -ne $winget) {
        Write-Host "Using Windows Package Manager (WinGet)..."
        Write-Host "Package: MSYS2.MSYS2"
        Write-Host ""

        $wingetArgs = @(
            'install',
            '--id', 'MSYS2.MSYS2',
            '--exact',
            '--source', 'winget',
            '--silent',
            '--accept-package-agreements',
            '--accept-source-agreements',
            '--disable-interactivity',
            '--location', $InstallRoot
        )

        & $winget.Source @wingetArgs
        $wingetExit = $LASTEXITCODE

        if ($wingetExit -eq 0 -and (Test-Msys2Root -Root $InstallRoot)) {
            $installed = $true
        }
        elseif (Test-Msys2Root -Root $InstallRoot) {
            # Some WinGet/installer combinations can return a non-zero code even
            # though installation completed successfully. Trust the actual files.
            Write-Warning "WinGet returned exit code $wingetExit, but MSYS2 is present. Continuing."
            $installed = $true
        }
        else {
            Write-Warning "WinGet did not produce a usable MSYS2 installation (exit code $wingetExit)."
            Write-Warning "Falling back to the official MSYS2 GitHub installer."
        }
    }
    else {
        Write-Warning "WinGet was not found. Falling back to the official MSYS2 GitHub installer."
    }

    if (-not $installed) {
        $tempInstaller = Join-Path $env:TEMP 'msys2-x86_64-latest.exe'
        $releaseApi = 'https://api.github.com/repos/msys2/msys2-installer/releases/latest'

        Write-Host ""
        Write-Host "Finding the latest official MSYS2 x64 installer..."

        try {
            $headers = @{
                'User-Agent' = 'WSJTZ-Build-Script'
                'Accept'     = 'application/vnd.github+json'
            }

            $release = Invoke-RestMethod -Uri $releaseApi -Headers $headers -UseBasicParsing
            $asset = $release.assets |
                Where-Object { $_.name -match '^msys2-x86_64-[0-9]+\.exe$' } |
                Select-Object -First 1

            if ($null -eq $asset) {
                throw "No x64 MSYS2 installer asset was found in the latest release."
            }

            Write-Host "Downloading: $($asset.name)"
            Invoke-WebRequest -Uri $asset.browser_download_url -OutFile $tempInstaller -UseBasicParsing

            if (-not (Test-Path -LiteralPath $tempInstaller)) {
                throw "The MSYS2 installer download did not create $tempInstaller"
            }

            $rootForInstaller = $InstallRoot -replace '\\', '/'
            Write-Host "Installing MSYS2 to $InstallRoot ..."

            $proc = Start-Process -FilePath $tempInstaller `
                -ArgumentList @('in', '--confirm-command', '--accept-messages', '--root', $rootForInstaller) `
                -Wait -PassThru

            if ($proc.ExitCode -ne 0) {
                throw "The MSYS2 installer exited with code $($proc.ExitCode)."
            }
        }
        finally {
            if (Test-Path -LiteralPath $tempInstaller) {
                Remove-Item -LiteralPath $tempInstaller -Force -ErrorAction SilentlyContinue
            }
        }

        $installed = Test-Msys2Root -Root $InstallRoot
    }

    if (-not $installed) {
        throw @"
MSYS2 could not be installed automatically.

Expected bash.exe at:
  $(Join-Path $InstallRoot 'usr\bin\bash.exe')

You can install MSYS2 manually from:
  https://www.msys2.org/

Then rerun this script, or specify its location with:
  .\Build-WSJT-Z-Combined-v6-TailFollow.ps1 -Msys2Root "C:\path\to\msys64"
"@
    }

    Write-Host ""
    Write-Host "MSYS2 installation completed successfully."
}

$Msys2Root = [System.IO.Path]::GetFullPath($Msys2Root)
$detectedMsys2 = Find-ExistingMsys2 -PreferredRoot $Msys2Root

if ($null -ne $detectedMsys2) {
    if ($detectedMsys2 -ne $Msys2Root) {
        Write-Host "MSYS2 was found at: $detectedMsys2"
        Write-Host "Using the detected installation instead of: $Msys2Root"
    }
    $Msys2Root = $detectedMsys2
}
elseif ($NoAutoInstallMsys2) {
    throw @"
MSYS2 was not found at:
  $Msys2Root

Automatic MSYS2 installation was disabled with -NoAutoInstallMsys2.
Install MSYS2 manually or rerun without that switch.

Official site:
  https://www.msys2.org/
"@
}
else {
    Install-Msys2Automatically -InstallRoot $Msys2Root
}

$script:BashExe = Join-Path $Msys2Root 'usr\bin\bash.exe'

if (-not (Test-Path -LiteralPath $script:BashExe)) {
    throw "MSYS2 validation failed. bash.exe was not found at: $script:BashExe"
}

# ---------------------------------------------------------------------------
# Prepare workspace
# ---------------------------------------------------------------------------

$Workspace = [System.IO.Path]::GetFullPath($Workspace)
New-Item -ItemType Directory -Force -Path $Workspace | Out-Null

function Resolve-OmniRigTypeLibrary {
    param(
        [string]$RequestedPath,
        [Parameter(Mandatory)][string]$BuildWorkspace,
        [switch]$DisableAutoDownload
    )

    if (-not [string]::IsNullOrWhiteSpace($RequestedPath)) {
        $requestedFullPath = [System.IO.Path]::GetFullPath($RequestedPath)
        if (-not (Test-Path -LiteralPath $requestedFullPath -PathType Leaf)) {
            throw "The OmniRig type library supplied with -OmniRigTypeLib was not found: $requestedFullPath"
        }
        return $requestedFullPath
    }

    if ($DisableAutoDownload) {
        # Leave this blank. The UCRT64 build will fall back to the registered
        # OmniRig COM type library, matching upstream CMake behavior.
        return ''
    }

    $omniRigDir = Join-Path $BuildWorkspace 'deps\omnirig'
    $omniRigTlb = Join-Path $omniRigDir 'OmniRig.tlb'
    $omniRigUrl = 'https://raw.githubusercontent.com/VE3NEA/OmniRig/master/OmniRig.tlb'

    New-Item -ItemType Directory -Force -Path $omniRigDir | Out-Null

    if (Test-Path -LiteralPath $omniRigTlb -PathType Leaf) {
        $existing = Get-Item -LiteralPath $omniRigTlb
        if ($existing.Length -gt 1024) {
            Write-Host "Using cached OmniRig type library: $omniRigTlb"
            return $omniRigTlb
        }
        Remove-Item -LiteralPath $omniRigTlb -Force -ErrorAction SilentlyContinue
    }

    Write-Step "Downloading OmniRig build type library"
    Write-Host "Source : $omniRigUrl"
    Write-Host "Target : $omniRigTlb"

    $tempTlb = "$omniRigTlb.download"
    Remove-Item -LiteralPath $tempTlb -Force -ErrorAction SilentlyContinue

    try {
        # PowerShell 5.1 on older Windows installations may otherwise negotiate
        # an obsolete TLS version against GitHub.
        try {
            [Net.ServicePointManager]::SecurityProtocol = [Net.SecurityProtocolType]::Tls12
        }
        catch {
            # Modern PowerShell/.NET may not need this.
        }

        Invoke-WebRequest -Uri $omniRigUrl -OutFile $tempTlb -UseBasicParsing

        if (-not (Test-Path -LiteralPath $tempTlb -PathType Leaf)) {
            throw "Download completed without creating the OmniRig type library."
        }

        $downloaded = Get-Item -LiteralPath $tempTlb
        if ($downloaded.Length -le 1024) {
            throw "Downloaded OmniRig.tlb is unexpectedly small ($($downloaded.Length) bytes)."
        }

        Move-Item -LiteralPath $tempTlb -Destination $omniRigTlb -Force
        $hash = (Get-FileHash -LiteralPath $omniRigTlb -Algorithm SHA256).Hash
        Write-Host "OmniRig.tlb downloaded successfully."
        Write-Host "SHA256 : $hash"
        return $omniRigTlb
    }
    catch {
        Remove-Item -LiteralPath $tempTlb -Force -ErrorAction SilentlyContinue
        Write-Warning "Automatic OmniRig.tlb download failed: $($_.Exception.Message)"
        Write-Warning "The build will fall back to a locally registered OmniRig COM server."
        return ''
    }
}

$OmniRigTypeLib = Resolve-OmniRigTypeLibrary `
    -RequestedPath $OmniRigTypeLib `
    -BuildWorkspace $Workspace `
    -DisableAutoDownload:$NoAutoOmniRigTypeLib

Write-Host ""
Write-Host "WSJT-Z Combined v6 - Auto Call tail-follow + V5 FT8 fix"
Write-Host "Repository : https://github.com/sq9fve/wsjt-z.git"
Write-Host "Source     : reviewed combined commit 47141a2 (PR175 present)"
Write-Host "Workspace  : $Workspace"
Write-Host "MSYS2      : $Msys2Root"
Write-Host "Jobs       : $Jobs"
Write-Host "Hamlib ref : $HamlibRef"
Write-Host "Hamlib mode: static / serial build"
Write-Host "Clean      : $($Clean.IsPresent)"
Write-Host ("OmniRig TLB: " + $(if ([string]::IsNullOrWhiteSpace($OmniRigTypeLib)) { "registered OmniRig fallback" } else { $OmniRigTypeLib }))
Write-Host "Package    : $(-not $NoPackage.IsPresent)"
Write-Host "Decoder-only: $($DecoderOnly.IsPresent)"

# ---------------------------------------------------------------------------
# Update MSYS2
#
# MSYS2 occasionally needs its runtime updated in one process and then a new
# shell launched. We intentionally invoke the updater in a separate bash
# process before starting the actual build shell.
# ---------------------------------------------------------------------------

if (-not $SkipMsysUpdate) {
    Write-Step "Updating MSYS2"

    $updateCode = Invoke-MsysCommand -Command 'pacman -Syu --noconfirm' -AllowFailure

    if ($updateCode -ne 0) {
        Write-Warning @"
The first MSYS2 update pass returned exit code $updateCode.
This can happen when the MSYS2 runtime itself is replaced.
Starting a fresh shell and trying the update once more.
"@
    }

    # A second pass is harmless when already current and is useful after a
    # runtime/core package replacement.
    Invoke-MsysCommand -Command 'pacman -Syu --noconfirm'
}
else {
    Write-Step "Skipping MSYS2 system update (-SkipMsysUpdate)"
}

# ---------------------------------------------------------------------------
# Build payload
# ---------------------------------------------------------------------------

$env:WSJTZ_PORT_ROOT = [IO.Path]::GetFullPath($PortRoot)
$env:WSJTZ_WORKSPACE_WIN = $Workspace
$env:WSJTZ_OMNIRIG_TLB_WIN = $OmniRigTypeLib
$env:WSJTZ_JOBS = [string]$Jobs
$env:WSJTZ_HAMLIB_REF = $HamlibRef
$env:WSJTZ_CLEAN = if ($Clean) { '1' } else { '0' }
$env:WSJTZ_NO_PACKAGE = if ($NoPackage) { '1' } else { '0' }
$env:WSJTZ_DECODER_ONLY = if ($DecoderOnly) { '1' } else { '0' }
$env:WSJTZ_REBUILD_HAMLIB = if ($RebuildHamlib) { '1' } else { '0' }

$buildPayload = @'
set -Eeuo pipefail

export PATH="/ucrt64/bin:/usr/bin:$PATH"

die()
{
    echo
    echo "ERROR: $*" >&2
    exit 1
}

step()
{
    echo
    echo "================================================================"
    echo "$*"
    echo "================================================================"
}

if [[ "${MSYSTEM:-}" != "UCRT64" ]]; then
    die "Expected an MSYS2 UCRT64 shell, but MSYSTEM='${MSYSTEM:-unset}'."
fi

[[ -n "${WSJTZ_WORKSPACE_WIN:-}" ]] || die "WSJTZ_WORKSPACE_WIN was not supplied."

WORK="$(cygpath -u "$WSJTZ_WORKSPACE_WIN")"
[[ -n "$WORK" && "$WORK" != "/" ]] || die "Invalid workspace"
exec > >(tee "$WORK/build-combined-47141a2-v6-tailfollow.log") 2>&1
JOBS="${WSJTZ_JOBS:-4}"
HAMLIB_REF="${WSJTZ_HAMLIB_REF:-Hamlib-4.7}"
HAMLIB_JOBS=1
CLEAN="${WSJTZ_CLEAN:-0}"
NO_PACKAGE="${WSJTZ_NO_PACKAGE:-0}"
DECODER_ONLY="${WSJTZ_DECODER_ONLY:-0}"
REBUILD_HAMLIB="${WSJTZ_REBUILD_HAMLIB:-0}"
OMNIRIG_TLB_WIN="${WSJTZ_OMNIRIG_TLB_WIN:-}"

SRC="$WORK/src/wsjtz-combined-47141a2-v6-tailfollow"
# Keep the original CMake cache and partial objects isolated.
BUILD="$WORK/build/wsjtz-combined-47141a2-v6-tailfollow"
INSTALL="$WORK/install/wsjtz-combined-47141a2-v6-tailfollow"
ARTIFACTS="$WORK/artifacts/wsjtz-combined-47141a2-v6-tailfollow"
V1_STAGE="$WORK/install/wsjtz-combined-47141a2"
V1_ARTIFACTS="$WORK/artifacts/wsjtz-combined-47141a2"
if [[ "$DECODER_ONLY" == 1 ]]; then
    NO_PACKAGE=1
    [[ -s "$V1_STAGE/bin/wsjtx.exe" && -s "$V1_STAGE/bin/jt9.exe" &&
       -f "$V1_ARTIFACTS/source.txt" ]] ||
        die "Decoder-only comparison requires the original staged V1 application. Use the full build without -DecoderOnly if it is unavailable."
    [[ "$(sed -n '2p' "$V1_ARTIFACTS/source.txt")" == 47141a2b82b5c774e961e3b4f5dcf3db8ef933f2 ]] ||
        die "V1 provenance does not match commit 47141a2."
fi

HAM_SRC="$WORK/deps/hamlib-combined"
HAM_BUILD="$WORK/build/hamlib-combined"
HAM_PREFIX="$WORK/deps/hamlib-prefix-combined"
OLD_HAM_PREFIX="$WORK/deps/hamlib-prefix-pr175"
if [[ "$REBUILD_HAMLIB" != 1 && "$HAMLIB_REF" == Hamlib-4.7 &&
      -s "$OLD_HAM_PREFIX/lib/libhamlib.a" &&
      -s "$OLD_HAM_PREFIX/lib/pkgconfig/hamlib.pc" &&
      -f "$OLD_HAM_PREFIX/.wsjtz-hamlib-source-commit" ]] &&
      grep -q '^74c1043f0046' "$OLD_HAM_PREFIX/.wsjtz-hamlib-source-commit"; then
    HAM_PREFIX="$OLD_HAM_PREFIX"
fi

mkdir -p "$WORK/src" "$WORK/deps" "$WORK/build" "$ARTIFACTS"

if [[ "$CLEAN" == "1" ]]; then
    step "Cleaning previous WSJT-Z Combined build output"
    # Preserve the shared Hamlib build/prefix so the known-good v1.9 dependency
    # remains reusable.  Use -RebuildHamlib when Hamlib itself should be rebuilt.
    rm -rf "$BUILD" "$INSTALL" "$ARTIFACTS"
    mkdir -p "$ARTIFACTS"
fi

# ---------------------------------------------------------------------------
# Required MSYS2 packages
# ---------------------------------------------------------------------------

step "Checking UCRT64 repository package availability"
[[ "${MINGW_PREFIX:-}" == "/ucrt64" ]] || die "Wrong MSYS2 prefix: ${MINGW_PREFIX:-unset}"
missing=()
for package in \
    mingw-w64-ucrt-x86_64-gcc \
    mingw-w64-ucrt-x86_64-gcc-fortran \
    mingw-w64-ucrt-x86_64-cmake \
    mingw-w64-ucrt-x86_64-ninja \
    mingw-w64-ucrt-x86_64-pkgconf \
    mingw-w64-ucrt-x86_64-boost \
    mingw-w64-ucrt-x86_64-fftw \
    mingw-w64-ucrt-x86_64-libusb \
    mingw-w64-ucrt-x86_64-portaudio \
    mingw-w64-ucrt-x86_64-libsamplerate \
    mingw-w64-ucrt-x86_64-openssl \
    mingw-w64-ucrt-x86_64-qt5-base \
    mingw-w64-ucrt-x86_64-qt5-activeqt \
    mingw-w64-ucrt-x86_64-qt5-tools \
    mingw-w64-ucrt-x86_64-qt5-multimedia \
    mingw-w64-ucrt-x86_64-qt5-serialport \
    mingw-w64-ucrt-x86_64-qt5-websockets \
    mingw-w64-ucrt-x86_64-nsis \
    ; do
    if pacman -Si "$package" >/dev/null; then
        echo "Available: $package"
    else
        missing+=("$package")
    fi
done
(( ${#missing[@]} == 0 )) || die "Missing UCRT64 packages: ${missing[*]}"

step "Installing required MSYS2 / UCRT64 build packages"

pacman -S --needed --noconfirm \
    base-devel \
    git \
    autoconf \
    automake \
    autoconf-archive \
    libtool \
    make \
    pkgconf \
    mingw-w64-ucrt-x86_64-gcc \
    mingw-w64-ucrt-x86_64-gcc-fortran \
    mingw-w64-ucrt-x86_64-cmake \
    mingw-w64-ucrt-x86_64-ninja \
    mingw-w64-ucrt-x86_64-pkgconf \
    mingw-w64-ucrt-x86_64-boost \
    mingw-w64-ucrt-x86_64-fftw \
    mingw-w64-ucrt-x86_64-libusb \
    mingw-w64-ucrt-x86_64-portaudio \
    mingw-w64-ucrt-x86_64-libsamplerate \
    mingw-w64-ucrt-x86_64-openssl \
    mingw-w64-ucrt-x86_64-qt5-base \
    mingw-w64-ucrt-x86_64-qt5-activeqt \
    mingw-w64-ucrt-x86_64-qt5-tools \
    mingw-w64-ucrt-x86_64-qt5-multimedia \
    mingw-w64-ucrt-x86_64-qt5-serialport \
    mingw-w64-ucrt-x86_64-qt5-websockets \
    mingw-w64-ucrt-x86_64-nsis

# ---------------------------------------------------------------------------
# Verify the essential toolchain
# ---------------------------------------------------------------------------

step "Checking compiler and Qt toolchain"

for tool in git gcc g++ gfortran cmake ninja pkg-config; do
    command -v "$tool" >/dev/null 2>&1 || die "Required tool not found after package install: $tool"
done

# Reject native tools from another runtime, including a runner's preinstalled MinGW.
for tool in gcc g++ gfortran cmake ninja pkg-config; do
    case "$(command -v "$tool")" in
        /ucrt64/bin/*) ;;
        *) die "Unexpected native tool outside /ucrt64/bin: $tool" ;;
    esac
done

echo "GCC      : $(gcc --version | head -n 1)"
echo "G++      : $(g++ --version | head -n 1)"
echo "GFortran : $(gfortran --version | head -n 1)"
echo "CMake    : $(cmake --version | head -n 1)"
echo "Ninja    : $(ninja --version)"

# Qt5 ActiveQt installs dumpcpp under one of these names depending on package
# layout/version. Upstream CMake needs its absolute path.
if command -v dumpcpp >/dev/null 2>&1; then
    DUMPCPP="$(command -v dumpcpp)"
elif command -v dumpcpp-qt5 >/dev/null 2>&1; then
    DUMPCPP="$(command -v dumpcpp-qt5)"
elif [[ -x /ucrt64/bin/dumpcpp.exe ]]; then
    DUMPCPP=/ucrt64/bin/dumpcpp.exe
elif [[ -x /ucrt64/bin/dumpcpp-qt5.exe ]]; then
    DUMPCPP=/ucrt64/bin/dumpcpp-qt5.exe
else
    die "Qt ActiveQt dumpcpp was not found. Check mingw-w64-ucrt-x86_64-qt5-activeqt."
fi

# command -v may omit the .exe suffix under MSYS2.  The generated CMake
# custom command is executed by Windows cmd.exe, so preserve a fully qualified
# native executable path as well as the MSYS path.
if [[ "$DUMPCPP" != *.exe && -x "${DUMPCPP}.exe" ]]; then
    DUMPCPP="${DUMPCPP}.exe"
fi

DUMPCPP_WIN="$(cygpath -m "$DUMPCPP")"

echo "dumpcpp (MSYS)    : $DUMPCPP"
echo "dumpcpp (Windows) : $DUMPCPP_WIN"

# ---------------------------------------------------------------------------
# Verify OmniRig build type library.
#
# The PowerShell wrapper normally downloads the official OmniRig.tlb and
# passes it here. If auto-download is disabled or failed, fall back to the
# registered OmniRig COM type library just like upstream CMake.
# ---------------------------------------------------------------------------

step "Checking OmniRig build requirement"

OMNIRIG_CLSID='{4FE359C5-A58F-459D-BE95-CA559FB4F270}'
OMNIRIG_TLB=""

if [[ -n "$OMNIRIG_TLB_WIN" ]]; then
    OMNIRIG_TLB="$(cygpath -u "$OMNIRIG_TLB_WIN")"
    [[ -f "$OMNIRIG_TLB" ]] || die "OmniRig type library not found: $OMNIRIG_TLB_WIN"
    echo "OmniRig type library: $OMNIRIG_TLB"
else
    OMNIRIG_FILE="$("$DUMPCPP" -getfile "$OMNIRIG_CLSID" 2>/dev/null | tr -d '\r\n' || true)"

    if [[ -z "$OMNIRIG_FILE" ]]; then
        cat >&2 <<'EOF'

ERROR: No usable OmniRig build type library was available and OmniRig is not
registered in a way Qt dumpcpp can see.

Normally Build-WSJT-Z-Combined-v6-TailFollow.ps1 downloads the official OmniRig.tlb automatically.
You can also supply one explicitly with:

  -OmniRigTypeLib "C:\path\to\OmniRig.tlb"

The upstream CMake COM fallback uses CLSID:
  {4FE359C5-A58F-459D-BE95-CA559FB4F270}
EOF
        exit 2
    fi

    echo "OmniRig COM server: $OMNIRIG_FILE"
fi

# ---------------------------------------------------------------------------
# Prove that dumpcpp can actually generate the OmniRig wrapper before CMake.
# This catches Qt ActiveQt/path/type-library failures early instead of several
# hundred Ninja targets into the build.
# ---------------------------------------------------------------------------

if [[ -n "$OMNIRIG_TLB" ]]; then
    step "Validating Qt ActiveQt / OmniRig code generation"

    DUMPCPP_PROBE="$WORK/build/dumpcpp-probe"
    rm -rf "$DUMPCPP_PROBE"
    mkdir -p "$DUMPCPP_PROBE"

    "$DUMPCPP" -o "$DUMPCPP_PROBE/OmniRig" "$OMNIRIG_TLB"

    [[ -f "$DUMPCPP_PROBE/OmniRig.h" ]] || \
        die "dumpcpp completed but did not create OmniRig.h."
    [[ -f "$DUMPCPP_PROBE/OmniRig.cpp" ]] || \
        die "dumpcpp completed but did not create OmniRig.cpp."

    echo "dumpcpp probe succeeded:"
    echo "  $DUMPCPP_PROBE/OmniRig.h"
    echo "  $DUMPCPP_PROBE/OmniRig.cpp"
fi

# ---------------------------------------------------------------------------
step "Verifying reviewed combined source"
cache="$(cygpath -u "$WSJTZ_PORT_ROOT")/source"
PR_SHA=47141a2b82b5c774e961e3b4f5dcf3db8ef933f2
spud=7d763ca7e7d31467a65ddbd26b765efdb5f0241c
official=250aadecd611a09c715adee6e84a4d23e6ad85e6
REPO_URL="https://github.com/SpudGunMan/wsjt-z + https://github.com/sq9fve/wsjt-z"
BUILD_BRANCH=combined
[[ "$(git -C "$cache" rev-parse --verify "$PR_SHA^{commit}")" == "$PR_SHA" ]] || die "Verified merge commit missing. Check -PortRoot."
[[ "$(git -C "$cache" show -s --format=%P "$PR_SHA")" == "$spud $official" ]] || die "Unexpected merge parents."
expected=$(git -C "$cache" rev-parse "$PR_SHA^{tree}")
snr_file=lib/ft8var/ft8bvar.f90
merged_snr_blob=$(git -C "$cache" rev-parse "$PR_SHA:$snr_file")
[[ "$merged_snr_blob" == 5f25766* ]] ||
    die "FT8 source blob differs from the supplied review."
caller_file=lib/ft8var/ft8_decodevar.f90
# Parse the entire free-form Fortran statement, joining continuation lines.
# Compare the actual full positional lists, not merely their argument count.
read_ft8_args() {
    awk '
      {
        line=$0
        sub(/\r$/, "", line)
        sub(/!.*/, "", line)
        if (!active && tolower(line) ~ /^[[:space:]]*(call|subroutine)[[:space:]]+ft8bvar[[:space:]]*\(/) {
          active=1; seen++; sub(/^[^(]*\(/, "", line)
        }
        if (active) {
          done=(line ~ /\)[[:space:]]*$/)
          gsub(/[[:space:]&]/, "", line)
          args=args tolower(line)
          if (done) {
            sub(/\)$/, "", args)
            print args
            args=""; active=0
          }
        }
      }
      END { if (active || seen != 1) exit 2 }
    ' "$1"
}
validate_ft8_call() {
    local root="$1" mode="$2" formal actual missing expected
    formal="$(read_ft8_args "$root/$snr_file")" || die "Unable to parse the unique ft8bvar formal argument list."
    actual="$(read_ft8_args "$root/$caller_file")" || die "Unable to parse the unique ft8bvar call argument list."
    [[ "$formal" == newdat1,nqsoprogress,nfqso,nftx,napwid,lsubtract,ldx_mode,npos,* ]] ||
        die "The formal ldx_mode position differs from the captured failure."
    missing="${formal/,ldx_mode,/,}"
    # Convert to DEFAULT logical kind explicitly. The callee declares an
    # ordinary LOGICAL (not LOGICAL(1)); this also handles a 1-byte caller
    # dummy safely. The current merged callee does not modify ldx_mode.
    expected="${formal/,ldx_mode,/,logical(ldx_mode),}"
    if [[ "$mode" == before ]]; then
        if [[ "$actual" != "$missing" ]]; then
            printf 'Formal: %s\nActual: %s\n' "$formal" "$actual"
            die "The actual list is not exactly the formal list minus ldx_mode; source-level review required."
        fi
        echo "Confirmed: the caller omits exactly ldx_mode after lsubtract."
        printf 'Formal: %s\nBefore: %s\n' "$formal" "$actual" > "$ARTIFACTS/FT8-argument-before.txt"
    else
        if [[ "$actual" != "$expected" ]]; then
            printf 'Expected: %s\nActual: %s\n' "$expected" "$actual"
            die "FT8 argument list still does not align after correction."
        fi
        printf 'Formal: %s\nAfter: %s\n' "$formal" "$actual" > "$ARTIFACTS/FT8-argument-after.txt"
        echo "PASS: all positional arguments align; ldx_mode is supplied as default-kind LOGICAL."
    fi
}
git -C "$cache" diff --no-ext-diff "$spud" "$PR_SHA" -- "$snr_file" > "$ARTIFACTS/FT8-SNR-merge-change.diff"

if [[ ! -e "$SRC" ]]; then
    scratch=$(mktemp -d "$WORK/src/combined-v6-tailfollow-XXXXXXXX")
    # Build from the exact commit, independent of uncommitted edits in source.
    git -C "$cache" archive --format=tar "$PR_SHA" | tar -xf - -C "$scratch"

    # V5: repair the argument mismatch, not the SNR calculation.
    [[ "$(git hash-object --no-filters "$scratch/$snr_file")" == "$merged_snr_blob" ]] ||
        die "Merged FT8 source hash mismatch."
    git -C "$cache" show "$PR_SHA:$caller_file" | cmp - "$scratch/$caller_file" ||
        die "Merged FT8 caller source hash mismatch."
    # The build log confirms decodevar declares ldx_mode as a dummy.
    grep -Eiq 'lft8apon[[:space:]]*,[[:space:]]*ncontest[[:space:]]*,[[:space:]]*ldx_mode[[:space:]]*\)' "$scratch/$caller_file" ||
        die "Current decodevar signature does not expose ldx_mode."
    # LOGICAL(ldx_mode) is type-checked by gfortran; this also handles
    # declarations on Fortran continuation lines.
    validate_ft8_call "$scratch" before
    sed -i -E '/^[[:space:]]*call[[:space:]]+ft8bvar[[:space:]]*\(/s/(lsubtract[[:space:]]*,[[:space:]]*)npos/\1logical(ldx_mode),npos/' "$scratch/$caller_file"
    validate_ft8_call "$scratch" after
    echo "V5 patched the missing FT8 ldx_mode argument; official SNR fix intact."

    # The reviewed fork CMake disables the OpenMP variant on Windows.
    # Restore the same conditions that worked in the earlier r5 build.
    cm="$scratch/CMakeLists.txt"
    [[ $(grep -Fxc 'if ((${OPENMP_FOUND} OR APPLE) AND NOT WIN32)' "$cm") == 2 &&
       $(grep -Fxc 'if ((NOT ${OPENMP_FOUND}) OR APPLE OR WIN32)' "$cm") == 1 ]] ||
        die "Unexpected OpenMP configuration in combined source."
    sed -i -e 's/^if ((${OPENMP_FOUND} OR APPLE) AND NOT WIN32)$/if (${OPENMP_FOUND} OR APPLE)/' \
           -e 's/^if ((NOT ${OPENMP_FOUND}) OR APPLE OR WIN32)$/if ((NOT ${OPENMP_FOUND}) OR APPLE)/' "$cm"
    echo "Restored Windows OpenMP targets in build copy."

    # Reuse the validated r5 timer workaround where the legacy block exists.
    (
        cd "$scratch/lib"
        if grep -Fqi 'common/timer_private/' timer_common.inc && grep -qi 'timer_common.inc' timer_impl.f90; then
            [[ $(grep -ci timer_common.inc timer_impl.f90) == 2 &&
               $(grep -cE '^  private[[:space:]]*$' timer_impl.f90) == 1 &&
               $(grep -ciE 'data[[:space:]]+level/0/' timer_impl.f90) == 1 ]] ||
                die "Timer implementation changed; inspect before applying the r5 workaround."
            # Ensure callers do not access the common block variables.
            for f in decoder.f90 map65_mmdec.f90; do
                if sed '/!.*/s/!.*$//' "$f" | grep -Eiq '(^|[^[:alnum:]_])(level|onlevel|timer_private)([^[:alnum:]_]|$)'; then
                    die "Unexpected access to timer common variables in $f."
                fi
                sed -i '/^[[:space:]]*include.*timer_common.inc/d' "$f"
            done
            sed -i -e '/^[[:space:]]*include.*timer_common.inc/d' -e '/data level\/0\//d' \
              -e '/^  private[[:space:]]*$/a\  integer, save :: level = 0, onlevel(0:10) = 0\n  !$omp threadprivate(level,onlevel)' timer_impl.f90
            grep -Fq 'threadprivate(level,onlevel)' timer_impl.f90 || die "Timer adjustment failed."
            echo "Applied r5 thread-local timer workaround."
        else
            echo "Legacy timer COMMON pattern absent; leaving fork implementation intact."
        fi
    )

    # Import the known NFFT constant if the old MAP65 declaration remains.
    f="$scratch/map65/libm65/decode0.f90"
    if [[ -f "$f" ]] && grep -Eiq 'ss\(4,322,NFFT\)' "$f" &&
        ! grep -Eiq '^[[:space:]]*(use[[:space:]]+wideband_sync|parameter.*NFFT|integer.*NFFT)' "$f"; then
        if grep -Eiq '^[[:space:]]*parameter[[:space:]]*\(NFFT=32768\)' "$scratch/map65/libm65/wideband_sync.f90" &&
           grep -Eiq '^  use timer_module, only: timer[[:space:]]*$' "$f"; then
            sed -i '/^  use timer_module, only: timer[[:space:]]*$/a\  use wideband_sync, only: NFFT' "$f"
            echo "Applied r5 MAP65 NFFT import."
        else
            echo "MAP65 declaration differs; leaving it for compiler validation."
        fi
    fi
    # Correct legacy signed/unsigned OmniRig arithmetic if still present.
    f="$scratch/Transceiver/OmniRigTransceiver.cpp"
    if [[ -f "$f" ]] && grep -Fq 'rig_->GetRxFrequency () - test_frequency' "$f"; then
        sed -i 's/rig_->GetRxFrequency () - test_frequency/static_cast<qint64> (rig_->GetRxFrequency ()) - static_cast<qint64> (test_frequency)/g' "$f"
        echo "Applied r5 signed OmniRig frequency differences."
    fi
    printf '%s\n%s\n' "$PR_SHA" "$expected" > "$scratch/.verified-combined"
    mv "$scratch" "$SRC"
fi
[[ -f "$SRC/.verified-combined" && "$(sed -n '1p' "$SRC/.verified-combined")" == "$PR_SHA" &&
   "$(sed -n '2p' "$SRC/.verified-combined")" == "$expected" ]] || die "Unexpected combined build source. Use another -Workspace."
[[ "$(git hash-object --no-filters "$SRC/$snr_file")" == "$merged_snr_blob" ]] ||
    die "V5 source copy no longer contains the exact merged FT8 SNR file."
validate_ft8_call "$SRC" after
# Source A/B record: preserve the V5 decoder argument fix independently.
git -C "$cache" show "$PR_SHA:$caller_file" > "$ARTIFACTS/ft8_decodevar.original.f90"
rc=0
diff -u --label "a/$caller_file" --label "b/$caller_file" "$ARTIFACTS/ft8_decodevar.original.f90" "$SRC/$caller_file" > "$ARTIFACTS/FT8-argument-fix.diff" || rc=$?
[[ "$rc" == 1 ]] || die "Expected a nonempty, valid caller diff."

# V6 source verification: generate the reviewed two-file change only from
# the exact merged Git blobs, never from unknown local edits.
step "Verifying and applying Auto Call TailFollow feature"
FEATURE_PATCH="$ARTIFACTS/WSJT-Z-AutoCall-TailFollow.patch"
cat > "$FEATURE_PATCH" <<'WSJTZ_TAILFOLLOW_PATCH_V1'
diff --git a/widgets/mainwindow.cpp b/widgets/mainwindow.cpp
--- a/widgets/mainwindow.cpp
+++ b/widgets/mainwindow.cpp
@@ -1825,6 +1825,7 @@
   m_settings->setValue ("bandHopperEnabled", ui->cb_bandHopper->isChecked());
   m_settings->setValue ("bandHopper", ui->pte_bandHopper->toPlainText());
   m_settings->setValue ("AutoCallPreferPSKSpotted", ui->cb_autoCallPreferPSKSpotted->isChecked());
+  m_settings->setValue ("AutoCallFollowCallerTxFreq", ui->cb_autoCallFollowCallerTxFreq->isChecked());
 
   m_settings->setValue ("AutoCallPriority", ui->cb_autoCallPriority->currentIndex());
 
@@ -2071,6 +2072,7 @@
   ui->pb_BandChangeNow->setVisible(ui->cb_bandHopper->isChecked());
   ui->pte_bandHopper->setPlainText(m_settings->value("bandHopper", "").toString());
   ui->cb_autoCallPreferPSKSpotted->setChecked(m_settings->value("AutoCallPreferPSKSpotted", false).toBool());
+  ui->cb_autoCallFollowCallerTxFreq->setChecked(m_settings->value("AutoCallFollowCallerTxFreq", false).toBool());
   ui->cb_autoCallPriority->setCurrentIndex(m_settings->value ("AutoCallPriority", 0).toInt ());
   m_infoMessageShown = m_settings->value("infoMessageShown12-2024", false).toBool();
   ui->cb_ignoreCQTarget->setCurrentIndex(m_settings->value("ignoreCQTargetIndex", 0).toInt());
@@ -6443,6 +6445,53 @@
         || m_ignoredStationsCache.contains(Radio::base_callsign(hiscall)))) {
       return;
     }
+
+    // Opt-in: after a logged QSO, follow a new directed caller in Auto Call.
+    // Do not alter eligibility, Hold Tx, or the normal processMessage path.
+    auto const caller_base = normalized_base (hiscall);
+    auto const last_logged_base = normalized_base (m_lastCall);
+    auto const opening_exchange = message_words.value (4);
+    bool const follow_caller_tx =
+      ui->cb_autoCallFollowCallerTxFreq->isChecked ()
+      && ui->cbAutoCall->isChecked () && !ui->cbAutoCQ->isChecked ()
+      && !ui->cb_autoCallNext->isChecked () && !ui->cbHoldTxFreq->isChecked ()
+      && (m_mode == "FT8" || m_mode == "FT4") && SpecOp::NONE == m_specOp
+      && m_QSOProgress == CALLING && !m_transmitting && !m_tx_when_ready
+      && !m_tune && !m_diskData && !m_bDoubleClicked
+      && !last_logged_base.isEmpty () && !caller_base.isEmpty ()
+      && caller_base != last_logged_base && Radio::is_callsign (hiscall)
+      && (!have_selected_dx || selected_dx_base == last_logged_base)
+      && sender_is_me && target_base == caller_base && caller_base != m_baseCall
+      && message.isStandardMessage () && !message.isTX ()
+      && !message.isLowConfidence () && !terminal_signoff
+      && (opening_exchange.contains (grid_regexp)
+          || opening_exchange.contains (non_r_db_regexp))
+      && df >= ui->TxFreqSpinBox->minimum () && df <= ui->TxFreqSpinBox->maximum ()
+      && df >= ui->RxFreqSpinBox->minimum () && df <= ui->RxFreqSpinBox->maximum ();
+
+    auto process_automatic_response = [&] ()
+      {
+        processMessage (message);
+        // Only move TX after processMessage has accepted the caller and
+        // updated RX, but before the next transmit slot is armed by our caller.
+        if (follow_caller_tx
+            && (m_QSOProgress == REPORT || m_QSOProgress == ROGER_REPORT)
+            && normalized_base (ui->dxCallEntry->text ()) == caller_base
+            && ui->RxFreqSpinBox->value () == df
+            && ui->cbAutoCall->isChecked () && !ui->cbAutoCQ->isChecked ()
+            && !ui->cbHoldTxFreq->isChecked () && !m_transmitting
+            && !m_tx_when_ready && !m_tune)
+          {
+            auto const old_tx = ui->TxFreqSpinBox->value ();
+            if (old_tx != df)
+              {
+                ui->TxFreqSpinBox->setValue (df);
+                if (m_zdebug) log (QString ("AutoCallFollowCallerTxFreq: caller=%1 previousTX=%2 newTX=%3 RX=%4")
+                                  .arg (hiscall).arg (old_tx)
+                                  .arg (ui->TxFreqSpinBox->value ()).arg (ui->RxFreqSpinBox->value ()));
+              }
+          }
+      };
 
     // Z TODO: This is inccorect - fix !m_config.superFox() && (SpecOp::HOUND != m_specOp)
     bool const auto_qrm_guard_state = m_QSOProgress == CALLING
@@ -6532,7 +6581,7 @@
                             .arg(m_ntx));
           if (!m_transmitting || hiscall == m_hisCall || m_ntx == 6) {
             if (m_zdebug) log("Processing response");
-            processMessage (message);
+            process_automatic_response ();
           }
 
       }
@@ -6566,7 +6615,7 @@
         if (m_zdebug) log(": m_hiscall: " + m_hisCall);
         if (m_zdebug) log(": m_lastcall: " + m_lastCall);
 
-        processMessage (message);
+        process_automatic_response ();
         if (!ui->dxCallEntry->text().isEmpty()) auto_tx_mode(true);
     } else {
         if (m_zdebug) log("Not processing");
diff --git a/widgets/mainwindow.ui b/widgets/mainwindow.ui
--- a/widgets/mainwindow.ui
+++ b/widgets/mainwindow.ui
@@ -3639,6 +3639,19 @@
                        <string>Others</string>
                       </attribute>
                       <layout class="QGridLayout" name="gridLayout_8" columnstretch="2,1">
+                       <item row="3" column="0" colspan="2">
+                        <widget class="QCheckBox" name="cb_autoCallFollowCallerTxFreq">
+                         <property name="toolTip">
+                          <string>In normal FT8/FT4 Auto Call, after a completed QSO, set TX audio frequency to a new directed caller's RX frequency. Hold Tx Freq takes precedence. Off by default.</string>
+                         </property>
+                         <property name="text">
+                          <string>Auto Call: follow caller TX frequency</string>
+                         </property>
+                         <property name="checked">
+                          <bool>false</bool>
+                         </property>
+                        </widget>
+                       </item>
                        <item row="0" column="1">
                         <widget class="QGroupBox" name="cb_autoModeSwitch">
                          <property name="sizePolicy">
WSJTZ_TAILFOLLOW_PATCH_V1
FEATURE_TEMP=$(mktemp -d "$WORK/src/tailfollow-verify-XXXXXXXX")
mkdir -p "$FEATURE_TEMP/widgets"
git -C "$cache" show "$PR_SHA:widgets/mainwindow.cpp" > "$FEATURE_TEMP/widgets/mainwindow.cpp"
git -C "$cache" show "$PR_SHA:widgets/mainwindow.ui" > "$FEATURE_TEMP/widgets/mainwindow.ui"
cat > "$ARTIFACTS/tailfollow-baseline.sha256" <<'WSJTZ_TAILFOLLOW_BASELINE'
ed802c49c2139fabb9531b6cf1ee2129279d43f14bfc7ca1ae1d46254512cdcd  widgets/mainwindow.cpp
5a3da62897f640d186ab2ed2a857091b3b61b2a62466f0731228215e2cf8490c  widgets/mainwindow.ui
WSJTZ_TAILFOLLOW_BASELINE
cat > "$ARTIFACTS/tailfollow-patched.sha256" <<'WSJTZ_TAILFOLLOW_PATCHED'
4c1f1c4a25e5fb94680faa431829cb0d562b2ddb9167da7c141ce76b30b45ba9  widgets/mainwindow.cpp
eb055995c1e890735226f2a64dad6e2b55f36bad55b823d6f6be3e83c5fdf4f3  widgets/mainwindow.ui
WSJTZ_TAILFOLLOW_PATCHED
(cd "$FEATURE_TEMP" && sha256sum -c "$ARTIFACTS/tailfollow-baseline.sha256") ||
    die "Merged feature source differs from the reviewed V5 inputs. No feature patch applied."
git -C "$FEATURE_TEMP" apply --check "$FEATURE_PATCH" ||
    die "TailFollow patch does not apply cleanly to the exact merge."
git -C "$FEATURE_TEMP" apply "$FEATURE_PATCH" ||
    die "TailFollow patch application failed in verification directory."
(cd "$FEATURE_TEMP" && sha256sum -c "$ARTIFACTS/tailfollow-patched.sha256") ||
    die "Patched content differs from the reviewed feature output."
if (cd "$SRC" && sha256sum -c "$ARTIFACTS/tailfollow-baseline.sha256" >/dev/null 2>&1); then
    cp "$FEATURE_TEMP/widgets/mainwindow.cpp" "$SRC/widgets/mainwindow.cpp"
    cp "$FEATURE_TEMP/widgets/mainwindow.ui" "$SRC/widgets/mainwindow.ui"
    echo "TailFollow patch applied to isolated V6 source."
elif (cd "$SRC" && sha256sum -c "$ARTIFACTS/tailfollow-patched.sha256" >/dev/null 2>&1); then
    echo "TailFollow patch already present and exactly verified."
else
    die "V6 source has unknown/mixed feature edits; refusing to overwrite. Rename or move only the V6 source directory and rerun."
fi
(cd "$SRC" && sha256sum -c "$ARTIFACTS/tailfollow-patched.sha256") ||
    die "V6 TailFollow sources did not match verified output."
rm -rf -- "$FEATURE_TEMP"
echo "Verified new feature files, including preserved official repeat-73 change."
printf '%s\n' "Fixed caller: $caller_file" "Callee (unchanged merged blob): $merged_snr_blob" \
    "OpenMP: enabled (same as V1)" "Decoder-only: $DECODER_ONLY" > "$ARTIFACTS/FT8-fix-variant.txt"
# The TCI patch was reverse-verified by the resume script; validate that none
# of its three committed files were altered in the compatibility build copy.
for file in Configuration.cpp Transceiver/TCITransceiver.cpp Transceiver/TransceiverFactory.cpp; do
    git -C "$cache" show "$PR_SHA:$file" | cmp - "$SRC/$file" || die "TCI source mismatch: $file"
done
printf '%s\n%s\n%s\n%s\n%s\n' "$REPO_URL" "$PR_SHA" "$spud" "$official" "$expected" > "$ARTIFACTS/source.txt"
echo "Verified combined V6 source, V5 decoder fix, TailFollow and unchanged TCI files."

# Hamlib
# ---------------------------------------------------------------------------

if [[ "$HAMLIB_REF" == Hamlib-4.7 && "$REBUILD_HAMLIB" != 1 && -s "$HAM_PREFIX/lib/libhamlib.a" && -f "$HAM_PREFIX/lib/pkgconfig/hamlib.pc" && -f "$HAM_PREFIX/.wsjtz-hamlib-source-commit" ]] && grep -q '^74c1043f0046' "$HAM_PREFIX/.wsjtz-hamlib-source-commit"; then
    HAM_NEEDS_BUILD=0
    HAM_COMMIT=$(cat "$HAM_PREFIX/.wsjtz-hamlib-source-commit")
    HAM_MODE=static-ucrt64-serial-no-readline-v2
    echo "Reusing previous static Hamlib build."
else
step "Cloning/updating Hamlib"

# Hamlib upstream warns that master is the Hamlib 5 development line and may
# be incompatible with applications that have not explicitly adopted it.
# Use the stable Hamlib-4.7 branch by default.
if [[ ! -d "$HAM_SRC/.git" ]]; then
    rm -rf "$HAM_SRC"
    git clone https://github.com/Hamlib/Hamlib.git "$HAM_SRC"
fi

# bootstrap/autoreconf may modify generated macro files.  Reset those changes
# before switching/updating the requested Hamlib ref.
git -C "$HAM_SRC" reset --hard HEAD
git -C "$HAM_SRC" clean -fd
git -C "$HAM_SRC" fetch --prune --tags origin

if git -C "$HAM_SRC" show-ref --verify --quiet "refs/remotes/origin/$HAMLIB_REF"; then
    git -C "$HAM_SRC" checkout -B "$HAMLIB_REF" "origin/$HAMLIB_REF"
elif git -C "$HAM_SRC" rev-parse --verify --quiet "$HAMLIB_REF^{commit}" >/dev/null; then
    git -C "$HAM_SRC" checkout --detach "$HAMLIB_REF"
else
    # Try fetching an explicitly named branch/tag that was not present in the
    # initial ref advertisement.
    git -C "$HAM_SRC" fetch origin "$HAMLIB_REF"
    if git -C "$HAM_SRC" show-ref --verify --quiet "refs/remotes/origin/$HAMLIB_REF"; then
        git -C "$HAM_SRC" checkout -B "$HAMLIB_REF" "origin/$HAMLIB_REF"
    else
        git -C "$HAM_SRC" checkout --detach FETCH_HEAD
    fi
fi

HAM_COMMIT="$(git -C "$HAM_SRC" rev-parse HEAD)"
HAM_STAMP="$HAM_PREFIX/.wsjtz-hamlib-source-commit"
HAM_MODE_STAMP="$HAM_PREFIX/.wsjtz-hamlib-build-mode"
HAM_MODE="static-ucrt64-serial-no-readline-v2"
HAM_NEEDS_BUILD=1

echo "Hamlib ref    : $HAMLIB_REF"
echo "Hamlib commit : ${HAM_COMMIT:0:12}"
echo "Hamlib mode   : static library, serial make (-j1)"

# v1.6 intentionally requires the static archive.  Older v1.5 and earlier
# prefixes used the DLL/shared build and must be rebuilt once.
if [[ "$REBUILD_HAMLIB" != "1" \
      && -f "$HAM_PREFIX/lib/pkgconfig/hamlib.pc" \
      && -f "$HAM_PREFIX/lib/libhamlib.a" \
      && -f "$HAM_STAMP" \
      && -f "$HAM_MODE_STAMP" ]]; then

    HAM_BUILT_COMMIT="$(tr -d '\r\n' < "$HAM_STAMP")"
    HAM_BUILT_MODE="$(tr -d '\r\n' < "$HAM_MODE_STAMP")"

    if [[ "$HAM_BUILT_COMMIT" == "$HAM_COMMIT" \
          && "$HAM_BUILT_MODE" == "$HAM_MODE" ]]; then
        HAM_NEEDS_BUILD=0
    fi
fi

fi
if [[ "$HAM_NEEDS_BUILD" == "1" ]]; then
    step "Building Hamlib (stable 4.7 / static / serial)"

    echo "This build intentionally avoids Hamlib's shared-DLL resource path."
    echo "Hamlib make parallelism is fixed at: $HAMLIB_JOBS"
    echo

    # Remove both the build and install prefix so a previous DLL/shared build
    # cannot leak stale libraries or pkg-config metadata into this build.
    rm -rf "$HAM_BUILD" "$HAM_PREFIX"
    mkdir -p "$HAM_BUILD" "$HAM_PREFIX"

    pushd "$HAM_SRC" >/dev/null
    ./bootstrap
    popd >/dev/null

    pushd "$HAM_BUILD" >/dev/null

    export PKG_CONFIG_PATH="/ucrt64/lib/pkgconfig:/ucrt64/share/pkgconfig${PKG_CONFIG_PATH:+:$PKG_CONFIG_PATH}"
    export CPPFLAGS="-I/ucrt64/include ${CPPFLAGS:-}"
    export LDFLAGS="-L/ucrt64/lib ${LDFLAGS:-}"

    # This follows the long-standing WSJT-X Windows recipe: static Hamlib,
    # no C++ binding, and WinRadio disabled.  In particular, --disable-shared
    # avoids producing libhamlib-*.dll and its Windows version_dll.rc resource.
    # CI run 51846590421 detected -ledit without Readline headers.
    # Hamlib uses Readline only for optional rigctl/rotctl interactive input.
    # Keep the full Hamlib build and USB backends; explicitly disable that option.
    "$HAM_SRC/configure" --help > "$HAM_BUILD/configure-help.txt"
    grep -Fq -- "--without-readline" "$HAM_BUILD/configure-help.txt" ||
        die "Pinned Hamlib configure does not advertise --without-readline."

    "$HAM_SRC/configure" \
        --prefix="$HAM_PREFIX" \
        --disable-shared \
        --enable-static \
        --without-cxx-binding \
        --without-readline \
        --disable-winradio 2>&1 | tee "$HAM_BUILD/configure-output.txt"

    # Confirm the option really took effect before spending time compiling.
    grep -Eq "^[[:space:]]*With Readline support[[:space:]]+no[[:space:]]*$" "$HAM_BUILD/configure-output.txt" ||
        die "Hamlib configure did not confirm disabled Readline support."
    echo "Hamlib Readline disabled: verified."

    # Autotools/libtool can deadlock or leave orphaned shell processes on
    # Windows when highly parallel.  Hamlib is small relative to WSJT-Z, so
    # use one job here and reserve user-selected parallelism for Ninja later.
    make -j"$HAMLIB_JOBS"
    make install

    popd >/dev/null

    [[ -f "$HAM_PREFIX/lib/libhamlib.a" ]] || \
        die "Static Hamlib archive was not created: $HAM_PREFIX/lib/libhamlib.a"

    echo "$HAM_COMMIT" > "$HAM_STAMP"
    echo "$HAM_MODE" > "$HAM_MODE_STAMP"
else
    step "Reusing existing Hamlib build"
    echo "Static Hamlib prefix already matches:"
    echo "  ref    : $HAMLIB_REF"
    echo "  commit : ${HAM_COMMIT:0:12}"
    echo "  mode   : $HAM_MODE"
    echo "Use PowerShell switch -RebuildHamlib to force a rebuild."
fi

[[ -f "$HAM_PREFIX/lib/pkgconfig/hamlib.pc" ]] || \
    die "Hamlib prefix is missing hamlib.pc: $HAM_PREFIX/lib/pkgconfig/hamlib.pc"

[[ -f "$HAM_PREFIX/lib/libhamlib.a" ]] || \
    die "Hamlib prefix is missing the static archive: $HAM_PREFIX/lib/libhamlib.a"

export PATH="$HAM_PREFIX/bin:/ucrt64/bin:/usr/bin:$PATH"
export PKG_CONFIG_PATH="$HAM_PREFIX/lib/pkgconfig:/ucrt64/lib/pkgconfig:/ucrt64/share/pkgconfig"

echo "Hamlib version: $(pkg-config --modversion hamlib)"
echo "Hamlib library: $HAM_PREFIX/lib/libhamlib.a"

# ---------------------------------------------------------------------------
# Preserve the repository's GitHub Actions workflows beside our build output.
# WSJT-Z Combined may rename or split workflows over time, so snapshot every YAML file
# and extract Windows/toolchain-related hints from the complete set.
WORKFLOW_DIR="$SRC/.github/workflows"
WORKFLOW_SNAPSHOT_DIR="$ARTIFACTS/upstream-workflows"
WORKFLOW_HINTS="$ARTIFACTS/upstream-workflow-hints.txt"

rm -rf "$WORKFLOW_SNAPSHOT_DIR"
mkdir -p "$WORKFLOW_SNAPSHOT_DIR"

if [[ -d "$WORKFLOW_DIR" ]]; then
    step "Reading repository GitHub Actions workflows"

    shopt -s nullglob
    workflow_files=("$WORKFLOW_DIR"/*.yml "$WORKFLOW_DIR"/*.yaml)

    if (( ${#workflow_files[@]} > 0 )); then
        for workflow in "${workflow_files[@]}"; do
            cp -f "$workflow" "$WORKFLOW_SNAPSHOT_DIR/"
        done

        {
            echo "WSJT-Z Combined upstream workflow build/toolchain hints"
            echo "Repository: $REPO_URL"
            echo "Branch: $BUILD_BRANCH"
            echo "Commit: $PR_SHA"
            echo
            for workflow in "${workflow_files[@]}"; do
                echo "===== $(basename "$workflow") ====="
                grep -nEi 'windows|JTSDK|cmake|ninja|mingw|msys|gcc|gfortran|dumpcpp|omnirig|hamlib|fftw|portaudio|openssl|nsis|package|cpack|qt5|activeqt' \
                    "$workflow" || true
                echo
            done
        } > "$WORKFLOW_HINTS"

        echo "Workflow snapshots:"
        echo "  $WORKFLOW_SNAPSHOT_DIR"
        echo "Extracted build hints:"
        echo "  $WORKFLOW_HINTS"

        if grep -qi 'JTSDK' "${workflow_files[@]}" 2>/dev/null; then
            echo "At least one upstream workflow references JTSDK."
            echo "This local script retains the proven MSYS2 build path while"
            echo "recording upstream CI details for comparison."
        fi
    else
        echo "NOTE: .github/workflows exists, but contains no YAML workflow files."
    fi
    shopt -u nullglob
else
    echo "NOTE: No .github/workflows directory found at this commit."
fi

# ---------------------------------------------------------------------------
# Static Hamlib Windows link compatibility
# ---------------------------------------------------------------------------

# Hamlib is consumed upstream through the imported target Hamlib::Hamlib,
# principally as a transitive dependency of the static wsjt_qt target.
# When Hamlib itself is static, its Windows OS libraries must travel with that
# imported target.  Adding the libraries directly to wsjtx can place them
# BEFORE libhamlib.a, which fails with GNU/MinGW's left-to-right archive scan.
#
# Model the dependency correctly by extending Hamlib::Hamlib's interface.
# CMake will then emit the OS libraries as dependencies of Hamlib itself.
WSJTZ_CMAKE="$SRC/CMakeLists.txt"
WSJTZ_LINK_MARKER="# BEGIN local static Hamlib Windows interface dependencies (Build-WSJT-Z Combined v2.0)"

if [[ ! -f "$WSJTZ_CMAKE" ]]; then
    die "Top-level WSJT-Z Combined CMakeLists.txt was not found: $WSJTZ_CMAKE"
fi

if ! grep -Fq "$WSJTZ_LINK_MARKER" "$WSJTZ_CMAKE"; then
    # Restore the pristine checkout after this build, including normal errors.
    cp "$WSJTZ_CMAKE" "$WORK/CMakeLists.combined-v6-tailfollow.original"
    trap 'cp "$WORK/CMakeLists.combined-v6-tailfollow.original" "$WSJTZ_CMAKE"' EXIT
    cat >> "$WSJTZ_CMAKE" <<'WSJTZ_STATIC_HAMLIB_LINK'

# BEGIN local static Hamlib Windows interface dependencies (Build-WSJT-Z Combined v2.0)
# Added by the local build script after the upstream checkout is updated.
if (MINGW AND TARGET Hamlib::Hamlib)
  set_property (TARGET Hamlib::Hamlib APPEND PROPERTY
    INTERFACE_LINK_LIBRARIES
      ws2_32
      iphlpapi
      winmm
      advapi32
      kernel32
  )
endif ()
# END local static Hamlib Windows interface dependencies
WSJTZ_STATIC_HAMLIB_LINK
fi

step "Verifying MinGW FFTW thread support"
mkdir -p "$BUILD"
fft_dll=/ucrt64/bin/libfftw3f_threads-3.dll
[[ -s "$fft_dll" && -s /ucrt64/lib/libfftw3f_threads.dll.a ]] ||
    die "Missing FFTW thread DLL or import library. Repair mingw-w64-ucrt-x86_64-fftw."
cat > "$BUILD/check-fftw.c" <<'PROBE'
extern int fftwf_init_threads(void);
extern void fftwf_plan_with_nthreads(int);
extern void fftwf_cleanup_threads(void);
int main(void) {
  if (!fftwf_init_threads()) return 1;
  fftwf_plan_with_nthreads(2);
  fftwf_cleanup_threads();
  return 0;
}
PROBE
gcc "$BUILD/check-fftw.c" -o "$BUILD/check-fftw.exe" -lfftw3f_threads -lfftw3f ||
    die "Unable to link FFTW thread functions."
"$BUILD/check-fftw.exe" || die "FFTW thread runtime check failed."
rm -f "$BUILD/check-fftw.exe" "$BUILD/check-fftw.c"
# This project's FindFFTW3 skips the separate threads library on Windows.
# Set the full list before creating any consumers, including MAP65.
if ! grep -Fq '# PR175 r4 FFTW' "$WSJTZ_CMAKE"; then
    if ! trap -p EXIT | grep -q 'CMakeLists.combined-v6-tailfollow.original'; then
        cp "$WSJTZ_CMAKE" "$WORK/CMakeLists.combined-v6-tailfollow.original"
        trap 'cp "$WORK/CMakeLists.combined-v6-tailfollow.original" "$WSJTZ_CMAKE"' EXIT
    fi
    cat > "$BUILD/pr175-fft.cmake" <<'FFT_BLOCK'
# PR175 r4 FFTW
if (MINGW)
  # Some fork versions already discover the separate thread import library.
  if (NOT "${FFTW3_LIBRARIES}" MATCHES "fftw3f_threads")
    list (INSERT FFTW3_LIBRARIES 0 fftw3f_threads)
  endif ()
  install (FILES "${PR175_FFT_DLL}" DESTINATION "${CMAKE_INSTALL_BINDIR}" COMPONENT runtime)
endif ()
FFT_BLOCK
    sed -i "/^find_package (FFTW3 COMPONENTS single threads REQUIRED)/r $BUILD/pr175-fft.cmake" "$WSJTZ_CMAKE"
    grep -Fq '# PR175 r4 FFTW' "$WSJTZ_CMAKE" || die "Could not extend FFTW library list."
fi
# End FFTW setup
echo
echo "Static Hamlib Windows interface libraries:"
echo "  ws2_32 iphlpapi winmm advapi32 kernel32"

# ---------------------------------------------------------------------------
# Configure
# ---------------------------------------------------------------------------

step "Configuring WSJT-Z Combined (Release / x64)"

mkdir -p "$BUILD" "$INSTALL"

# Use the MinGW Fortran compiler explicitly. Windows installations with
# Intel oneAPI may otherwise select ifx from the inherited environment.
GFORTRAN_PATH="$(command -v gfortran)"
if [[ "$GFORTRAN_PATH" != *.exe && -x "${GFORTRAN_PATH}.exe" ]]; then
    GFORTRAN_PATH="${GFORTRAN_PATH}.exe"
fi
GFORTRAN_WIN="$(cygpath -am "$GFORTRAN_PATH")"
[[ -x "$GFORTRAN_PATH" ]] || die "Cannot execute MinGW gfortran: $GFORTRAN_PATH"
case "$GFORTRAN_WIN" in
    */ucrt64/bin/gfortran*.exe) ;;
    *) die "Expected gfortran under the MSYS2 ucrt64 toolchain, got $GFORTRAN_WIN" ;;
esac

# CMake cannot safely switch compilers inside an existing configuration.
# --fresh removes CMakeCache.txt and CMakeFiles, including their object files,
# only when the compiler differs or the previous configuration was incomplete.
CMAKE_CACHE="$BUILD/CMakeCache.txt"
FRESH_ARGS=()
if [[ -f "$CMAKE_CACHE" || -d "$BUILD/CMakeFiles" ]]; then
    CACHED_FORTRAN="$(sed -n 's/^CMAKE_Fortran_COMPILER:[^=]*=//p' "$CMAKE_CACHE" 2>/dev/null | head -n 1 || true)"
    CACHED_FORTRAN_WIN=""
    if [[ -n "$CACHED_FORTRAN" && "$CACHED_FORTRAN" != *NOTFOUND* ]]; then
        CACHED_FORTRAN_WIN="$(cygpath -am "$CACHED_FORTRAN" 2>/dev/null || true)"
    fi
    if [[ "${CACHED_FORTRAN_WIN,,}" != "${GFORTRAN_WIN,,}" ]]; then
        echo "Refreshing incompatible or incomplete CMake configuration."
        echo "  Cached Fortran: ${CACHED_FORTRAN:-unset}"
        FRESH_ARGS+=(--fresh)
    fi
fi
echo "Fortran compiler: $GFORTRAN_WIN"

CMAKE_ARGS=(
    "${FRESH_ARGS[@]}"
    -S "$SRC"
    -B "$BUILD"
    -G Ninja

    # v1.6 changes Hamlib from the old shared Hamlib-5 development build to
    # a static Hamlib-4.7 build. Purge any cached Hamlib discovery variables
    # so CMake cannot retain a now-deleted DLL/import-library path.
    "-UHamlib_*"
    "-UHAMLIB_*"

    -DCMAKE_BUILD_TYPE=Release
    "-DPR175_FFT_DLL:FILEPATH=$(cygpath -am "$fft_dll")"
    "-DCMAKE_DISABLE_FIND_PACKAGE_OpenMP:BOOL=OFF"
    # The Windows MAP65 sources contain legacy external Fortran calls whose
    # argument types/ranks do not exactly match their old implicit interfaces.
    # GCC/gfortran 10+ treats those mismatches as hard errors by default.
    # -fallow-argument-mismatch restores the compatibility behavior needed by
    # this inherited WSJT-X/MAP65 code without modifying upstream source files.
    "-DCMAKE_Fortran_COMPILER:FILEPATH=$GFORTRAN_WIN"
    "-DCMAKE_Fortran_FLAGS=-fallow-argument-mismatch"

    "-DCMAKE_PREFIX_PATH=/ucrt64;$HAM_PREFIX"
    "-DCMAKE_INSTALL_PREFIX=$INSTALL"
    -DWSJT_SKIP_MANPAGES=ON
    -DWSJT_GENERATE_DOCS=OFF
    -DWSJT_BUILD_UTILS=ON
    "-DDUMPCPP:FILEPATH=$DUMPCPP_WIN"
    "-DDUMPCPP_Executable:FILEPATH=$DUMPCPP_WIN"
    "-DHamlib_ROOT=$HAM_PREFIX"
)

if [[ -n "$OMNIRIG_TLB" ]]; then
    CMAKE_ARGS+=("-DOMNIRIG_TYPE_LIB=$OMNIRIG_TLB")
fi

echo "Fortran compatibility: -fallow-argument-mismatch"
echo "  Required for legacy MAP65 code with modern gfortran (10+)."
echo "Qt ActiveQt dumpcpp: $DUMPCPP_WIN"
echo "  Passing DUMPCPP_Executable explicitly for OmniRig source generation."

cmake "${CMAKE_ARGS[@]}"

# CMake's QtAxMacros consumes DUMPCPP_Executable when it creates the custom
# OmniRig wrapper-generation command. Validate the generated cache now rather
# than discovering a NOTFOUND placeholder after compilation has started.
CMAKE_CACHE="$BUILD/CMakeCache.txt"
[[ -f "$CMAKE_CACHE" ]] || die "CMake configuration did not produce CMakeCache.txt."

DUMPCPP_CACHE_LINE="$(grep -E '^DUMPCPP_Executable(:[^=]*)?=' "$CMAKE_CACHE" | tail -n 1 || true)"

if [[ -z "$DUMPCPP_CACHE_LINE" || "$DUMPCPP_CACHE_LINE" == *NOTFOUND* ]]; then
    echo
    echo "CMake did not retain a usable DUMPCPP_Executable cache value."
    echo "Reconfiguring once with an explicit FILEPATH cache entry..."

    cmake \
        -S "$SRC" \
        -B "$BUILD" \
        "-DDUMPCPP_Executable:FILEPATH=$DUMPCPP_WIN" \
        "-DDUMPCPP:FILEPATH=$DUMPCPP_WIN"

    DUMPCPP_CACHE_LINE="$(grep -E '^DUMPCPP_Executable(:[^=]*)?=' "$CMAKE_CACHE" | tail -n 1 || true)"
fi

if [[ -z "$DUMPCPP_CACHE_LINE" || "$DUMPCPP_CACHE_LINE" == *NOTFOUND* ]]; then
    echo
    echo "Relevant CMake cache entries:"
    grep -Ei 'DUMPCPP|OmniRig' "$CMAKE_CACHE" || true
    die "CMake still reports DUMPCPP_Executable as NOTFOUND."
fi

echo "CMake dumpcpp cache:"
echo "  $DUMPCPP_CACHE_LINE"

# Also inspect Ninja's live generated rules for the exact failure seen in v1.3.
# Avoid recursively scanning old configure logs, which may legitimately retain
# text from an earlier failed attempt.
if grep -qs 'DUMPCPP_Executable-NOTFOUND' "$BUILD/build.ninja" 2>/dev/null; then
    die "build.ninja still contains DUMPCPP_Executable-NOTFOUND."
fi
if [[ -f "$BUILD/CMakeFiles/rules.ninja" ]]    && grep -qs 'DUMPCPP_Executable-NOTFOUND' "$BUILD/CMakeFiles/rules.ninja"; then
    die "rules.ninja still contains DUMPCPP_Executable-NOTFOUND."
fi

grep -q 'wsjt_fort_omp.dir' "$BUILD/build.ninja" || die "OpenMP Fortran target missing."
# Verify the actual generated wsjtx linker command, not just build.ninja text.
# GNU/MinGW archive resolution is left-to-right, so libhamlib.a must occur
# before its Windows dependencies (especially -lws2_32).
WSJTX_LINK_CMD="$(
    ninja -C "$BUILD" -t commands wsjtx 2>/dev/null \
      | grep -E '(^|[[:space:]])[^[:space:]]*(c\+\+|g\+\+)(\.exe)?[[:space:]].*-o[[:space:]]+wsjtx\.exe([[:space:]]|$)' \
      | tail -n 1 || true
)"

if [[ -z "$WSJTX_LINK_CMD" ]]; then
    # Ninja on Windows may wrap the compiler in cmd.exe; use a broader fallback.
    WSJTX_LINK_CMD="$(
        ninja -C "$BUILD" -t commands wsjtx 2>/dev/null \
          | grep -F ' -o wsjtx.exe ' \
          | tail -n 1 || true
    )"
fi

[[ -n "$WSJTX_LINK_CMD" ]] || die "Could not inspect the generated wsjtx linker command."

for hamlib_win_lib in ws2_32 iphlpapi winmm; do
    if [[ "$WSJTX_LINK_CMD" != *"-l${hamlib_win_lib}"* ]]; then
        die "Generated wsjtx link command is missing -l${hamlib_win_lib}"
    fi
done

if [[ "$WSJTX_LINK_CMD" != *"libhamlib.a"* ]]; then
    die "Generated wsjtx link command does not contain static libhamlib.a"
fi

if ! printf '%s\n' "$WSJTX_LINK_CMD" | awk '
{
    h = index($0, "libhamlib.a")
    w = index(substr($0, h + 1), "-lws2_32")
    exit !(h > 0 && w > 0)
}'; then
    echo
    echo "Generated wsjtx link command:"
    echo "$WSJTX_LINK_CMD"
    echo
    die "Static Hamlib link order is wrong: -lws2_32 must appear AFTER libhamlib.a."
fi

echo "Static Hamlib Windows link-order verification: PASS"
echo "  libhamlib.a appears before -lws2_32"

# ---------------------------------------------------------------------------
# Compile and stage
# ---------------------------------------------------------------------------

step "Verifying restored OpenMP targets"
grep -q 'wsjt_fort_omp.dir' "$BUILD/build.ninja" || die "OpenMP Fortran build target missing."
ninja -C "$BUILD" -t commands jt9 > "$BUILD/jt9-openmp-commands.txt"
grep -Fq 'libwsjt_fort_omp.a' "$BUILD/jt9-openmp-commands.txt" || die "jt9 is not using the OpenMP Fortran library."
echo "OpenMP target and jt9 linkage verified."
for fft_target in jt9 m65; do
    ninja -C "$BUILD" -t commands "$fft_target" > "$BUILD/$fft_target-commands.txt"
    grep -Fq 'fftw3f_threads' "$BUILD/$fft_target-commands.txt" ||
        die "Missing FFTW thread linkage in $fft_target."
done
echo "Verified FFTW thread library in jt9 and m65."
if [[ "$DECODER_ONLY" == 1 ]]; then
    step "Compiling only the JT9 decoder (V5 argument fix)"
    cmake --build "$BUILD" --target jt9 --parallel "$JOBS" -- -k 0
    [[ -s "$BUILD/jt9.exe" ]] || die "V5 JT9 executable is missing."
    # Guard against mixing a newly updated MinGW runtime with V1's old DLLs.
    objdump -p "$BUILD/jt9.exe" > "$ARTIFACTS/jt9-v5-pe-info.txt"
    while IFS= read -r dll; do
        if [[ -f "/ucrt64/bin/$dll" ]]; then
            [[ -f "$V1_STAGE/bin/$dll" ]] ||
                die "V1 staged dependency $dll is missing; run a full V5 build instead."
            cmp -s "/ucrt64/bin/$dll" "$V1_STAGE/bin/$dll" ||
                die "V1 staged dependency $dll differs from the build toolchain; run a full V5 build instead."
        fi
    done < <(awk '/DLL Name:/ {sub(/\r$/, "", $3); print $3}' "$ARTIFACTS/jt9-v5-pe-info.txt")
    step "Staging V1 application with V5 JT9 (no installer)"
    rm -rf "$INSTALL"
    mkdir -p "$INSTALL"
    cp -a "$V1_STAGE/." "$INSTALL/"
    cp -f "$BUILD/jt9.exe" "$INSTALL/bin/jt9.exe"
    cmp -s "$V1_STAGE/bin/wsjtx.exe" "$INSTALL/bin/wsjtx.exe" ||
        die "V1 GUI must be unchanged in decoder-only fix staging."
    sha256sum "$V1_STAGE/bin/jt9.exe" "$INSTALL/bin/jt9.exe" "$INSTALL/bin/wsjtx.exe" > "$ARTIFACTS/executable-sha256.txt"
    echo "V5 fix staged. Original V1 binaries untouched; only candidate jt9.exe replaced."
else
    step "Compiling complete WSJT-Z Combined v6-tailfollow"
    cmake --build "$BUILD" --parallel "$JOBS" -- -k 0
    step "Installing to staging directory"
    rm -rf "$INSTALL"
    cmake --install "$BUILD"
fi
APP="$(find "$INSTALL" -type f -iname 'wsjtx.exe' -print -quit)"
[[ -n "$APP" ]] || die "No WSJT executable in $INSTALL"
[[ -s "$(dirname "$APP")/libfftw3f_threads-3.dll" ]] || die "FFTW thread DLL missing from staged application."
echo "Staged executable: $(cygpath -w "$APP")"

# ---------------------------------------------------------------------------
# Create NSIS installer
# ---------------------------------------------------------------------------

if [[ "$NO_PACKAGE" != "1" ]]; then
    step "Creating NSIS Windows installer"

    mkdir -p "$BUILD/pr175-package"
    rm -f "$BUILD"/pr175-package/*.exe "$ARTIFACTS"/*.exe

    (cd "$BUILD" && cpack -G NSIS -B "$BUILD/pr175-package")

    shopt -s nullglob
    packages=("$BUILD"/pr175-package/*.exe)

    if (( ${#packages[@]} == 0 )); then
        die "No installer found in $BUILD/pr175-package"
    else
        for package in "${packages[@]}"; do
            name="$(basename "$package" .exe)"
            cp -f "$package" "$ARTIFACTS/${name}-combined-v6-tailfollow.exe"
        done
    fi
    shopt -u nullglob
fi

# ---------------------------------------------------------------------------
# Summary
# ---------------------------------------------------------------------------

step "BUILD COMPLETE"

echo "Source:"
echo "  $SRC"
echo
echo "Build directory:"
echo "  $BUILD"
echo
echo "Installed/staged application:"
echo "  $INSTALL"

if [[ "$NO_PACKAGE" != "1" ]]; then
    echo
    echo "Installer output:"
    echo "  $ARTIFACTS"

    shopt -s nullglob
    final_packages=("$ARTIFACTS"/*.exe)
    if (( ${#final_packages[@]} > 0 )); then
        echo
        for package in "${final_packages[@]}"; do
            echo "  $(cygpath -w "$package")"
        done
    fi
    shopt -u nullglob
fi

echo
echo "Windows workspace:"
echo "  $(cygpath -w "$WORK")"
echo
if [[ -d "$WORKFLOW_SNAPSHOT_DIR" ]]; then
    echo "Upstream workflow snapshots:"
    echo "  $(cygpath -w "$WORKFLOW_SNAPSHOT_DIR")"
    if [[ -f "$WORKFLOW_HINTS" ]]; then
        echo "Workflow hints:"
        echo "  $(cygpath -w "$WORKFLOW_HINTS")"
    fi
    echo
fi
'@

Write-Step "Building WSJT-Z Combined v6 (Auto Call tail-follow + FT8 fix)"

$env:MSYSTEM = 'UCRT64'
$env:CHERE_INVOKING = '1'
$env:MSYS2_PATH_TYPE = 'inherit'

$buildPayload = $buildPayload -replace "`r", ""
$payloadFile = Join-Path $Workspace 'build-combined-47141a2-v6-tailfollow.sh'
[System.IO.File]::WriteAllText($payloadFile, $buildPayload, [System.Text.UTF8Encoding]::new($false))
& $script:BashExe --login ($payloadFile.Replace('\','/'))
$buildExitCode = $LASTEXITCODE

if ($buildExitCode -ne 0) {
    throw "WSJT-Z Combined build failed with exit code $buildExitCode. See $Workspace\build-combined-47141a2-v6-tailfollow.log"
}

Write-Host ""
Write-Host "Build completed successfully."
Write-Host "Workspace: $Workspace"
Write-Host ""
Write-Host "Log: $Workspace\build-combined-47141a2-v6-tailfollow.log"
Write-Host "Application: $Workspace\install\wsjtz-combined-47141a2-v6-tailfollow"
if (-not $NoPackage) {
    Write-Host "Installer: $Workspace\artifacts\wsjtz-combined-47141a2-v6-tailfollow"
}
