#!/usr/bin/env bash
# Inspect the actual extracted NSIS payload; no executable installer is run.
set -Eeuo pipefail
export PATH="/ucrt64/bin:/usr/bin:$PATH"
die() { echo "ERROR: $*" >&2; exit 1; }
WORK="$(cygpath -u "$WSJTZ_WORKSPACE_WIN")"
SRC="$WORK/src/wsjtz-combined-47141a2-v6-tailfollow"
ARTIFACTS="$WORK/artifacts/wsjtz-combined-47141a2-v6-tailfollow"
source "$(cygpath -u "$WSJTZ_RC2_CI_DIR_WIN")/Prepare-TLS.sh"
rc2_select_tls
stage="$WORK/install/wsjtz-combined-47141a2-v6-tailfollow"
payload="$(cygpath -u "$WSJTZ_RC2_EXTRACT_WIN")"
rc2_assert_payload "$stage" stage
rc2_assert_payload "$payload" installer
for file in wsjtx.exe jt9.exe libfftw3f_threads-3.dll Qt5Network.dll; do
    cmp -s "$stage/bin/$file" "$payload/bin/$file" || die "Stage and installer differ: $file"
done
rc2_run_probe "$payload/bin" installer
# Inventory exact packaged files after removing temporary probe. Collect only text evidence.
(cd "$payload"; find . -type f -print0 | sort -z | xargs -0 sha256sum) > "$RC2_DIAG/installer-payload-sha256.txt"
pacman -Q > "$RC2_DIAG/msys2-packages.txt"
pacman -Ql | awk '$2 ~ /^\/ucrt64\// && tolower($2) ~ /[.]dll$/ {print $1"\t"$2}' > "$WORK/rc2-tls/installed-dll-owners.tsv"
printf 'PayloadPath\tSHA256\tOwnerCandidate\tPackageVersion\tPackageFile\tStatus\n' > "$RC2_DIAG/payload-package-owners.tsv"
declare -A owners=()
while IFS= read -r -d '' f; do
    rel="${f#"$payload"/}"
    name="${f##*/}"
    hash="$(sha256sum "$f" | cut -d' ' -f1)"
    owner=''; origin=''; version=''; status='UNRESOLVED'
    while IFS=$'\t' read -r pkg p; do
        [[ -f "$p" ]] || continue
        if cmp -s "$p" "$f"; then
            actual="$(pacman -Qoq "$p")"
            [[ "$actual" == "$pkg" ]] || die "Owner mismatch for $p"
            if [[ -n "$owner" && "$owner" != "$pkg" ]]; then die "Multiple package owners for $rel"; fi
            owner="$pkg"; origin="$p"; version="$(pacman -Q "$pkg" | cut -d' ' -f2-)"; status='EXACT_MATCH'
        fi
    done < <(awk -F'\t' -v n="$name" '{p=$2; sub(/^.*\//,"",p); if(tolower(p)==tolower(n)) print $0}' "$WORK/rc2-tls/installed-dll-owners.tsv")
    [[ -z "$owner" ]] || owners["$owner"]=1
    printf '%s\t%s\t%s\t%s\t%s\t%s\n' "$rel" "$hash" "$owner" "$version" "$origin" "$status" >> "$RC2_DIAG/payload-package-owners.tsv"
done < <(find "$payload" -type f -iname '*.dll' -print0)
# Static/build and installer components must be reviewed separately. This is not a complete SBOM.
for pkg in mingw-w64-ucrt-x86_64-qt5-activeqt mingw-w64-ucrt-x86_64-boost mingw-w64-ucrt-x86_64-crt mingw-w64-ucrt-x86_64-headers mingw-w64-ucrt-x86_64-nsis mingw-w64-ucrt-x86_64-winpthreads; do
    if pacman -Q "$pkg" >/dev/null 2>&1; then owners["$pkg"]=1; fi
done
mkdir -p "$RC2_DIAG/package-metadata" "$RC2_DIAG/package-notices"
printf 'Package\tVersion\tNoticeFiles\n' > "$RC2_DIAG/package-notice-coverage.tsv"
for pkg in "${!owners[@]}"; do
    pacman -Qi "$pkg" > "$RC2_DIAG/package-metadata/$pkg.txt"
    version="$(pacman -Q "$pkg" | cut -d' ' -f2-)"
    count=0
    while IFS= read -r f; do
        [[ -f "$f" && "$f" == /ucrt64/share/licenses/* ]] || continue
        dest="$RC2_DIAG/package-notices/$pkg/${f#/ucrt64/share/licenses/}"
        mkdir -p "$(dirname "$dest")"
        cp "$f" "$dest"
        count=$((count+1))
    done < <(pacman -Qlq "$pkg")
    printf '%s\t%s\t%s\n' "$pkg" "$version" "$count" >> "$RC2_DIAG/package-notice-coverage.tsv"
done
# Record linker inputs for static/library license review (last link command only).
for target in wsjtx jt9 rigctl-wsjtx; do
    ninja -C "$WORK/build/wsjtz-combined-47141a2-v6-tailfollow" -t commands "$target" | tail -n 1 > "$RC2_DIAG/link-$target.txt" || echo "Unable to capture linker command: $target" >> "$RC2_DIAG/link-review-issues.txt"
done
echo 'TLS package, stage and extracted installer verified; license/source audit remains OPEN.' > "$RC2_DIAG/TLS-RESULT.txt"
