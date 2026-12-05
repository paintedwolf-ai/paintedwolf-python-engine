#!/usr/bin/env bash
# Reproducible PY07 target builder for darwin-arm64, linux-amd64, and linux-arm64.
# Common ABI, metering, WABT translation, C compilation, producer tests, and
# packaging live here; platform-specific link/sign/symbol-audit steps live in
# scripts/targets/<platform>.sh.
# Usage: scripts/build_target.sh <python.wasm> <stdlib_dir> <cache_dir> <work_dir> <out_dir> <source_commit>
set -euo pipefail

PYTHON_WASM="$1"
STDLIB_DIR="$2"
CACHE_DIR="$3"
WORK_DIR="$4"
OUT_DIR="$5"
SOURCE_COMMIT="$6"

REPO_ROOT="$(cd "$(dirname "$0")/.." && pwd)"
ENGINE_TAG="pw-cpython-wasi-engine-v0.6.1"
WABT_VERSION="1.0.42"
WABT_URL="https://github.com/WebAssembly/wabt/releases/download/1.0.42/wabt-1.0.42.tar.xz"
WABT_SHA256="a76cda3c174a43097863a07fc0b0c202f770f53e21806ea2636f167d1ffb1e30"
CPYTHON_WASM_SHA256="be0a1d02d3fae2b9e69513f76bab1ae98f2981729ca6ed0ff78b08c644cf18df"
METERED_WASM_SHA256="a699cd6448c346ff92c60c8869cec49a358b9cf27b79795e810139163e868a21"

resolve_target_platform() {
  if [[ -n "${PW_TARGET_PLATFORM:-}" ]]; then
    echo "$PW_TARGET_PLATFORM"
    return 0
  fi
  local os arch
  os="$(uname -s)"
  arch="$(uname -m)"
  case "$os/$arch" in
    Darwin/arm64) echo "darwin-arm64" ;;
    Linux/x86_64) echo "linux-amd64" ;;
    Linux/aarch64) echo "linux-arm64" ;;
    *)
      echo "Unsupported platform: $os/$arch" >&2
      return 1
      ;;
  esac
}

TARGET_PLATFORM="$(resolve_target_platform)"
TARGET_ADAPTER="$REPO_ROOT/scripts/targets/${TARGET_PLATFORM}.sh"
if [[ ! -f "$TARGET_ADAPTER" ]]; then
  echo "ERROR: No target adapter found for platform '$TARGET_PLATFORM' ($TARGET_ADAPTER)" >&2
  exit 1
fi
TARGET_CFLAGS=()
# shellcheck source=/dev/null
source "$TARGET_ADAPTER"
JOBS="$(target_jobs)"

mkdir -p "$CACHE_DIR" "$WORK_DIR" "$OUT_DIR"
CACHE_DIR="$(cd "$CACHE_DIR" && pwd)"
WORK_DIR="$(cd "$WORK_DIR" && pwd)"
OUT_DIR="$(cd "$OUT_DIR" && pwd)"

# 1. Verify pinned python.wasm
GOT_WASM_SHA="$(target_sha256 "$PYTHON_WASM" | awk '{print $1}')"
if [[ "$GOT_WASM_SHA" != "$CPYTHON_WASM_SHA256" ]]; then
  echo "ERROR: python.wasm sha256 mismatch: got $GOT_WASM_SHA want $CPYTHON_WASM_SHA256" >&2
  exit 1
fi
echo "[1/7] Verified python.wasm ($GOT_WASM_SHA)"

# 2. Run authoritative InstrumentWasmFuel + byte-equivalence test
(cd "$REPO_ROOT/cmd/meter" && PW_PY07_CPYTHON_WASM="$PYTHON_WASM" go test -v ./...)
(cd "$REPO_ROOT/cmd/meter" && go run . "$PYTHON_WASM" "$WORK_DIR/metered.wasm" "$METERED_WASM_SHA256")
echo "[2/7] Metered python.wasm verified ($METERED_WASM_SHA256)"

# 3. Fetch, verify, and build pinned upstream WABT 1.0.42 (wasm2c only)
WABT_TAR="$CACHE_DIR/wabt-$WABT_VERSION.tar.xz"
if [[ ! -f "$WABT_TAR" ]]; then
  curl -fsSL -o "$WABT_TAR.tmp" "$WABT_URL"
  mv "$WABT_TAR.tmp" "$WABT_TAR"
fi
GOT_WABT_SHA="$(target_sha256 "$WABT_TAR" | awk '{print $1}')"
if [[ "$GOT_WABT_SHA" != "$WABT_SHA256" ]]; then
  echo "ERROR: wabt-$WABT_VERSION.tar.xz sha256 mismatch: got $GOT_WABT_SHA want $WABT_SHA256" >&2
  exit 1
fi

WABT_SRC="$CACHE_DIR/wabt-$WABT_VERSION"
WABT_BIN="$WABT_SRC/build/wasm2c"
if [[ ! -x "$WABT_BIN" ]]; then
  rm -rf "$WABT_SRC"
  tar -xf "$WABT_TAR" -C "$CACHE_DIR"
  cmake -S "$WABT_SRC" -B "$WABT_SRC/build" \
    -DCMAKE_BUILD_TYPE=Release \
    -DBUILD_TESTS=OFF \
    -DBUILD_LIBWASM=OFF \
    -DUSE_INTERNAL_SHA256=ON
  cmake --build "$WABT_SRC/build" --target wasm2c -j"$JOBS"
fi
"$WABT_BIN" --version
echo "[3/7] Verified WABT $WABT_VERSION ($WABT_BIN)"

# 4. Translate metered.wasm -> C with wasm2c --num-outputs=16 -n pw
GEN_DIR="$WORK_DIR/gen"
rm -rf "$GEN_DIR"
mkdir -p "$GEN_DIR"
"$WABT_BIN" --num-outputs=16 -n pw "$WORK_DIR/metered.wasm" -o "$GEN_DIR/guest.c"
cp "$WABT_SRC"/wasm2c/*.h \
   "$WABT_SRC"/wasm2c/*.inc \
   "$WABT_SRC/wasm2c/wasm-rt-impl.c" \
   "$WABT_SRC/wasm2c/wasm-rt-mem-impl.c" \
   "$WABT_SRC/wasm2c/wasm-rt-exceptions-impl.c" \
   "$GEN_DIR/"
cp "$REPO_ROOT/include/pw_py_engine.h" "$GEN_DIR/"

python3 "$REPO_ROOT/scripts/generate_bridge.py" \
  --guest-h "$GEN_DIR/guest.h" \
  --imports-json "$REPO_ROOT/imports.json" \
  --out-c "$GEN_DIR/pw_py_bridge.c"
echo "[4/7] Generated wasm2c C sources and verified 43-import bridge"

# 5. Compile objects with release optimization + explicit bounds/stack checks and link shared library
OBJ_DIR="$WORK_DIR/obj"
rm -rf "$OBJ_DIR"
mkdir -p "$OBJ_DIR"

MANIFEST_CFLAGS=(
  -O1 -g0 -fPIC -fvisibility=hidden
  -DWASM_RT_MEMCHECK_BOUNDS_CHECK=1
  -DWASM_RT_STACK_DEPTH_COUNT=1
  -DWASM_RT_USE_SEGUE=0
  ${TARGET_CFLAGS[@]+"${TARGET_CFLAGS[@]}"}
)
COMMON_CFLAGS=(
  "${MANIFEST_CFLAGS[@]}"
  -ffile-prefix-map="$WORK_DIR=/build"
  -ffile-prefix-map="$REPO_ROOT=/src"
  -ffile-prefix-map="$CACHE_DIR=/cache"
  -I"$GEN_DIR"
)

printf '%s\n' "$GEN_DIR"/guest_*.c "$GEN_DIR"/wasm-rt-impl.c "$GEN_DIR"/wasm-rt-mem-impl.c "$GEN_DIR"/wasm-rt-exceptions-impl.c | \
  xargs -P"$JOBS" -I{} sh -c '
    src="$1"; obj_dir="$2"; shift 2
    base="$(basename "$src" .c)"
    cc "$@" -c "$src" -o "$obj_dir/$base.o"
  ' _ {} "$OBJ_DIR" "${COMMON_CFLAGS[@]}"

cc "${COMMON_CFLAGS[@]}" \
  -DPW_PY_ENGINE_TAG="\"$ENGINE_TAG\"" \
  -DPW_PY_SOURCE_COMMIT="\"$SOURCE_COMMIT\"" \
  -DPW_PY_PLATFORM="\"$PLATFORM\"" \
  -DPW_PY_CPYTHON_WASM_SHA256="\"$CPYTHON_WASM_SHA256\"" \
  -DPW_PY_METERED_WASM_SHA256="\"$METERED_WASM_SHA256\"" \
  -DPW_PY_WABT_VERSION="\"$WABT_VERSION\"" \
  -c "$GEN_DIR/pw_py_bridge.c" -o "$OBJ_DIR/pw_py_bridge.o"

LIB_PATH="$WORK_DIR/$LIB_NAME"
target_link_and_sign "$REPO_ROOT" "$OBJ_DIR" "$LIB_PATH"
echo "[5/7] Built $LIB_PATH ($(wc -c < "$LIB_PATH") bytes)"

# 6. Audit exported symbols (must be ONLY the 7 pw_py_* entry points)
echo "[6/7] Auditing exported symbols:"
target_audit_symbols "$LIB_PATH"

# 7. Run independent C producer test suite via dlopen()
cc -O2 -Wall -Wextra -I"$REPO_ROOT/include" "$REPO_ROOT/tests/test_engine.c" -o "$WORK_DIR/test_engine" -ldl -lpthread
"$WORK_DIR/test_engine" "$LIB_PATH" "$STDLIB_DIR" | tee "$OUT_DIR/producer-test-$PLATFORM.log"

# Package release archive
STAGE="$WORK_DIR/stage-$PLATFORM"
rm -rf "$STAGE"
mkdir -p "$STAGE/include" "$STAGE/LICENSES"
cp "$LIB_PATH" "$STAGE/$LIB_NAME"
cp "$REPO_ROOT/include/pw_py_engine.h" "$STAGE/include/pw_py_engine.h"
cp "$REPO_ROOT/imports.json" "$STAGE/imports.json"
cp "$REPO_ROOT/LICENSES/"* "$STAGE/LICENSES/"
cp "$WABT_SRC/LICENSE" "$STAGE/LICENSES/WABT-UPSTREAM-LICENSE.txt"

LIB_SHA="$(target_sha256 "$STAGE/$LIB_NAME" | awk '{print $1}')"
HDR_SHA="$(target_sha256 "$STAGE/include/pw_py_engine.h" | awk '{print $1}')"
INV_SHA="$(target_sha256 "$STAGE/imports.json" | awk '{print $1}')"
CC_VER="$(cc --version | head -n1 | tr '"' "'")"
COMPILE_FLAGS_JSON="$(python3 -c 'import json, sys; print(json.dumps(sys.argv[1:]))' "${MANIFEST_CFLAGS[@]}")"

cat > "$STAGE/artifact-manifest.json" <<EOF
{
  "schema_version": "paintedwolf.native-python-engine-artifact/v1",
  "engine_tag": "$ENGINE_TAG",
  "source_commit": "$SOURCE_COMMIT",
  "platform": "$PLATFORM",
  "abi_version": 1,
  "abi_header_sha256": "$HDR_SHA",
  "library_name": "$LIB_NAME",
  "library_sha256": "$LIB_SHA",
  "cpython_version": "3.12.0",
  "cpython_wasm_sha256": "$CPYTHON_WASM_SHA256",
  "metered_wasm_sha256": "$METERED_WASM_SHA256",
  "fuel_algorithm_version": "pw-loop-func-i64/v1",
  "wabt_version": "$WABT_VERSION",
  "wabt_source_sha256": "$WABT_SHA256",
  "import_count": 43,
  "import_inventory_sha256": "$INV_SHA",
  "toolchain": "$CC_VER",
  "compile_flags": $COMPILE_FLAGS_JSON,
  "codesign_hardened": $CODESIGN_HARDENED,
  "jit_entitlements": []
}
EOF

(cd "$STAGE" && target_sha256 "$LIB_NAME" include/pw_py_engine.h imports.json artifact-manifest.json LICENSES/* > SHA256SUMS)

ARCHIVE_NAME="$ENGINE_TAG-$PLATFORM.tar.gz"
find "$STAGE" -name '._*' -delete
python3 - "$STAGE" "$OUT_DIR/$ARCHIVE_NAME" "${SOURCE_DATE_EPOCH:-1700000000}" "$WORK_DIR" "$REPO_ROOT" "$CACHE_DIR" "${HOME:-}" "$(id -un)" <<'PYEOF'
import gzip, sys, tarfile
from pathlib import Path
stage = Path(sys.argv[1])
archive_path = Path(sys.argv[2])
epoch = int(sys.argv[3])
work_dir, repo_root, cache_dir, home_dir, user_name = sys.argv[4:9]

forbidden = []
for token in (work_dir, repo_root, cache_dir, home_dir):
    if token and len(token) > 3 and token not in ("/", "/tmp", "/usr", "/var"):
        forbidden.append(token.encode("utf-8"))
if user_name and len(user_name) >= 3 and user_name not in ("root", "bin", "sys", "usr", "lib", "var", "tmp", "opt"):
    forbidden.append(f"/{user_name}/".encode("utf-8"))

leaks = []
for p in sorted(stage.rglob("*")):
    if not p.is_file() or p.name.startswith("._"):
        continue
    data = p.read_bytes()
    for pat in forbidden:
        if pat in data:
            leaks.append((p.relative_to(stage).as_posix(), pat.decode("utf-8", errors="replace"), data.count(pat)))
if leaks:
    for rel, pat, cnt in leaks[:20]:
        print(f"ERROR: host path leak in staged target member {rel}: {pat!r} ({cnt} occurrences)", file=sys.stderr)
    sys.exit(1)

members = sorted(
    [p for p in stage.rglob("*") if not p.name.startswith("._")],
    key=lambda p: p.relative_to(stage).as_posix(),
)
with open(archive_path, "wb") as raw_f:
    with gzip.GzipFile(filename="", mode="wb", fileobj=raw_f, mtime=0) as gz_f:
        with tarfile.open(fileobj=gz_f, mode="w", format=tarfile.GNU_FORMAT) as tf:
            for p in members:
                arcname = p.relative_to(stage).as_posix()
                ti = tf.gettarinfo(str(p), arcname=arcname)
                ti.uid = 0
                ti.gid = 0
                ti.uname = ""
                ti.gname = ""
                ti.mtime = epoch
                if ti.isdir():
                    ti.mode = 0o755
                elif ti.isfile():
                    ti.mode = 0o755 if (ti.mode & 0o111) else 0o644
                if ti.isfile():
                    with open(p, "rb") as f:
                        tf.addfile(ti, f)
                else:
                    tf.addfile(ti)
with tarfile.open(archive_path, "r:gz") as tf:
    bad = [m.name for m in tf.getmembers() if any(part.startswith("._") for part in m.name.split("/"))]
    if bad:
        print(f"ERROR: AppleDouble ._* metadata entries found in {archive_path.name}: {bad[:5]}", file=sys.stderr)
        sys.exit(1)
print(f"Verified zero host-path leaks and zero AppleDouble entries in {archive_path.name} ({len(members)} members)")
PYEOF
cp "$STAGE/artifact-manifest.json" "$OUT_DIR/artifact-manifest-$PLATFORM.json"
(cd "$OUT_DIR" && target_sha256 "$ARCHIVE_NAME" "artifact-manifest-$PLATFORM.json" > "SHA256SUMS-$PLATFORM")
echo "[7/7] Packaged $OUT_DIR/$ARCHIVE_NAME"
cat "$OUT_DIR/SHA256SUMS-$PLATFORM"
