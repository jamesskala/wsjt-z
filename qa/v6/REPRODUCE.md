# Combined V6 reproducibility and provenance

This branch is an independent contribution branch of sq9fve/wsjt-z, not an official release.
The original WSJT-X authors, WSJT-Z maintainers and contributors, and SpudGunMan contributors retain their existing copyright notices, Git author metadata and license terms (see COPYING in the repository).

The pinned merge is 47141a2b82b5c774e961e3b4f5dcf3db8ef933f2 with its two original parents. The decoder and TailFollow commits are separate changes; the integration branch merges them and adds these QA assets. The V6 build was successfully completed in the operator's Windows/MSYS2 environment and the operator reported working runtime behavior. See the report for specific evidence and limitations. AI-assisted analysis/implementation was provided by ChatGPT; the operator defined the requirements, integrated the build, and conducted local testing.

Important: the two reviewed application changes are represented in Git, but this tree is NOT a byte-for-byte snapshot of the staged V6 build copy. The validated builder extracts the pinned original merge and applies reviewed build-time corrections (including Windows OpenMP, timer and OmniRig workarounds) plus the decoder/TailFollow corrections. Do not treat a generic build of this branch as the tested installer. This is intentional to keep independent upstream contributions small.

With the independent bootstrap workspace at %USERPROFILE%\wsjtz-github and the existing MSYS2 environment:

    powershell -NoProfile -ExecutionPolicy Bypass -File .\qa\v6\Build-WSJT-Z-Combined-v6-TailFollow.ps1 -PortRoot "$env:USERPROFILE\wsjtz-github" -SkipMsysUpdate

The build script expects <PortRoot>\source to be a Git repository containing the exact pinned merge. It creates an isolated source/build/install tree under the selected Workspace. Keep the original build and installer; test the new output before publishing binaries. No installer or private radio logs/settings are committed here. GPL license notices must remain intact; distribute corresponding source and build instructions with any public binary distribution consistent with the license.

The full report describes a candidate on the pinned combined revision only; do not use it to claim the same build and radio results on an untested maintainer target branch.
