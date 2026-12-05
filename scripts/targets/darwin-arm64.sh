# Target adapter for darwin-arm64 (macOS Apple Silicon).
# Sourced by scripts/build_target.sh; owns platform-specific toolchain, link,
# hardened-runtime codesign, and Mach-O exported-symbol audit steps.

PLATFORM="darwin-arm64"
LIB_NAME="libpw_cpython_wasi.dylib"
CODESIGN_HARDENED="true"
DARWIN_MINOS="14.0"
TARGET_CFLAGS=("-mmacosx-version-min=${DARWIN_MINOS}")

target_sha256() {
  shasum -a 256 "$@"
}

target_jobs() {
  sysctl -n hw.ncpu
}

target_link_and_sign() {
  local repo_root="$1"
  local obj_dir="$2"
  local lib_path="$3"
  cc -dynamiclib -mmacosx-version-min="${DARWIN_MINOS}" -o "$lib_path" "$obj_dir"/*.o \
    -Wl,-install_name,@rpath/"$LIB_NAME" \
    -Wl,-exported_symbols_list,"$repo_root/exports/darwin.exp" \
    -lm -lpthread
  codesign --force --sign - --options runtime --timestamp=none "$lib_path"
  codesign --verify --verbose=2 "$lib_path"
  echo "--- codesign entitlements check ---"
  codesign -d --entitlements - "$lib_path" 2>&1 || true
}

target_audit_macho_minos() {
  local lib_path="$1"
  local max_minos="${DARWIN_MINOS}"
  echo "--- Mach-O LC_BUILD_VERSION audit (max minos ${max_minos}) ---"
  python3 - "$max_minos" "$lib_path" <<'PY'
import re
import subprocess
import sys

max_str = sys.argv[1]
lib_path = sys.argv[2]
text = subprocess.check_output(["otool", "-l", lib_path], text=True)

def parse_ver(v: str):
    parts = [int(p) for p in v.strip().split(".")]
    while len(parts) < 3:
        parts.append(0)
    return tuple(parts[:3])

blocks = []
lines = text.splitlines()
for i, line in enumerate(lines):
    if re.search(r"\bcmd\s+LC_BUILD_VERSION\b", line):
        block = [lines[i - 1]] if i > 0 else []
        j = i
        while j < len(lines):
            if j > i and lines[j].startswith("Load command "):
                break
            block.append(lines[j])
            j += 1
        blocks.append("\n".join(block))

if not blocks:
    print("ERROR: Missing LC_BUILD_VERSION load command in Mach-O binary", file=sys.stderr)
    sys.exit(1)

max_ver = parse_ver(max_str)
found_minos = []
for block in blocks:
    print(block)
    m = re.search(r"^\s*minos\s+([0-9]+(?:\.[0-9]+)*)\s*$", block, re.MULTILINE)
    if not m:
        print("ERROR: LC_BUILD_VERSION block missing minos field", file=sys.stderr)
        sys.exit(1)
    got_str = m.group(1)
    found_minos.append(got_str)
    if parse_ver(got_str) > max_ver:
        print(
            f"ERROR: Mach-O minos {got_str} exceeds macOS deployment floor {max_str}",
            file=sys.stderr,
        )
        sys.exit(1)

print(f"OK: LC_BUILD_VERSION minos={','.join(found_minos)} <= {max_str}")
PY
}

target_audit_symbols() {
  local lib_path="$1"
  local exported non_pw
  exported="$(nm -gU "$lib_path" | awk '{print $3}' | sort)"
  echo "$exported"
  non_pw="$(echo "$exported" | grep -v '^_pw_py_' || true)"
  if [[ -n "$non_pw" ]]; then
    echo "ERROR: Unexpected exported symbols found: $non_pw" >&2
    return 1
  fi
  target_audit_macho_minos "$lib_path"
}
