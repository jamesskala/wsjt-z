# Private RC2 build controller — personal development, no public installer

The public fork `jamesskala/wsjt-z` remains the source of truth and preserves the SQ9FVE, SpudGunMan and WSJT-X contributor history. This folder is an inactive template, not a public Actions workflow. No binaries are committed. A separate, private, ordinary repository `jamesskala/wsjt-z-private-builds` (not a fork, not a duplicate source history) runs this controller and holds only temporary private QA artifacts. The application history remains in the original public fork. Keep the private controller private and do not enable public sharing or publication. No release/tag/PR is created.

## One-time setup
Create the private repository with a README and main default branch, without changing the existing radio computer or original fork:
```powershell
gh repo create jamesskala/wsjt-z-private-builds --private --add-readme --description "Private WSJT-Z operator CI and QA; no public binaries"
gh repo view jamesskala/wsjt-z-private-builds --json nameWithOwner,visibility,defaultBranchRef
```
If a repo of this name already exists, stop and review ownership, visibility and repository contents. If default branch is not main, stop; the guard intentionally refuses other refs. Give the existing ChatGPT GitHub integration access to the private controller only if you want collaborative edits and build inspection. Never paste tokens into chat.

Install the template into that verified private repository: `wsjtz-rc2-private.yml` becomes `.github/workflows/wsjtz-rc2-private.yml`; `Invoke-RC2-Private.ps1` goes in the root. The controller README may point to the public source commit and the workflow. The private repo must have Actions enabled. Neither controller nor public template triggers on push.

Use manual dispatch mode Validate first; this runs the pin checks and derived PowerShell parser, not a compile, prepares no packages, creates no installer. Review its diagnostics before running Build. The workflow refuses public repo contexts, other repos and branches. Standard GitHub-hosted Windows runners in private repositories consume the owner's included compute allowance and storage; check GitHub billing and budget. A full private build requires manual confirmation, not a push trigger or recurring schedule. Artifacts expire after seven days and the owner should download successful evidence promptly.

## Gates
- Public RC2 build pin f0f564a05efd04b0aa5c0711d819874aa6a34fd8, historical run 51940415108; application merge 47141a2b82b5c774e961e3b4f5dcf3db8ef933f2 and both parents retained.
- Exact reviewed RC1 build recipe, RC2 TLS and provenance helpers and harness hash-checked. Only the private routing and QA guards are changed. OmniRig TLB exact pinned revision and hash, Hamlib exact full commit verified before compiling, real serial libtool and Ninja evidence, 34 policy tests.
- MSYS2 is rolling. Compare the 38 historical package version records before compiling. If drift is found, stop unless separately acknowledged. Version matching does not establish identical binary package bytes. Do not bypass hash, TLS or linker checks.
- Fingerprint the actual source immediately before CMake against the verified 1833-file source replay, retain exact build source tar, record checksum. Verify actual extracted installer, TLS trust/hostname, Hamlib utility byte matches, all packaged DLLs exact-match owned by installed packages.
- Diagnostics are stored even if the build fails. Installer and actual source archive are uploaded only after all checks pass, to a private artifact, not to Releases. The installer is unsigned, freshly compiled, distinct from the historical ephemeral CI candidate; manual radio QA is NOT yet completed.

## Personal QA
Retrieve the candidate and diagnostics after verifying success. Check the SHA256 manifest, inspect the diagnostics, back up current profiles and log data, preserve working RC1, conduct operator-controlled FT8/FT4, TailFollow, Hold TX, repeat signoff, TCI and logging tests. Do not install or start TX automatically. The previous licensing evidence and open public distribution gate remain recorded, but public installer distribution and maintainer licensing outreach are outside the current personal development scope. Submit individual reviewed source changes as upstream PRs later, keeping original author attribution and acknowledging AI assistance.

The wrapper is derived from the successful historical recipe; the private routing, added source fingerprint and dependency guards need their own Windows validation/build. No public release or new installer build is started by posting these templates.
