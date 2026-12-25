# V6 Windows GitHub Actions pilot

AI-assisted implementation; operator requirements, integration and testing. Existing upstream WSJT-X/WSJT-Z/SpudGunMan contributor history, copyright and GPL notices remain intact.

The dedicated branch deliberately archives the inherited executable YAML workflows byte-for-byte under qa/v6/ci-archive/workflows to avoid running unrelated upstream jobs when the CI branch is pushed. They remain at their original paths in every other branch. The default branch, feature branches and combined/v6 are untouched. This CI branch is not an upstream PR branch.

The new workflow runs on a standard GitHub-hosted Windows 2025 x64 runner on pushes to ci/combined-v6, with a read-only contents token and no persisted checkout credentials. It does not run on pull requests, schedules, other repositories or other branches. Manual dispatch is available only once the workflow is also present on the default branch; no default-branch change is made by this package. Re-run a previous workflow run if needed.

The runner checks out full history to source, runs the exact validated V6 builder with the pinned 47141a2 merge/parents, and checks its SHA-256 plus the policy harness hash. The pilot intentionally will not build arbitrary future application modifications: new application source outside the CI paths fails validation. It requests Hamlib commit prefix 74c1043f0046 (from the user's build log; full commit recorded during CI) and current MSYS2/MINGW64 dependencies. Microsoft-hosted runner images, Qt/MinGW packages and action version tags may change; actual versions and hashes are recorded. This is a first reproducibility pilot, not proof of bit-for-bit binary identity.

On success, the candidate artifact includes the installer, SHA256SUMS.txt, source archives (staged source snapshot, pristine merge, Hamlib), exact build recipe and QA evidence. Build recipe documents the temporary static-Hamlib CMake edit which the builder reverses at exit. Build inputs include externally obtained OmniRig type-library data (recorded hash; not bundled separately) and MSYS2 system dependencies. The artifact is an unofficial test candidate, not an official release. Review corresponding-source and dependency-license obligations before distributing binaries more broadly.

The independent diagnostic artifact is uploaded on successful and failed runs where available. It includes the full V6 build log, package inventory, provenance and harness results. A successful result proves the hosted build and the 34 mocked policy scenarios, NOT GUI behavior, actual FT8/FT4 radio decoding, CAT/TCI operation, PTT behavior or real-world QSO handling. Continue attended runtime testing on the candidate. No signed release, tagging or automatic publication is attempted.

Official reference:
- https://github.com/msys2/setup-msys2
- https://github.com/actions/checkout
- https://github.com/actions/upload-artifact
- https://docs.github.com/en/actions/how-tos/manage-workflow-runs/manually-run-a-workflow
