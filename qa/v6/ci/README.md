# V6 Windows CI pilot — UCRT64 migration (2026-12-25)

## First hosted run: diagnosis
Run [51841395919](https://github.com/jamesskala/wsjt-z/actions/runs/51841395919) on commit 396c06cd9369b32c9a850d088c80dc27fac20787 failed before application compilation. Checkout, setup-msys2, the OmniRig TLB download and diagnostic artifact upload succeeded. The original recipe requested MINGW64 packages no longer returned by the runner's repository: fortran, boost, fftw, libusb, libsamplerate and several Qt5 packages. No GUI, decoder, policy, or radio test result can be inferred from that run.

MSYS2's [October 24, 2026 deprecation update](https://www.msys2.org/news/) recommends migrating MINGW64 GitHub Actions workflows to UCRT64 or CLANG64. UCRT64 retains the GCC/Fortran toolchain family, and the MSYS2 catalog lists UCRT64 [Fortran](https://packages.msys2.org/packages/mingw-w64-ucrt-x86_64-gcc-fortran), [Qt5 ActiveQt](https://packages.msys2.org/packages/mingw-w64-ucrt-x86_64-qt5-activeqt), and [NSIS](https://packages.msys2.org/packages/mingw-w64-ucrt-x86_64-nsis) packages.

## Correction
- Change setup-msys2 to UCRT64 on the existing dedicated ci/combined-v6 branch.
- Keep the original validated local V6 recipe at qa/v6/Build-WSJT-Z-Combined-v6-TailFollow.ps1 byte-for-byte unchanged.
- Add a CI-only derivative, Build-WSJT-Z-Combined-v6-UCRT64.ps1, with native package prefix mingw-w64-ucrt-x86_64-, UCRT64 shell and /ucrt64 paths, and a distinct Hamlib stamp. Check the required native packages with pacman -Si before attempting installation and reject incorrect compiler/tool paths. Rebuild static Hamlib from the same requested revision, without reusing local or legacy artifacts.
- Verify both recipe hashes and the existing policy harness hash. No C++/Fortran application feature changes; same merge, same original authors, same V6 feature and FT8 patches.
- Keep the CI-only branch trigger and permissions. Archive handling, parent commits and all other branches remain unchanged.
- Label installer and artifacts UCRT64 CI candidate, use separate runner-temporary directories, and upload diagnostics on failure. Include original and actual CI recipes, source archives, dependency inventory (on successful build), checksums, and simulated policy evidence with successful artifacts.

## Limits and acceptance
This is a toolchain migration, not a bit-identical recreation of the locally tested MINGW64 build. Never copy individual UCRT64 DLLs/executables into the existing MINGW64 installation or reuse the latter's static libraries. The runner must build and stage the entire application from scratch. Current MSYS2 package versions can change. First confirm package preflight, full GUI/JT9 compile and packaging, required binary/FFTW and OpenMP checks, and all 34 simulated TailFollow policy cases. Then use a separate test installation/profile to validate startup, FT8/FT4 receiving and decoding, multithreaded FT8, Auto Call TailFollow on/off, Hold Tx Freq, repeated RR73/73, and rig/PTT/TCI behavior in an attended test. No RF or actual GUI testing happens on GitHub Actions.

The new recipe is guarded to run only on the dedicated hosted CI branch. A local MINGW64 V6 build is still the currently validated candidate. Do not change the default branch, feature branches, original creators' credits, or upstream workflows for this CI fix. No automated release or pull request is created. Review source and license obligations before general distribution.

AI-assisted implementation (ChatGPT); operator requirements, integration and QA by jamesskala. Existing upstream WSJT-X, SQ9FVE, and SpudGunMan history and copyright notices are retained.
