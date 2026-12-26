# Sourced by the derived RC2 build payload after package installation and source verification.
# Expects WORK, SRC and ARTIFACTS from the unchanged RC1 recipe.
set -Eeuo pipefail
RC2_DIR="$(cygpath -u "$WSJTZ_RC2_CI_DIR_WIN")"
RC2_DIAG="$(cygpath -u "$WSJTZ_RC2_DIAG_WIN")"
mkdir -p "$RC2_DIAG" "$WORK/rc2-tls"
# Use only the actual UCRT64 package-owned matching native pair. No old names or aliases.
rc2_select_tls() {
    local pkg=mingw-w64-ucrt-x86_64-openssl
    local -a ssls cryptos
    mapfile -t ssls < <(pacman -Qlq "$pkg" | grep -E '^/ucrt64/bin/libssl-[3-9][0-9]*(-x64)?[.]dll$')
    mapfile -t cryptos < <(pacman -Qlq "$pkg" | grep -E '^/ucrt64/bin/libcrypto-[3-9][0-9]*(-x64)?[.]dll$')
    (( ${#ssls[@]} == 1 && ${#cryptos[@]} == 1 )) || die "Expected one supported TLS library pair in $pkg"
    RC2_SSL="${ssls[0]}"; RC2_CRYPTO="${cryptos[0]}"
    [[ "${RC2_SSL/libssl-/libcrypto-}" == "$RC2_CRYPTO" && -s "$RC2_SSL" && -s "$RC2_CRYPTO" ]] || die "Mismatched TLS pair"
    RC2_SSL_WIN="$(cygpath -am "$RC2_SSL")"; RC2_CRYPTO_WIN="$(cygpath -am "$RC2_CRYPTO")"
    RC2_SSL_NAME="${RC2_SSL##*/}"; RC2_CRYPTO_NAME="${RC2_CRYPTO##*/}"
    { pacman -Q "$pkg" mingw-w64-ucrt-x86_64-qt5-base; pacman -Qo "$RC2_SSL" "$RC2_CRYPTO"; sha256sum "$RC2_SSL" "$RC2_CRYPTO"; openssl version -a; } > "$RC2_DIAG/tls-package-provenance.txt"
}
rc2_generate_test_certificates() {
    local p="$WORK/rc2-tls/certs" w
    mkdir -p "$p"; w="$(cygpath -am "$p")"
    cat > "$p/leaf.ext" <<'CERT'
basicConstraints=critical,CA:FALSE
keyUsage=critical,digitalSignature,keyEncipherment
extendedKeyUsage=serverAuth
subjectAltName=DNS:localhost
CERT
    # Avoid MSYS path rewriting of /CN= and use explicit Windows paths.
    MSYS2_ARG_CONV_EXCL='*' openssl req -x509 -newkey rsa:2048 -noenc -sha256 -days 2 -subj '/CN=WSJT-Z RC2 disposable test CA' -addext 'basicConstraints=critical,CA:TRUE' -addext 'keyUsage=critical,keyCertSign,cRLSign' -keyout "$w/ca.key" -out "$w/ca.pem"
    MSYS2_ARG_CONV_EXCL='*' openssl req -new -newkey rsa:2048 -noenc -sha256 -subj '/CN=localhost' -keyout "$w/leaf.key" -out "$w/leaf.csr"
    MSYS2_ARG_CONV_EXCL='*' openssl x509 -req -sha256 -days 2 -in "$w/leaf.csr" -CA "$w/ca.pem" -CAkey "$w/ca.key" -CAcreateserial -extfile "$w/leaf.ext" -out "$w/leaf.pem"
}
rc2_run_probe() {
    local dir="$1" label="$2" sys cert mode
    sys="$(cygpath -u "${SYSTEMROOT:-${SystemRoot:-C:\Windows}}")/System32"
    cert="$(cygpath -am "$WORK/rc2-tls/certs")"
    # Keep the probe beside the actual candidate libraries; never borrow from UCRT64 or Git's PATH.
    # This temporary probe is not installed or distributed.
    cp "$WORK/rc2-tls/tls-probe.exe" "$dir/rc2-tls-probe.exe"
    for mode in positive wrong-host; do
        (cd "$dir"; env -u QT_PLUGIN_PATH -u QML2_IMPORT_PATH -u OPENSSL_CONF -u OPENSSL_MODULES PATH="$sys" MSYS2_ARG_CONV_EXCL='*' ./rc2-tls-probe.exe "$RC2_SSL_NAME" "$RC2_CRYPTO_NAME" "$cert/ca.pem" "$cert/leaf.pem" "$cert/leaf.key" "$mode") 2>&1 | tee "$RC2_DIAG/tls-$label-$mode.txt"
    done
    rm "$dir/rc2-tls-probe.exe"
}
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
rc2_assert_payload() {
    local root="$1" label="$2" old f
    local -a tls_objects
    old="$(find "$root" -type f \( -iname 'libssl-1_1*.dll' -o -iname 'libcrypto-1_1*.dll' \) -print)"
    [[ -z "$old" ]] || die "Legacy TLS objects in $label: $old"
    mapfile -t tls_objects < <(find "$root" -type f \( -iname 'libssl*.dll' -o -iname 'libcrypto*.dll' \) -print)
    (( ${#tls_objects[@]} == 2 )) || die "Unexpected TLS DLL count in $label: ${#tls_objects[@]}"
    for f in "$RC2_SSL" "$RC2_CRYPTO"; do
        [[ -f "$root/bin/${f##*/}" ]] && cmp -s "$root/bin/${f##*/}" "$f" || die "TLS hash mismatch in $label: $f"
    done
    sha256sum "$root/bin/$RC2_SSL_NAME" "$root/bin/$RC2_CRYPTO_NAME" > "$RC2_DIAG/tls-$label-sha256.txt"
}
rc2_preflight() {
    local probe="$WORK/rc2-tls/preflight" dll path changed
    rc2_select_tls
    # Compile with the very same Qt library as the application, not the host system.
    g++ -std=c++17 -O2 "$RC2_DIR/TlsProbe.cpp" -o "$WORK/rc2-tls/tls-probe.exe" $(pkg-config --cflags --libs Qt5Network Qt5Core)
    rc2_generate_test_certificates
    mkdir -p "$probe"
    cp "$WORK/rc2-tls/tls-probe.exe" "$RC2_SSL" "$RC2_CRYPTO" "$probe/"
    # Collect the PE import closure from UCRT64 only; Windows OS imports stay OS-provided.
    # Explicitly copy the selected TLS pair above because Qt can load them at runtime.
    shopt -s nullglob
    changed=1
    while (( changed )); do
        changed=0
        for path in "$probe"/*.exe "$probe"/*.dll; do
            objdump -p "$path" > "$WORK/rc2-tls/imports.txt"
            while IFS= read -r dll; do
                [[ "$dll" =~ ^[A-Za-z0-9_.+-]+[.]([dD][lL][lL]|[dD][rR][vV])$ ]] || continue
                if [[ -f "/ucrt64/bin/$dll" && ! -f "$probe/$dll" ]]; then cp "/ucrt64/bin/$dll" "$probe/$dll"; changed=1; fi
            done < <(awk '/DLL Name:/ {sub(/\r$/, "", $3); print $3}' "$WORK/rc2-tls/imports.txt")
        done
    done
    shopt -u nullglob
    rc2_run_probe "$probe" preflight
    rc2_patch_cmake
}
