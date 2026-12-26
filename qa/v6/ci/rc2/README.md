# RC2 technical and licensing pilot — independent unofficial integration

This branch derives from the successful RC1 CI commit 2c42583dd0410f695733a2f7c62ba55166d70130. Original application merge remains 47141a2b82b5c774e961e3b4f5dcf3db8ef933f2, with both original parents/history/copyright intact. The original MINGW64 recipe, V6 source contributions, RC1 CI recipe and unpublished RC1 draft are unchanged. AI-assisted implementation (ChatGPT); operator requirements, integration and QA by jamesskala. Original WSJT-X, SQ9FVE and SpudGunMan authors and contributors retain attribution.

## Technical gate

- Derive an isolated runner-only copy of the byte-verified successful RC1 builder; exactly two insertion markers and branch guard are verified before transformation. Application sources are still extracted from the original pinned merge; V5/decoder, TailFollow, TCI, OpenMP and Hamlib fixes are retained.
- Select a unique matched UCRT64 OpenSSL package-owned modern DLL pair (no aliases or copies from unrelated environments); print exact OpenSSL and Qt versions. The RC1 runner recorded OpenSSL 4.1.1-3, but rolling package versions can change.
- Before the expensive compile, build a same-Qt probe, copy its PE import closure and the exact modern TLS pair into an isolated directory, restrict the search path and test loaded module paths and runtime major. Use an ephemeral local CA, a localhost server certificate, a loopback HTTPS request with peer verification, and a negative hostname test that must be rejected. No public HTTPS service, credentials or radio activity is used. Do not disable client certificate/hostname verification to pass tests.
- Replace only the exact inherited CMake install block for the four OpenSSL 1.1.1 DLLs and remove those four objects from the isolated build copy, not from upstream Git history. Record their hashes and the isolated CMake diff. Pass absolute verified package DLL paths to CMake; original temporary link/FFTW compatibility adjustments still work and restore their temporary edits.
- Build NSIS normally, extract it using 7-Zip without running the installer. Require exactly the modern TLS pair by filename and hash in stage and extracted payload, no legacy DLLs, and stage/installer byte equality for WSJT, JT9, FFTW threads and Qt5Network. Repeat the trusted/negative TLS probe from the actual extracted bin directory and run the existing 34 simulated policy cases.
- Collect file hashes, exact MSYS2 DLL owner/hash matches where available, unresolved entries (including generated installer plugins), package metadata, shipped-license files in /ucrt64/share/licenses, and selected link commands. This is evidence for a later human-reviewed source/license matrix, not a completed SBOM or legal clearance.
- The only remotely uploaded artifact is diagnostics. Do not upload installer, build archive, TLS test key/cert or raw callsign data; the runner's candidate is ephemeral. No release, tag, merge or upstream PR. Any failed preflight is a useful hard stop rather than permission to fall back to unsupported versions. If modern Qt/OpenSSL are incompatible, diagnose the exact compiler/runtime evidence before selecting an ABI-compatible supported package/snapshot.

## License and source gate remains open

The RC1 audit identified missing corresponding-source/notice coverage for bundled dependencies. Using actual ownership evidence from this run, obtain exact package sources, recipes and patches where required; retain all applicable third-party notices and original authorship. Source-only package archives may omit upstream tarballs/VCS snapshots. Review GPL/LGPL source and relink obligations, static Hamlib/ActiveQt and other link inputs, NSIS compression/plugins, OmniRig exact typelib source/license, and other embedded/data components. Resolve unsupported/unmatched components before any binary publication.

Pinned source inspection: CMakeLists.txt lines 1828–1840 explicitly installed four legacy TLS DLLs for PSKReporter / Hamlib network TLS. cty.dat_copyright.txt has a permissive notice but its copyright holder/year is incomplete as captured; retain it and verify the authoritative origin. tools/rebuild_usstate_db.py identifies FCC ULS as data origin and GPL-3 code licensing; review actual dataset terms and provenance, not just script license. Other callbook/ephemeris data remains under separate review. Preserve RC1 draft and do not modify the working radio installation.

## QA gates

1. CI technical gate: certificate-positive and hostname-negative test, exact TLS library provenance, build, actual installer payload verification, 34 simulated policy cases.
2. Source/license review: exact corresponding source + notices, provenance, static/link inputs, third-party embedded components, data terms, privacy and unsigned software security checks.
3. Operator QA: clean install/uninstall in isolated Windows environment, settings/log backup, FT8 MT one/auto, FT4, Auto Call TailFollow, Hold TX Frequency, TCI, QSO logging, actual PSKReporter/LoTW network behavior as applicable with no credentials in shared evidence. Full runtime testing separate from CI.
4. Separate RC2 draft and remote asset checksum verification, then explicit operator release approval. No official upstream endorsement.

This is a first hosted run. Linux-side checks cover exact source/recipe markers and Bash syntax; native Windows/Qt/NSIS behavior must be validated by Actions. No legal opinion or approval is implied.
