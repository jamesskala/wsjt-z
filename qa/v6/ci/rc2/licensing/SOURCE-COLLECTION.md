# RC2 corresponding-source and notice collection — release hold

The [successful verification run 51950527071](https://github.com/jamesskala/wsjt-z/actions/runs/51950527071) matched all 38 signed dependency packages, 58 installer DLLs, 32 unique source archives, and their exact PKGBUILD hashes. The independently checked diagnostics ZIP SHA256 is `c881d5b1f34036ebbc801b6b88f70f85ed9a33837cfb65aa21257cef81a366de`. The immutable input lock `verified-source-lock.tsv` is the original result table from that verified artifact. All records were PACKAGE_AND_RECIPE_VERIFIED; that did not establish complete source or license compliance.

## This stage

- Acquire the same exact source archives from official MSYS2 mirrors, verify the locked archive digest and PKGBUILD hash; parse archived .SRCINFO without sourcing or executing a PKGBUILD. Verify declared checksums for actual source tarballs and patches. Report missing, weak-only, mismatched or unchecked inputs. Record detached-signature sidecars; their presence does not prove upstream signatures are valid.
- The earlier listing showed MinGW CRT/headers/winpthreads, Qt Base and Qt WebSockets include embedded bare Git repositories; gettext includes a .tar.lz file. Use archived source selectors, resolved commit/tree IDs, Git connectivity and, where present, the package version's commit suffix. Do not check out or execute Git hooks or package recipes. Treat mutable refs and gitlinks as review items.
- Collect candidate license/copyright/attribution texts from the exact hash-locked binary packages, nested upstream source archives, and archived Git snapshots. Search outside conventional license paths, including ICU and PortAudio, and Qt attribution data. Check the NSIS graphics by actual bytes against all packaged bitmaps.
- Collect pinned WSJT-X/WSJT-Z, Hamlib and OmniRig project notice evidence; preserve original authorship. Confirm OmniRig's exact type library hash. Do not copy raw callbook databases or private logs.
- Report any absent source or notice evidence; a successful collector does not prove every license or all embedded components were resolved. Exact source archive bytes are fetched and inspected transiently; they are not retained in a public Actions artifact. The lock is used to acquire and retain the verified source archives under release control before binary distribution. Do not claim a complete corresponding-source bundle from the review artifact.

## Output
- `source-base-results.tsv`, `source-input-verification.tsv`: source declarations, SHA256, declared checksums, Git commit/tree and verification state.
- `package-notice-results.tsv`, `project-notice-results.tsv`, `notice-manifest.tsv`, `THIRD-PARTY-NOTICES-CANDIDATE/`: candidate license texts with precise provenance and file hashes.
- `nsis-graphics-provenance.tsv`, `embedded-gitlinks.tsv`, `open-review-items.tsv`, `RESULT.txt`: residual issues.
- Only text evidence and notice candidates are uploaded. No installer, full upstream source archives, raw call data or release is uploaded; no application is compiled. This is not a legal opinion.

## Before release
Review all flagged input and embedded-component licensing issues; retrieve and retain exact complete corresponding source and patches, including final application build transformations, rebuild/relink instructions and static archive hashes. Confirm data origin and terms or make separately reviewed changes. Audit final installer notice coverage; perform isolated runtime QA and approve publication separately. Do not modify RC1, existing RC2 technical branch, or original upstream repositories.

Original WSJT-X authors and contributors; [SQ9FVE](https://github.com/sq9fve/wsjt-z); [SpudGunMan](https://github.com/SpudGunMan/wsjt-z), and respective contributor credits and copyright preserved. Independent integration and QA by jamesskala, AI-assisted analysis and implementation by ChatGPT.
