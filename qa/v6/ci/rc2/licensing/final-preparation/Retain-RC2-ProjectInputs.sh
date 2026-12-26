#!/usr/bin/env bash
# RC2 source-only retention: no compile, install, publish, or checkout of operator worktree.
# Replay excerpts from Build-RC2-derived.ps1 (run 51940415108) and pinned Prepare-TLS.sh.
# The temporary CMake restore traps are deliberately removed ONLY in this isolated
# replay so the precise pre-configure source is retained, not the restored source.
set -Eeuo pipefail
export LC_ALL=C
export GIT_CONFIG_NOSYSTEM=1
export GIT_TERMINAL_PROMPT=0
die() { printf 'ERROR: %s
' "$*" >&2; exit 1; }
step() { printf '
=== %s ===
' "$*"; }
app=47141a2b82b5c774e961e3b4f5dcf3db8ef933f2
app_tree=42d3ef9fea828bc03edde7324606593020480ab3
ham=74c1043f0046edeb54ea41ea6bd8904c4a1daebf
ham_tree=e884194950e1bdda9a5bd06d2c692690384cbae6
omni=da3720cef146e63f8f9ddcfcecf07d3d41c3f7b5
omni_tree=4abedd829cdcd4373a051d0db0dc7ece8d1a78a1
mode=${1:---plan}
if [[ "$mode" == --plan && $# -le 1 ]]; then
  echo "WSJT-Z: $app ($app_tree)"
  echo "Hamlib: $ham ($ham_tree)"
  echo "OmniRig: $omni ($omni_tree)"
  echo 'Source-only reproduction: FT8, TailFollow, compatibility edits, TLS, temporary Hamlib/FFTW CMake edits.'
  echo 'PLAN PASSED. No files created, network calls or build.'
  exit 0
fi
if [[ "$mode" == --verify && $# == 2 ]]; then
  cd -- "$2"
  [[ -f SHA256SUMS.txt && -f PROJECT-INPUTS.tsv ]] || die 'Missing finalized project input receipt.'
  for required in wsjtz-pinned-merge-source.tar wsjtz-rc2-reconstructed-source.tar Hamlib-source.tar OmniRig-source.tar OmniRig.tlb OmniRig.ridl application-source-files.sha256 application-source-differences.txt; do
    [[ -s "$required" ]] || die "Required project input absent: $required"
  done
  # Also reject added/omitted files rather than blindly trusting a partial manifest.
  diff -u SHA256SUMS.txt <(find . -type f ! -name SHA256SUMS.txt -print0 | sort -z | xargs -0 sha256sum) || die 'Retained file set or content differs from manifest.'
  printf '%s  %s\n' 9b050dd111ea9b181a99be1732cbdb1a5572c752a8edfe5a73f704bd4af7e66e OmniRig.tlb a8b5a61cc774c232412d78dba780227f0f9baa9d84ae7e10b9a702ff0206af00 OmniRig.ridl | sha256sum -c -
  echo 'Local archive integrity passed against retained receipt; not independent source or license clearance.'
  exit 0
fi
[[ "$mode" == --collect && $# == 3 ]] || die 'Usage: --collect path-to-existing-git-repo new-output-directory | --verify output-directory | --plan'
cache=$(cd -- "$2" && pwd -P)
git -C "$cache" rev-parse --git-dir >/dev/null || die 'Existing Git source not found.'
[[ "$(git -C "$cache" rev-parse "$app^{tree}")" == "$app_tree" ]] || die 'Pinned application tree mismatch.'
[[ ! -e "$3" ]] || die 'Output already exists. Use a new folder or --verify.'
# mkdir without -p at the final location: never merge/overwrite existing output.
mkdir -- "$3"
out=$(cd -- "$3" && pwd -P)
WORK=$(mktemp -d "$out/.working-XXXXXXXX")
SRC="$WORK/src/application"
ARTIFACTS="$WORK/evidence"
RC2_DIAG="$ARTIFACTS"
BUILD="$WORK/build"
DECODER_ONLY=0
mkdir -p "$WORK/src" "$WORK/rc2-tls" "$BUILD" "$ARTIFACTS"
# A failed run remains visibly incomplete (no final manifest).
trap 'printf "FAILED or incomplete; preserve diagnostics at %s
" "$out" >&2' ERR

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
git -c core.autocrlf=false -C "$FEATURE_TEMP" apply --check "$FEATURE_PATCH" ||
    die "TailFollow patch does not apply cleanly to the exact merge."
git -c core.autocrlf=false -C "$FEATURE_TEMP" apply "$FEATURE_PATCH" ||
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

rc2_patch_cmake() {
    local cm="$SRC/CMakeLists.txt" start end
    cat > "$WORK/rc2-tls/legacy.cmake" <<'OLD'
# OpenSSL runtime DLLs for PSKReporter / hamlib network TLS on Windows.
# Without these Qt's QSslSocket reports "TLS initialization failed" and
# PSKReporter spotting fails. Mirrors wsjtx-orig.
if (WIN32)
  install (FILES
    contrib/tls/libssl-1_1.dll
    contrib/tls/libcrypto-1_1.dll
    contrib/tls/libssl-1_1-x64.dll
    contrib/tls/libcrypto-1_1-x64.dll
    DESTINATION ${CMAKE_INSTALL_BINDIR}
    #COMPONENT runtime
  )
endif (WIN32)
OLD
    cat > "$WORK/rc2-tls/current.cmake" <<'NEW'
# RC2 isolated UCRT64 packaging: matched package-owned OpenSSL DLLs.
# The same Qt runtime is validated with trusted loopback HTTPS and a wrong-host test.
if (WIN32)
  if (NOT EXISTS "${WSJTZ_RC2_SSL_DLL}" OR NOT EXISTS "${WSJTZ_RC2_CRYPTO_DLL}")
    message (FATAL_ERROR "RC2 requires the verified UCRT64 TLS runtime pair")
  endif ()
  install (FILES
    "${WSJTZ_RC2_SSL_DLL}"
    "${WSJTZ_RC2_CRYPTO_DLL}"
    DESTINATION ${CMAKE_INSTALL_BINDIR}
  )
endif (WIN32)
NEW
    start="$(grep -nFx '# OpenSSL runtime DLLs for PSKReporter / hamlib network TLS on Windows.' "$cm" | cut -d: -f1)"
    [[ "$start" =~ ^[0-9]+$ ]] || die "Pinned TLS block missing or duplicated"
    end=$((start+12))
    sed -n "${start},${end}p" "$cm" | cmp - "$WORK/rc2-tls/legacy.cmake" || die "TLS install block differs from reviewed pinned text"
    cp "$cm" "$WORK/rc2-tls/CMakeLists.before"
    { head -n "$((start-1))" "$cm"; cat "$WORK/rc2-tls/current.cmake"; tail -n "+$((end+1))" "$cm"; } > "$cm.rc2"
    mv "$cm.rc2" "$cm"
    diff -u "$WORK/rc2-tls/CMakeLists.before" "$cm" > "$RC2_DIAG/tls-cmake.patch" || [[ $? == 1 ]]
    # The old binaries are no longer build inputs. Remove ONLY these four from isolated build source.
    local f
    for f in libssl-1_1.dll libcrypto-1_1.dll libssl-1_1-x64.dll libcrypto-1_1-x64.dll; do
        [[ -f "$SRC/contrib/tls/$f" ]] || die "Expected inherited vendored object missing: $f"
        sha256sum "$SRC/contrib/tls/$f" >> "$RC2_DIAG/legacy-vendored-dll-sha256.txt"
        rm "$SRC/contrib/tls/$f"
    done
}
rc2_patch_cmake

WSJTZ_CMAKE="$SRC/CMakeLists.txt"
WSJTZ_LINK_MARKER="# BEGIN local static Hamlib Windows interface dependencies (Build-WSJT-Z Combined v2.0)"

if [[ ! -f "$WSJTZ_CMAKE" ]]; then
    die "Top-level WSJT-Z Combined CMakeLists.txt was not found: $WSJTZ_CMAKE"
fi

if ! grep -Fq "$WSJTZ_LINK_MARKER" "$WSJTZ_CMAKE"; then
    # Restore the pristine checkout after this build, including normal errors.
    cp "$WSJTZ_CMAKE" "$WORK/CMakeLists.combined-v6-tailfollow.original"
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


if ! grep -Fq '# PR175 r4 FFTW' "$WSJTZ_CMAKE"; then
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


step "Archive exact reconstructed application source before configure"
tar -cf "$out/wsjtz-rc2-reconstructed-source.tar" -C "$SRC" .
# Also retain original pinned application input, which contains inherited vendored
# objects and datasets. PRIVATE ONLY. Final source distribution is separate.
git -C "$cache" archive --format=tar --output="$out/wsjtz-pinned-merge-source.tar" "$app"
# Machine-readable comparison of the exact source bytes in the replay, not a
# claim that the historical ephemeral runner's complete source was archived.
(cd "$SRC" && find . -type f -print0 | sort -z | xargs -0 sha256sum) > "$out/application-source-files.sha256"
mkdir -p "$WORK/pristine"
git -C "$cache" archive --format=tar "$app" | tar -xf - -C "$WORK/pristine"
(cd "$WORK" && { diff -qr pristine src/application > "$out/application-source-differences.txt" || [[ $? == 1 ]]; })
# A detached commit and exact tree, never a mutable default branch.
fetch_archive() {
  local name=$1 url=$2 pin=$3 tree=$4 d="$WORK/$1"
  git init -q "$d"
  git -C "$d" -c protocol.file.allow=never fetch --no-tags --depth=1 "$url" "$pin"
  [[ "$(git -C "$d" rev-parse FETCH_HEAD)" == "$pin" && "$(git -C "$d" rev-parse "$pin^{tree}")" == "$tree" ]] || die "$name pin/tree mismatch"
  git -C "$d" ls-tree -r "$pin" > "$out/$name-git-tree.txt"
  if grep -q '^160000 ' "$out/$name-git-tree.txt"; then die "$name contains gitlinks; retain submodule inputs separately"; fi
  git -C "$d" archive --format=tar --output="$out/$name-source.tar" "$pin"
}
fetch_archive Hamlib https://github.com/Hamlib/Hamlib.git "$ham" "$ham_tree"
fetch_archive OmniRig https://github.com/VE3NEA/OmniRig.git "$omni" "$omni_tree"
# Verify the exact TLB/RIDL bytes used for the historical provenance review.
git -C "$WORK/OmniRig" show "$omni:OmniRig.tlb" > "$out/OmniRig.tlb"
git -C "$WORK/OmniRig" show "$omni:OmniRig.ridl" > "$out/OmniRig.ridl"
printf '%s  %s
'   9b050dd111ea9b181a99be1732cbdb1a5572c752a8edfe5a73f704bd4af7e66e "$out/OmniRig.tlb"   a8b5a61cc774c232412d78dba780227f0f9baa9d84ae7e10b9a702ff0206af00 "$out/OmniRig.ridl" | sha256sum -c -
git -C "$cache" ls-tree -r "$app" > "$out/application-git-tree.txt"
if grep -q '^160000 ' "$out/application-git-tree.txt"; then die 'Application has gitlinks; retain submodule inputs separately'; fi
printf 'Component	Commit	Tree	Archive	Scope
WSJT-Z	%s	%s	wsjtz-pinned-merge-source.tar	pristine historical input (private)
WSJT-Z	%s	%s	wsjtz-rc2-reconstructed-source.tar	replayed pre-configure source
Hamlib	%s	%s	Hamlib-source.tar	pinned Git archive
OmniRig	%s	%s	OmniRig-source.tar	pinned Git archive
'   "$app" "$app_tree" "$app" "$app_tree" "$ham" "$ham_tree" "$omni" "$omni_tree" > "$out/PROJECT-INPUTS.tsv"
mv "$ARTIFACTS" "$out/replay-evidence"
# Keep only archives, exact evidence and manifests in final destination; temporary
# source extraction belongs solely to this run, not existing user data.
rm -rf -- "$WORK"
(cd "$out" && find . -type f ! -name SHA256SUMS.txt -print0 | sort -z | xargs -0 sha256sum > SHA256SUMS.txt && sha256sum -c SHA256SUMS.txt)
echo 'PROJECT INPUT RETENTION PASSED. No build or publication. Final candidate source/relink and rights review remain open.'
