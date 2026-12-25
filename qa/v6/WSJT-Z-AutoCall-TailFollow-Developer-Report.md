# WSJT-Z enhancement: follow a newly accepted caller's TX audio frequency after a completed Auto Call QSO

**Report date:** December 25, 2026 (updated after successful Windows build and operator feedback; initial report December 24)  
**Suggested issue/PR title:** Opt-in Auto Call: follow next directed caller's audio offset after a logged QSO (FT8/FT4)  
**Classification:** Feature enhancement; existing inherited behavior, not a demonstrated regression.  
**Candidate:** Combined V6 — TailFollow, feature patch v1.0.0.  
**Status:** Source implementation, 34 simulated policy tests, full Windows x64 compilation, staging and NSIS packaging **PASS**. Operator reported overall successful runtime operation on December 25, 2026 (“everything is working great”). Individual runtime scenarios, measured offsets, PTT timing and hardware-specific regressions are not separately documented; upstream review and target-branch validation are still required.

## 1. Executive summary

During normal FT8/FT4 operation with WSJT-Z Auto Call, the operator responds to stations calling CQ. Once the QSO concludes, another station sometimes calls the operator directly at a different audio offset. WSJT-Z accepts and replies to the new caller and moves RX, but TX can remain at the audio offset used during the previous QSO, even while Hold Tx Freq is unchecked.

This behavior is consistent with WSJT-X's historic decision to preserve TX when a decoded message is addressed to the local callsign. It is understandable when the operator is running a CQ on a fixed offset, but the desired behavior when hunting CQ stations in Auto Call is to move to the new caller's offset, rather than continue transmitting on an offset associated with the prior contact.

This proposal adds one **opt-in, profile-persisted checkbox** in the main window's Others tab. It changes the TX audio offset only when an already-eligible, newly directed caller is actually accepted after a logged contact, in ordinary FT8/FT4 Auto Call, with Hold Tx Freq off. It does not change station selection, eligibility, sequencing, radio dial frequency, Auto CQ, or default operation.

## 2. Environment, source provenance and previous changes

| Component | Revision / value |
|---|---|
| SpudGunMan fork, spud2 | 2.22.2 — `7d763ca7e7d31467a65ddbd26b765efdb5f0241c` |
| Official SQ9FVE master | 2.0.23 — `250aadecd611a09c715adee6e84a4d23e6ad85e6` |
| Combined local merge | `47141a2b82b5c774e961e3b4f5dcf3db8ef933f2` |
| Common merge base | `172d7f335017e69a1d7cbd4114d430309a4ac126` |
| Validated build process | `Build-WSJT-Z-Combined-v6-TailFollow.ps1` (derived from the supplied V5 script); V6 Windows build completed successfully |
| V6 toolchain confirmed in Windows log | Windows AMD64; MSYS2 MINGW64; GCC/G++/GFortran 16.2.0; Qt 5.15.19; CMake 4.4.3; Ninja 1.13.2; FFTW 3.3.11 threaded; static Hamlib 4.7.3 RC (commit `74c1043f0046`); OpenMP 5.2 |
| Existing local repair | Enhanced FT8 decoder call now supplies `logical(ldx_mode)` to `ft8bvar` in V5 build copy |

The provided V5 `widgets/mainwindow.cpp` was compared byte-for-byte via a diff against the public pinned SpudGunMan parent. The only difference was the official 18-line repeat-73 handling for the station just logged that repeats RRR/RR73. The UI file was byte-identical. The feature patch was built against the **actual supplied merged files**, not inferred source or the current moving remote branch.

| Reviewed source | SHA-256 before | SHA-256 after |
|---|---|---|
| widgets/mainwindow.cpp | `ed802c49c2139fabb9531b6cf1ee2129279d43f14bfc7ca1ae1d46254512cdcd` | `4c1f1c4a25e5fb94680faa431829cb0d562b2ddb9167da7c141ce76b30b45ba9` |
| widgets/mainwindow.ui | `5a3da62897f640d186ab2ed2a857091b3b61b2a62466f0731228215e2cf8490c` | `eb055995c1e890735226f2a64dad6e2b55f36bad55b823d6f6be3e83c5fdf4f3` |

The feature changes exactly these two files. Configuration.cpp, TCITransceiver.cpp, TransceiverFactory.cpp, Fortran decoder, CMake OpenMP/FFTW handling, the official repeat-73 addition and earlier TCI PR #175 behavior are not intentionally altered by this feature. The V6 build script retains the V5 decoder and transceiver validation steps. The full combined binary compiled and packaged successfully; the operator reported it working. Detailed per-scenario regression evidence remains to be collected if required by maintainers.

## 3. Reproduction and desired behavior

Use a controlled test setup that cannot inadvertently radiate (dummy rig or isolated test station with PTT/RF disabled until ready); for on-air checks, attend the transmitter and avoid QRM.

1. Open the known-good V5 application; use normal FT8 mode, Auto Call checked, Auto CQ unchecked; enable existing automatic reply and tailender behavior.
2. Ensure Hold Tx Freq is off. If Treat 73's as CQ or automatic mode switching is enabled, confirm it did not force Hold Tx Freq back on.
3. Complete a QSO with station A at TX audio offset 780 Hz. Confirm the contact is logged and the state returns to CALLING.
4. While waiting for the next CQ, receive a new directed call to your own callsign from station B at audio offset 1780 Hz (standard grid or signed-report exchange).
5. Observe DX Call, RX and TX fields, waterfall markers and actual next transmitted audio offset.

| State | RX audio offset | TX audio offset |
|---|---:|---:|
| QSO A completed | 780 Hz | 780 Hz |
| Current reported V5 behavior on station B | 1780 Hz | 780 Hz |
| Desired V6 with feature enabled | 1780 Hz | 1780 Hz |
| V6 with feature off / Hold Tx Freq on | Existing behavior | Previous TX remains, subject to existing rules |

Offsets are illustrative, not claimed observed values. Repeat with actual decoded calls and record the decoded message/frequency before and after. The feature must not change TX during QSO A, before the incoming call is accepted, during a signoff repeat, or while PTT is active/pending.

## 4. Root cause observed in source

In the supplied baseline:

- `MainWindow::auto_sequence` (around line 6293) decodes incoming messages, evaluates station and auto-sequence conditions, enforces the ignore list, and dispatches existing response and tailender branches.
- Both eligible branches call `processMessage(message)`. The idle tailender branch can then enable TX if the DX call was set.
- `MainWindow::processMessage` contains an intentional selective TX-offset update (around line 8070 in the supplied baseline). For ordinary messages, the first callsign must not be our own call/base call, except for CQ/QRZ or a manual Ctrl/Shift override. Therefore a directed message addressed to our own call normally retains TX. Later in the accepted-message flow RX is set to the decode frequency (around line 8481).
- The ordinary CQ-selection workflow in `ZProcess()` already sets RX to the selected candidate's offset and sets TX when Hold Tx Freq is not checked. That CQ-search path does not need a change.

The issue is not a radio CAT/VFO difference. It is a difference in handling the **audio offset** of a directed caller versus a selected CQ station. A 2022 WSJT-Z discussion reports the same symptom even with Hold Tx Freq off; historical WSJT-X documentation also explains directed-message TX retention. See references.

## 5. Implementation design

### 5.1 User control and persistence

New Qt Designer control in `widgets/mainwindow.ui`:

- Object name: `cb_autoCallFollowCallerTxFreq`
- Label: **Auto Call: follow caller TX frequency**
- Location: main-window **Others** tab; new full-width bottom row of gridLayout_8.
- Default: unchecked.
- Tooltip documents normal FT8/FT4 scope, Hold Tx precedence and default-off behavior.

The existing `MainWindow::readSettings()` and `writeSettings()` persist the key `AutoCallFollowCallerTxFreq` in the existing Common/profile settings context. A missing key is false. There is no schema migration and no change to the configuration subsystem.

### 5.2 Selection guard (before existing message processing)

The policy is evaluated locally inside `auto_sequence` after the existing early-return, signoff and ignore checks. For TX follow, all these must hold:

- Checkbox on; Auto Call on; Auto CQ and pounce off; Hold Tx Freq off.
- Normal FT8 or FT4 (SpecOp::NONE), QSO progress CALLING, transmitter idle with no pending PTT, no tune, no disk replay, no manual double-click.
- A prior logged callsign exists; the new standard decoded caller is valid and different from the logged call. The currently selected DX must be empty or the last logged call, avoiding retargeting a different pending DX.
- The decoded recipient matches the local base callsign, the transmitting callsign matches the parsed caller, and the call is not the local callsign.
- Message is standard, received, not low confidence, not terminal/composite signoff; opening exchange is an ordinary Maidenhead grid or signed signal report.
- The decode audio offset is within both RX and TX spinbox limits.

The existing selection, anti-QRM and tailender checks still determine whether to respond at all. The feature does not enter a new response branch and does not call any station that the original program would have rejected.

### 5.3 Accepted-message guard (after existing processing)

A tiny local wrapper calls the existing `processMessage(message)` exactly once. It then checks that:

- The previously captured policy was true.
- The processing state advanced to REPORT or ROGER_REPORT.
- The selected DX's normalized call is the intended incoming caller.
- RX actually equals the incoming decoded audio offset.
- Auto Call remains on, Auto CQ remains off, and Hold Tx, TX active/pending and tune remain false.

Only then does the wrapper set `ui->TxFreqSpinBox->setValue(df)` when TX differs. The existing spinbox change pathway updates the waterfall, modulator and configured TCI audio frequency path as applicable; no new CAT command or VFO logic is introduced. The original tailender branch arms TX after the wrapper returns. The existing response branch already has auto TX permitted; the idle/pending guards and synchronous UI-thread update constrain the change to the receive interval. The exact PTT timing and emitted audio must be verified in the real application.

If any guard fails or the caller is not accepted, no additional frequency change occurs. Existing behavior remains unchanged. The implementation does not use fake keyboard modifiers or globally loosen the original directed-message frequency rule.

When WSJT-Z debug logging is enabled, a successful offset change records:

```text
AutoCallFollowCallerTxFreq: caller=<NEW CALL> previousTX=780 newTX=1780 RX=1780
```

### 5.4 Deliberate scope boundaries

- Default off; existing installations retain their behavior unless opted in.
- FT8 and FT4 only; FT2, Q65, WSPR and others unchanged.
- Fox/Hound, contests, special activities and composite/terminal messages unchanged.
- First directed call before any logged QSO is outside this request; the feature requires prior logged context.
- Calls that already have a different selected pending DX, unresolved/unsupported call formats, non-opening exchanges and non-standard messages fall back to existing behavior.
- Does not queue tailenders, rework filters, redefine Hold Tx Freq, rewrite signoff or log policy, or permit unmonitored transmission.

## 6. Build and rollback design

The self-contained V6 PowerShell build adapts the supplied V5 script. It pins both parents and merge commit, retains V5's FT8 argument/SNR validations and three TCI hash checks, and reads exact pristine merged Git blobs for the two new files. It verifies their original SHA-256 values, applies the embedded diff in a temporary directory, checks resulting hashes, then writes only to the isolated V6 tree. A subsequent run recognizes the exact patched pair; any unknown or mixed edits stop the script without overwriting them.

V6 source/build/stage/artifact/log paths are independently named `wsjtz-combined-47141a2-v6-tailfollow`. The previous V5 source, build and installation are not overwritten. Dependency caches are reused, as with the V5 workflow; `-SkipMsysUpdate` is recommended with the already-tested toolchain. The decoder-only switch is rejected because this feature modifies the GUI.

Rollback: uncheck the new option; or exit V6 and launch V5. A standalone Check/Apply/Rollback script is supplied for a separate source worktree. It performs an exact SHA-256 check and trial patch in a temporary copy before any authorized change. The patch is a small reviewable unified diff.

## 7. Validation completed and evidence

| Test | Result | Evidence / limitation |
|---|---|---|
| Compare actual uploaded V5 files with pinned SpudGunMan source | PASS | UI identical; merged C++ has only official repeat-73 addition vs parent |
| Forward patch and exact candidate bytes | PASS | Git apply --check, apply, cmp, SHA-256 |
| Reverse patch | PASS | Git reverse check/apply recovered both original files exactly |
| UI XML | PASS | XML parsed; one checkbox; default false; unused row 3 spans two columns |
| Embedded patch integrity | PASS | Embedded and standalone diff bytes identical |
| Bash build payload syntax | PASS | bash -n |
| V6 verification block | PASS | executed in a temporary Git fixture containing the supplied baseline files: first application, idempotent repeat, rejected unknown edit without overwrite |
| V5 critical build guards | PASS (static) | pinned merge, FT8 caller/Callee and Windows OpenMP conditions, unchanged TCI checks retained |
| Isolated C++ policy harness | PASS | 34 simulated cases compiled with g++ C++17, actual added decision/wrapper logic with mocked Qt types and mocked processMessage; see logs |
| Windows PowerShell build script execution | PASS | Successful Windows build, as evidenced by the V6 build log and operator feedback; not a separate PowerShell test-suite execution |
| Full Windows V6 Qt/MSYS2 compilation & NSIS package | PASS | Ninja completed all 2,143 steps, GUI linked, 27 staged executables verified by bundle verification, NSIS package generated; BUILD COMPLETE |
| Overall V6 functional operation | USER-REPORTED PASS | December 25, 2026: operator stated “everything is working great” after receiving the V6 functional checklist. No separate test-by-test results, screenshots, measured offsets, hardware details or RF trace supplied. |

The 34 simulated tests include positive FT8/FT4 paths, previous DX selected, same offset, option disabled, Hold, Auto CQ, pounce, special mode, FT2 excluded, progress/TX/PTT/tune/disk/manual exclusions, no previous log, same previous caller, conflicting selected DX, mismatched calls, malformed/low-confidence/terminal messages, out-of-range offsets, rejected reply, mismatched DX/RX, and state changes during processing. These are **not** full Qt tests or RF measurements.

### 7.1 Windows build evidence (December 24, 2026)

Reviewed the complete supplied `build-combined-47141a2-v6-tailfollow.log` (4,583 lines; 398,671 bytes; SHA-256 `e026e94ee71753ee786296c640b9049d6170c82a3e6fe552f94552e6e6dbd653`).

| Evidence | Log lines (1-based) | Result |
|---|---:|---|
| OmniRig dumpcpp probe | 49–55 | PASS |
| FT8 `ldx_mode` ABI correction, OpenMP restoration, argument alignment | 57–65 | PASS |
| TailFollow baseline/patched source SHA-256 and preservation of repeat-73 + TCI checks | 68–78 | PASS |
| Static Hamlib reuse | 82–90 | PASS |
| OpenMP 5.2, FFTW threaded library, CMake configuration/generation | 170–204 | PASS |
| Hamlib link-order and OpenMP/FFTW link checks | 207–214 | PASS |
| Compilation of modified main window and application linking | 3981–3982 | PASS |
| Bundle verification and staging | 4540–4547 | PASS (27 executables) |
| NSIS package generation and build completion | 4550–4574 | PASS |

Final installer: `wsjtz-3.0.0-2.22.2-win64-combined-v6-tailfollow.exe`. The staged executable is `install/wsjtz-combined-47141a2-v6-tailfollow/bin/wsjtx.exe` relative to the build workspace. The installer and executable hashes should be captured from the local artifact directory before distributing a binary; they are not inferred from the log.

The log contains nonfatal warnings, including Fortran static-array storage and potentially uninitialized variables, C/C++ string truncation warnings, CMake compatibility/probe warnings (including the unsuccessful CACHE_ALL size probe), and Windows API-set DLL resolution warnings. The log reports successful linking, bundle verification and packaging despite these. No compiler diagnostic was reported against the modified `widgets/mainwindow.cpp`. Static-storage/thread-safety warnings merit attention in extended multithreaded FT8 regression, especially given the prior decoder crash; they are not evidence of a new TailFollow defect. These warnings were not exhaustively compared against a V5 log.

### 7.2 Operator runtime feedback (December 25, 2026)

Following the successful build, the operator was provided a functional regression checklist covering startup, checkbox display/default/persistence, FT8 one-thread and automatic-thread decoding, FT4, normal Auto Call CQ operation, new directed caller TX following RX, Hold Tx precedence, disabled-feature behavior, TCI/rig control, and QSO logging. The operator responded: **“everything is working great.”**

Record this as a positive operator-reported overall result, not as independent certification of every individual checklist condition. Exact observed frequencies, test counts, dates/times of QSOs, log excerpts and specific rig/mode coverage were not supplied. Nothing in this report claims measured RF or PTT timing. No new runtime issue was reported.

## 8. Windows acceptance and regression matrix (detailed evidence)

Test on the existing pinned source/toolchain. Initially disable RF or use an appropriate dummy rig/dummy load. After confirming UI and safety behavior, perform attended real QSOs if desired.

| ID | Test / configuration | Expected result | Actual / status |
|---|---|---|---|
| BUILD-01 | Full V6 Windows build with existing toolchain | All source hash checks pass; compile/stage/NSIS succeed | **PASS** — supplied V6 log |
| SMOKE-01 | Overall V6 operation on operator’s system | Application working; no reported new issue | **USER-REPORTED PASS** — December 25 feedback |
| UI-01 | Launch a fresh profile | Checkbox present in Others, unchecked by default, no clipping | Not separately recorded |
| UI-02 | Enable, exit/relaunch; disable, exit/relaunch | State persists in same profile; independent profile defaults appropriately | Not separately recorded |
| CORE-01 | FT8, Auto Call, previous QSO logged, new caller at a different offset, feature on, Hold off | New DX accepted; RX=TX at new decode before first reply; correct actual modulation offset; one valid QSO/log | Not separately recorded |
| CORE-02 | Repeat CORE-01 with plain signed-report opening, not grid | Same intended follow behavior | Not separately recorded |
| CORE-03 | FT4 equivalent to CORE-01, multiple cycles | Follows new offset and correct slot; no missed TX | Not separately recorded |
| CORE-04 | Feature off | Identical baseline behavior; no feature debug event | Not separately recorded |
| CORE-05 | Feature on, Hold Tx Freq on | TX remains fixed; no feature event | Not separately recorded |
| CORE-06 | Current Auto Call answers unrelated CQ | Existing CQ selection and frequency behavior unchanged | Not separately recorded |
| CORE-07 | Multiple callers in one cycle | Only accepted DX triggers possible follow; no mid-QSO switching | Not separately recorded |
| CORE-08 | Previous station repeats RRR/RR73 after log | Official repeat-73 handling unchanged; no new follow | Not separately recorded |
| CORE-09 | Another caller during a current QSO / already selected DX | Existing behavior; no new feature-induced TX move | Not separately recorded |
| CORE-10 | No logged contact since launch or band reset | Existing behavior; feature does not activate until prior log exists | Not separately recorded |
| CORE-11 | Low confidence, invalid offsets, filtered or ignored caller | No additional retune; filters and reject decisions unchanged | Not separately recorded |
| CORE-12 | Halt Tx and restart Auto Call; watchdog timeout; band/mode change | No stale offset/incorrect caller or unexpected TX | Not separately recorded |
| REG-01 | Auto CQ with Hold on/off; optional smart switching | Existing Auto CQ/free-slot behavior unaffected | Not separately recorded |
| REG-02 | Pounce, manual double-click and Ctrl/Shift overrides | Existing behavior unaffected | Not separately recorded |
| REG-03 | Fox/Hound/contest/FT2 modes where supported | No new feature behavior | Not separately recorded |
| REG-04 | FT8 enhanced decoder, one thread then Auto; at least 10 cycles each, receive-only | No jt9 SIGSEGV; correct decodes, OpenMP available | Not separately recorded |
| REG-05 | FT4 multiple receive-only cycles | No decode regression | Not separately recorded |
| REG-06 | TCI/SunSDR (if available), split on and off; confirm emitted signal | RX/TX offsets and actual transmitted audio correct; no unwanted dial changes or PTT timing failures | Not separately recorded |
| REG-07 | Hamlib/CAT or OmniRig (if available) | No undesired frequency/rig-control behavior | Not separately recorded |
| REG-08 | Log QSO/ADIF, repeated RR73/73, duplicate handling | One correct log entry; no stale DX or duplicate log | Not separately recorded |
| REG-09 | Restart V5 and verify rollback | V5 launches and behaves as before | Not separately recorded |

## 9. Evidence for developer submission

- Available: exact V6 Windows build log, toolchain versions, source commit and parent revisions. Before sharing the log publicly, redact personal paths if desired. Recommended additional evidence: installer/executable SHA-256 from local artifacts.
- `tailfollow-baseline.sha256` and `tailfollow-patched.sha256` from build artifacts plus the feature patch.
- Screenshots or short recording showing previous QSO completed, the new directed decode and RX/TX values before the first reply; redact personal/operator information as appropriate.
- ZDebug.log excerpt with the actual change line, prior log event, decoded incoming message, and PTT/next-TX evidence where available. Do not attach passwords, QRZ credentials or full private configuration files.
- Include the current matrix and operator overall PASS; individual runtime rows remain unrecorded. Supplement with observed values, rig configuration and individual PASS/FAIL results if maintainers request formal regression evidence.
- Regression evidence for enhanced FT8 decoder and TCI PR #175 where applicable.

### Runtime test record (optional detailed follow-up)

- Windows version/build:
- Rig/interface/PTT/split setup:
- V6 executable SHA-256:
- Mode/band/profile:
- Previous caller and TX offset:
- New directed caller and decode offset:
- RX/TX values immediately before response:
- Actual transmitted audio offset:
- ZDebug line(s):
- Logs/duplicate status:
- FT8 enhanced decoder one thread / Auto:
- FT4 cycles:
- Outstanding defects:
- Overall disposition: User-reported working; detailed case-by-case evidence not supplied.

## 10. Recommended upstream integration

Submit the feature as a small isolated PR containing only the two-file change, with the test matrix and evidence. Do not submit the entire custom combined branch as the feature PR: that branch includes unrelated fork/official integration history. Cherry-pick the feature commit onto the maintainers' requested target branch, resolve any conflicts manually, and rerun testing against that target. The V5 FT8 decoder correction can be reviewed separately.

The feature could also be moved into the Settings > WSJT-Z configuration dialog at maintainers' preference. The Others tab was selected for this initial implementation to reuse existing main-window preference persistence and avoid modifying Configuration.cpp, which is protected by the V5 TCI verification.

## 11. References

- [Pinned SpudGunMan parent mainwindow.cpp](https://github.com/SpudGunMan/wsjt-z/blob/7d763ca7e7d31467a65ddbd26b765efdb5f0241c/widgets/mainwindow.cpp)
- [Pinned SQ9FVE commit](https://github.com/sq9fve/wsjt-z/commit/250aadecd611a09c715adee6e84a4d23e6ad85e6)
- [WSJT-Z discussion: TX does not follow RX](https://groups.io/g/WSJT-Z/topic/tx_does_not_follow_rx/92339090)
- [WSJT-X discussion: implied Hold Tx Freq](https://wsjtx.groups.io/g/main/topic/implied_hold_tx_freq_was/80486797)
- [WSJT-X 2.5.4 user guide, Special Mouse Commands](https://wsjt.sourceforge.io/wsjtx-doc/wsjtx-main-2.5.4_en%20%28USLetter%29.pdf#page=68)
- [WSJT-Z PR #175](https://github.com/sq9fve/wsjt-z/pull/175)
- User's December 22 combined-build defect report and uploaded V5 source files / build script (local evidence).

**Developer review requested:** confirm intended preference placement, initial-logged-QSO guard and desired mode coverage; review state transition and TX/PTT ordering on the normal Auto Call code path. The candidate passed Windows compilation and packaging and the operator reported successful runtime operation. It is ready for upstream review as an opt-in feature candidate. Formal per-scenario RF/rig regression and validation on the maintainer’s chosen target branch remain separate from this overall operator confirmation.
