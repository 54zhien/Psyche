#!/bin/bash
# ============================================================================
# Automated AOJIT Recording & Archive Fetcher for CI / Local macOS (Apple Silicon)
# ============================================================================
# Eliminates the empty stub libish_aot.a in CI-built IPAs by either:
#   1. Downloading a prebuilt AOJIT archive when AOJIT_ARCHIVE_URL is provided
#      (supports .a directly, or .tar.gz / .tar.zst / .zip holding libish_aot.a
#      or aot_*.S files), OR
#   2. Recording AOJIT native ARM64 images directly on Apple Silicon macOS
#      using the exact pinned deps/ish commit + bundled alpine-rootfs.zip,
#      then assembling deps/libs/libish_aot.a via deps/build_aot.sh.
#
# Environment variables:
#   AOJIT_MODE=core|full|off   (default: core)
#       core: musl, busybox, zlib, libcrypto, libssl, python3, sqlite, pcre2
#       full: core + nodejs, pillow, libwebp, libjpeg, numpy, 10x pyext
#       off:  no-op (keeps stub libish_aot.a)
#   AOJIT_ARCHIVE_URL=<url>    Optional prebuilt archive URL
#   PLATFORM=iphoneos|iphonesimulator (default: iphoneos)
#   WORK=<dir>                 Scratch workspace
# ============================================================================
set -euo pipefail

REPO="$(cd "$(dirname "$0")/../../.." && pwd)"
ISH="$REPO/deps/ish"
AOT_DIR="$REPO/deps/aot"
PLATFORM="${PLATFORM:-iphoneos}"
AOJIT_MODE="${AOJIT_MODE:-core}"
AOJIT_ARCHIVE_URL="${AOJIT_ARCHIVE_URL:-}"
WORK="${WORK:-${RUNNER_TEMP:-${TMPDIR:-/tmp}}/psyche-aot-ci}"

if [ "$PLATFORM" = "iphonesimulator" ]; then
    OUT_LIB="$REPO/deps/libs/iphonesimulator/libish_aot.a"
else
    OUT_LIB="$REPO/deps/libs/libish_aot.a"
fi

log()  { echo "⚡ [AOJIT] $*"; }
warn() { echo "⚠️  [AOJIT] $*" >&2; }

if [ "$AOJIT_MODE" = "off" ]; then
    log "AOJIT_MODE=off — skipping AOJIT recording"
    exit 0
fi

# ----------------------------------------------------------------------------
# Fast path 1: Download prebuilt AOJIT archive if AOJIT_ARCHIVE_URL is set
# ----------------------------------------------------------------------------
if [ -n "$AOJIT_ARCHIVE_URL" ]; then
    log "Downloading prebuilt AOJIT archive from $AOJIT_ARCHIVE_URL"
    mkdir -p "$WORK/dl" "$(dirname "$OUT_LIB")"
    DL_FILE="$WORK/dl/aojit-download"
    curl -fsSL --retry 3 --retry-delay 5 -o "$DL_FILE" "$AOJIT_ARCHIVE_URL"
    case "$AOJIT_ARCHIVE_URL" in
        *.a)
            cp "$DL_FILE" "$OUT_LIB"
            log "Installed prebuilt $OUT_LIB ($(du -h "$OUT_LIB" | cut -f1))"
            exit 0
            ;;
        *.tar.gz|*.tgz)
            tar -xzf "$DL_FILE" -C "$WORK/dl"
            ;;
        *.tar.zst)
            tar --zstd -xf "$DL_FILE" -C "$WORK/dl"
            ;;
        *.zip)
            unzip -q "$DL_FILE" -d "$WORK/dl"
            ;;
        *)
            warn "Unknown archive extension for $AOJIT_ARCHIVE_URL; trying tar/unzip"
            tar -xf "$DL_FILE" -C "$WORK/dl" 2>/dev/null || unzip -q "$DL_FILE" -d "$WORK/dl"
            ;;
    esac

    PREBUILT_A="$(find "$WORK/dl" -name 'libish_aot.a' -type f | head -n 1 || true)"
    if [ -n "$PREBUILT_A" ]; then
        cp "$PREBUILT_A" "$OUT_LIB"
        log "Installed prebuilt $OUT_LIB ($(du -h "$OUT_LIB" | cut -f1))"
        exit 0
    fi

    FOUND_S=0
    while IFS= read -r sfile; do
        cp "$sfile" "$AOT_DIR/"
        FOUND_S=$((FOUND_S + 1))
    done < <(find "$WORK/dl" -name 'aot_*.S' -type f)
    if [ "$FOUND_S" -gt 0 ]; then
        log "Assembling $FOUND_S downloaded .S image(s)..."
        PLATFORM="$PLATFORM" bash "$REPO/deps/build_aot.sh"
        exit 0
    fi
    warn "Downloaded archive contained neither libish_aot.a nor aot_*.S; falling back to local recording"
fi

# ----------------------------------------------------------------------------
# Path 2: Self-record AOJIT images on Apple Silicon macOS
# ----------------------------------------------------------------------------
if [ "$(uname -s)" != "Darwin" ] || [ "$(uname -m)" != "arm64" ]; then
    warn "Self-recording AOJIT requires Apple Silicon macOS (got $(uname -s)/$(uname -m)); skipping"
    exit 0
fi

if [ ! -d "$ISH" ] || [ ! -f "$REPO/deps/resources/alpine-rootfs.zip" ]; then
    warn "Missing deps/ish or deps/resources/alpine-rootfs.zip; cannot record AOJIT"
    exit 1
fi

mkdir -p "$WORK"
REC="$WORK/ish-rec"
ROOT_BASE="$WORK/rec-A"
ROOT="$ROOT_BASE/alpine-rootfs"
I="$REC/ish"

# The pinned generator imports tqdm. Verify it before running guest workloads.
python3 -m venv "$WORK/generator"
GEN_PY="$WORK/generator/bin/python"
"$GEN_PY" -m pip install --disable-pip-version-check -q 'tqdm==4.67.1'
"$GEN_PY" "$ISH/tools/jit_aot/gen.py" --help >/dev/null

bash "$REPO/deps/ish-patches/apply.sh" "$ISH"
log "Building native CLI iSH recorder from deps/ish ($(git -C "$ISH" rev-parse --short HEAD 2>/dev/null || echo unknown))..."
if [ ! -d "$REC" ]; then
    if ! meson setup "$REC" "$ISH" \
        -Dguest_arch=arm64 \
        -Dengine=asbestos \
        -Dkernel=ish \
        -Djit=true \
        -Db_ndebug=true \
        --buildtype=release > "$WORK/meson.log" 2>&1; then
        warn "meson setup failed:"
        tail -n 30 "$WORK/meson.log" | sed 's/^/   /' >&2 || true
        exit 1
    fi
fi
# Build only the `ish` CLI recorder binary (avoids building cross-VDSO targets
# that require Homebrew llvm/lld even when deps-cache hit).
if ! (ninja -C "$REC" ish > "$WORK/ninja.log" 2>&1 || ninja -C "$REC" ish >> "$WORK/ninja.log" 2>&1); then
    warn "ninja ish build failed:"
    tail -n 40 "$WORK/ninja.log" | sed 's/^/   /' >&2 || true
    exit 1
fi

log "Unpacking bundled alpine-rootfs.zip..."
rm -rf "$ROOT_BASE"
mkdir -p "$ROOT_BASE"
unzip -q "$REPO/deps/resources/alpine-rootfs.zip" -d "$ROOT_BASE"

guest_sh() {
    "$I" -f "$ROOT" /bin/sh -c "$1" < /dev/null 2>&1 | { grep -v '^NETDIAG' || true; }
}

# Probe recorder ABI (and auto-fallback to ISH_JIT_DUALMAP=1 if MAP_JIT is
# blocked in virtualized macOS CI runners).
JIT_ENV_EXTRA=""
probe_abi() {
    local extra="$1"
    local outf="$WORK/abi_probe.out"
    local errf="$WORK/abi_probe.err"
    rm -f "$outf" "$errf"
    local rc=0
    if [ -n "$extra" ]; then
        ISH_JIT_PIC=1 ISH_JIT_DUALMAP=1 "$I" -f "$ROOT" /bin/sh -c 'cat /proc/ish/jit' < /dev/null > "$outf" 2> "$errf" || rc=$?
    else
        ISH_JIT_PIC=1 "$I" -f "$ROOT" /bin/sh -c 'cat /proc/ish/jit' < /dev/null > "$outf" 2> "$errf" || rc=$?
    fi
    local abi
    abi=$(grep -o 'abi [0-9a-f]*' "$outf" 2>/dev/null | awk '{print $2}' | head -n 1 || true)
    if [ -n "$abi" ]; then
        echo "$abi"
        return 0
    fi
    warn "ABI probe failed (extra='${extra:-none}', rc=$rc)"
    [ -s "$outf" ] && { warn "probe stdout:"; head -n 20 "$outf" | sed 's/^/   /' >&2; }
    [ -s "$errf" ] && { warn "probe stderr:"; head -n 20 "$errf" | sed 's/^/   /' >&2; }
    return 1
}

ABI_REC="$(probe_abi "" || true)"
if [ -z "$ABI_REC" ]; then
    warn "Retrying ABI probe with ISH_JIT_DUALMAP=1..."
    ABI_REC="$(probe_abi "dualmap" || true)"
    [ -n "$ABI_REC" ] && JIT_ENV_EXTRA="ISH_JIT_DUALMAP=1"
fi
log "Recorder ABI: ${ABI_REC:-unknown} (extra=${JIT_ENV_EXTRA:-MAP_JIT})"
if [ -z "$ABI_REC" ]; then
    warn "Binary/rootfs check:"
    ls -la "$I" "$ROOT" 2>&1 | sed 's/^/   /' >&2 || true
    warn "Could not read recorder ABI from /proc/ish/jit; aborting AOJIT recording"
    exit 1
fi

# Configure DNS + install training packages without upgrading bundled core TLS/libc
CORE_PKGS="python3 py3-pip py3-requests sqlite-libs nodejs bzip2 git ripgrep"
EXTRA_PKGS=""
if [ "$AOJIT_MODE" = "full" ]; then
    EXTRA_PKGS="py3-pillow py3-numpy py3-cryptography py3-httpx py3-beautifulsoup4 py3-lxml"
fi

log "Installing guest training packages ($AOJIT_MODE mode)..."
guest_sh "printf 'nameserver 1.1.1.1\nnameserver 8.8.8.8\n' > /etc/resolv.conf; apk update >/dev/null 2>&1; apk add --no-cache $CORE_PKGS $EXTRA_PKGS >/dev/null 2>&1 || true"

# Stage ish-arm64 workloads + Psyche custom workloads + host-made TLS certs
log "Staging AOJIT training workloads and host-generated TLS certificates..."
STAGE="$WORK/stage"
rm -rf "$STAGE"
mkdir -p "$STAGE/aojit" "$STAGE/psyche"
if [ -d "$ISH/benchmark/aojit/guest" ]; then
    cp -R "$ISH/benchmark/aojit/guest/." "$STAGE/aojit/"
fi
cp "$AOT_DIR"/workloads/* "$STAGE/psyche/" 2>/dev/null || true

if [ -d "$STAGE/aojit/net" ]; then
    (
        cd "$STAGE/aojit/net"
        openssl req -x509 -newkey rsa:2048 -nodes -keyout rsa.key -out rsa.crt -days 365 -subj /CN=localhost \
            -addext subjectAltName=DNS:localhost,IP:127.0.0.1 2>/dev/null
        openssl req -x509 -newkey ec -pkeyopt ec_paramgen_curve:P-256 -nodes -keyout ec.key -out ec.crt -days 365 \
            -subj /CN=localhost -addext subjectAltName=DNS:localhost,IP:127.0.0.1 2>/dev/null
    )
fi

( cd "$STAGE" && tar cf "$WORK/stage.tar" aojit psyche )
"$I" -f "$ROOT" /bin/sh -c '
    rm -rf /tmp/aojit /tmp/x
    mkdir -p /tmp/x
    tar xf - -C /tmp/x
    mv /tmp/x/aojit /tmp/aojit
    mv /tmp/x/psyche /tmp/aojit/psyche
    chown -R root:root /tmp/aojit
    if [ -d /tmp/aojit/net ]; then
        cd /tmp/aojit/net && cat /etc/ssl/certs/ca-certificates.crt rsa.crt ec.crt > ca_bundle.pem 2>/dev/null || true
    fi
' < "$WORK/stage.tar" 2>&1 | { grep -v '^NETDIAG' || true; }

# Run guest setup.sh to generate training inputs
SETUP_GROUPS="shell busybox py net"
if [ "$AOJIT_MODE" = "full" ]; then
    SETUP_GROUPS="shell busybox py node net pil charts"
fi
log "Generating training inputs ($SETUP_GROUPS)..."
"$I" -f "$ROOT" /bin/sh /tmp/aojit/setup.sh $SETUP_GROUPS < /dev/null 2>&1 | { grep -v '^NETDIAG' || true; } || true

RECORDED=0
FAILED=0

record_one() {
    local label="$1"
    local out_file="$2"
    local mod_sub="$3"
    local workload="$4"
    local min_tr="$5"

    local rec="$WORK/${label}.jsonl"
    local logf="$WORK/${label}.log"
    rm -f "$rec" "$logf"

    log "Recording $label ($mod_sub) via $workload..."
    if ! env ISH_JIT_PIC=1 ${JIT_ENV_EXTRA:+$JIT_ENV_EXTRA} ISH_JIT_RECORD="$rec" ISH_JIT_RECORD_MOD="$mod_sub" \
        "$I" -f "$ROOT" /bin/sh "$workload" < /dev/null > "$logf" 2>&1; then
        warn "$label workload exited non-zero (inspecting recording count anyway)"
    fi

    if [ ! -f "$rec" ]; then
        warn "$label produced no recording file; skipping"
        FAILED=$((FAILED + 1))
        return 0
    fi

    local count
    count=$(wc -l < "$rec" | tr -d ' ')
    if [ "$count" -lt "$min_tr" ]; then
        warn "$label recorded only $count translations (< floor $min_tr); skipping to avoid degraded image"
        tail -n 15 "$logf" | sed 's/^/   /' >&2 || true
        FAILED=$((FAILED + 1))
        return 0
    fi

    local sym_name
    sym_name=$(basename "$out_file" .S | sed 's/^aot_//' | tr '.-' '__')
    if "$GEN_PY" "$ISH/tools/jit_aot/gen.py" "$rec" "$I" "$ROOT/data" "$WORK/$out_file" --name "$sym_name" > "$WORK/${label}_gen.log" 2>&1; then
        cp "$WORK/$out_file" "$AOT_DIR/$out_file"
        log "✅ $label: $count translations -> $out_file ($(du -h "$AOT_DIR/$out_file" | cut -f1))"
        RECORDED=$((RECORDED + 1))
    else
        warn "$label: gen.py failed"
        tail -n 10 "$WORK/${label}_gen.log" | sed 's/^/   /' >&2 || true
        FAILED=$((FAILED + 1))
    fi
}

# --- Core high-impact set (8 modules) ---
record_one musl      aot_musl_1.2.5-r8.S      "ld-musl"          "/tmp/aojit/shell/musl_train.sh"       2500
record_one busybox   aot_busybox_1.37.0-r8.S  "/bin/busybox"     "/tmp/aojit/busybox/busybox_train.sh"  3500
record_one zlib      aot_zlib_1.3.1-r2.S      "libz.so"          "/tmp/aojit/zlib/zlib_train.sh"        500
record_one libcrypto aot_libcrypto_3.3.2-r4.S "libcrypto.so"     "/tmp/aojit/net/tls_train.sh"          10000
record_one libssl    aot_libssl_3.3.2-r4.S    "libssl.so"        "/tmp/aojit/net/tls_train.sh"          3500
record_one python3   aot_python3_3.12.15-r0.S "libpython3.12"    "/tmp/aojit/py/python_train.sh"        5000
record_one sqlite    aot_sqlite_3.48.0-r4.S   "libsqlite3.so"    "/tmp/aojit/net/sqlite_train.sh"       1500
record_one pcre2     aot_pcre2_10.43-r0.S     "libpcre2-8.so"    "/tmp/aojit/psyche/pcre_train.sh"      2500

# --- Full set extras ---
if [ "$AOJIT_MODE" = "full" ]; then
    record_one nodejs      aot_nodejs_22.23.2-r0.S      "/usr/bin/node"                      "/tmp/aojit/node/node_train.sh"   5000
    record_one pillow      aot_pillow_11.0.0-r0.S       "PIL/_imaging.cpython"               "/tmp/aojit/pil/pil_train.sh"     500
    record_one libwebp     aot_libwebp_1.4.0-r0.S       "libwebp.so"                         "/tmp/aojit/pil/pil_train.sh"     300
    record_one libjpeg     aot_libjpeg_3.0.4-r0.S       "libjpeg.so"                         "/tmp/aojit/pil/pil_train.sh"     300
    record_one numpy       aot_numpy_2.1.3-r0.S         "_multiarray_umath"                  "/tmp/aojit/doc/numpy_train.sh"   500
    record_one py_json     aot_py_json_3.12.15-r0.S     "lib-dynload/_json.cpython-312"      "/tmp/aojit/pyext/pyext_train.sh" 100
    record_one py_hashlib  aot_py_hashlib_3.12.15-r0.S  "lib-dynload/_hashlib.cpython-312"   "/tmp/aojit/pyext/pyext_train.sh" 50
    record_one py_blake2   aot_py_blake2_3.12.15-r0.S   "lib-dynload/_blake2.cpython-312"    "/tmp/aojit/pyext/pyext_train.sh" 50
    record_one py_struct   aot_py_struct_3.12.15-r0.S   "lib-dynload/_struct.cpython-312"    "/tmp/aojit/pyext/pyext_train.sh" 100
    record_one py_datetime aot_py_datetime_3.12.15-r0.S "lib-dynload/_datetime.cpython-312"  "/tmp/aojit/pyext/pyext_train.sh" 100
    record_one py_binascii aot_py_binascii_3.12.15-r0.S "lib-dynload/binascii.cpython-312"   "/tmp/aojit/pyext/pyext_train.sh" 50
    record_one py_math     aot_py_math_3.12.15-r0.S     "lib-dynload/math.cpython-312"       "/tmp/aojit/pyext/pyext_train.sh" 50
    record_one py_zlib     aot_py_zlib_3.12.15-r0.S     "lib-dynload/zlib.cpython-312"       "/tmp/aojit/pyext/pyext_train.sh" 50
    record_one py_socket   aot_py_socket_3.12.15-r0.S   "lib-dynload/_socket.cpython-312"    "/tmp/aojit/pyext/pyext_train.sh" 100
    record_one py_select   aot_py_select_3.12.15-r0.S   "lib-dynload/select.cpython-312"     "/tmp/aojit/pyext/pyext_train.sh" 50
fi

log "Recorded $RECORDED image(s) ($FAILED skipped). Summary:"
python3 "$AOT_DIR/tools/image_info.py" "$AOT_DIR" || true

log "Assembling $OUT_LIB via deps/build_aot.sh..."
PLATFORM="$PLATFORM" bash "$REPO/deps/build_aot.sh"

# In CI, free the huge intermediate .S text files + scratch dir once libish_aot.a is built.
if [ "${CI:-}" = "true" ]; then
    rm -f "$AOT_DIR"/aot_*.S
    rm -rf "$AOT_DIR/.build" "$AOT_DIR/.build-iphonesimulator" "$WORK"
fi

log "Final archive: $(ls -lh "$OUT_LIB")"
