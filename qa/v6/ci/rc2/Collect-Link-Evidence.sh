#!/usr/bin/env bash
# Collect real linker inputs from the two independent build systems.
set -Eeuo pipefail
[[ $# == 4 ]] || { echo "usage: $0 WORK STAGE PAYLOAD DIAGNOSTICS" >&2; exit 2; }
WORK=$1
stage=$2
payload=$3
diag=$4
die() { echo "ERROR (link evidence): $*" >&2; exit 1; }
mkdir -p "$diag"
build="$WORK/build/wsjtz-combined-47141a2-v6-tailfollow"
hamlog="$WORK/build/hamlib-combined/verbose-build.log"
hamprefix="$WORK/deps/hamlib-prefix-combined"
[[ -s "$hamlog" ]] || die "Missing actual verbose Hamlib build log: $hamlog"

# Ninja builds these two WSJT-Z targets. A missing command is a hard stop.
for target in wsjtx jt9; do
    ninja -C "$build" -t commands "$target" | tail -n 1 > "$diag/link-$target.txt" ||
        die "Ninja could not provide commands for $target"
    [[ -s "$diag/link-$target.txt" ]] || die "Empty Ninja command for $target"
done

# The static Hamlib build is separate: libtool runs the real compiler link.
# Capture only libtool's executed link command, matching its -o filename.
# Retain every matching line if libtool links a utility more than once.
printf 'HamlibUtility\tInstalledName\tSHA256\n' > "$diag/hamlib-utility-provenance.tsv"
for utility in rigctl rigctld rigctlcom; do
    installed="$utility-wsjtx.exe"
    awk -v want="$utility.exe" '
        /libtool: link:/ {
            for (i = 1; i < NF; ++i) {
                if ($i == "-o") {
                    out = $(i + 1)
                    gsub(/["\047\r]/, "", out)
                    sub(/^.*[/\\]/, "", out)
                    if (out == want) { print; break }
                }
            }
        }' "$hamlog" > "$diag/link-$utility-wsjtx.txt"
    [[ -s "$diag/link-$utility-wsjtx.txt" ]] ||
        die "No actual libtool link command found for $utility.exe"
    # CMake install(PROGRAMS ... RENAME ...) must only rename the binary.
    built="$hamprefix/bin/$utility.exe"
    staged="$stage/bin/$installed"
    extracted="$payload/bin/$installed"
    [[ -f "$built" && -f "$staged" && -f "$extracted" ]] ||
        die "Missing installed, staged or extracted binary for $utility"
    cmp -s "$built" "$staged" || die "Hamlib prefix and CMake stage differ: $utility"
    cmp -s "$staged" "$extracted" || die "CMake stage and installer payload differ: $utility"
    hash="$(sha256sum "$built" | cut -d' ' -f1)"
    printf '%s\t%s\t%s\n' "$utility.exe" "$installed" "$hash" >> "$diag/hamlib-utility-provenance.tsv"
done
echo 'PASS: WSJT-Z Ninja commands; actual Hamlib libtool commands and three prefix/stage/installer byte matches.' |
    tee "$diag/LINK-EVIDENCE-RESULT.txt"
