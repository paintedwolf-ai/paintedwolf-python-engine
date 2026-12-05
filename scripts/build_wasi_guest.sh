#!/usr/bin/env bash
# Reproducible cumulative source builder for CPython 3.12.0/WASI (pw-cpython-wasi-engine-v0.6.0)
# with statically linked zlib 1.3.1, bzip2 1.0.8, sqlite3 3.45.3, libjpeg 9f,
# libxml2 2.12.9 (--without-http --without-ftp), libxslt 1.1.42,
# and built-in Pillow 13.0.0 (PIL._imaging), lxml 5.3.0 (lxml.etree, lxml._elementpath),
# regex 2024.11.6 (regex._regex), NumPy 1.26.4 (lapack_lite), and pandas 2.2.3 (44 _libs modules).
#
# Usage: scripts/build_wasi_guest.sh <cache_dir> <work_dir> <out_dir>
set -euo pipefail

mkdir -p "$1" "$2" "$3"
CACHE_DIR="$(cd "$1" && pwd)"
WORK_DIR="$(cd "$2" && pwd)"
OUT_DIR="$(cd "$3" && pwd)"
JOBS="${JOBS:-$(nproc 2>/dev/null || sysctl -n hw.ncpu)}"
BUILD_PYTHON="${BUILD_PYTHON:-$(command -v python3.12 || command -v python3)}"
GUEST_ARCHIVE_NAME="python-3.12.0-wasi-v0.6.0.tar.gz"

DL="$CACHE_DIR/downloads"
SYSROOT="$WORK_DIR/wasi-deps"
mkdir -p "$DL" "$WORK_DIR/src" "$SYSROOT/include" "$SYSROOT/lib" "$OUT_DIR/bin" "$OUT_DIR/lib" "$OUT_DIR/LICENSES"

fetch_verified() {
  local name="$1" url="$2" want_sha="$3"
  local dst="$DL/$name"
  if [[ ! -f "$dst" ]]; then
    curl -fsSL --retry 3 -o "$dst.tmp" "$url"
    mv "$dst.tmp" "$dst"
  fi
  local got_sha
  got_sha="$(sha256sum "$dst" | awk '{print $1}')"
  if [[ "$got_sha" != "$want_sha" ]]; then
    echo "ERROR: $name sha256 mismatch: got $got_sha want $want_sha" >&2
    exit 1
  fi
}

# Pinned upstream inputs (matching lock.json)
fetch_verified wasi-sdk-20.0-linux.tar.gz     "https://github.com/WebAssembly/wasi-sdk/releases/download/wasi-sdk-20/wasi-sdk-20.0-linux.tar.gz"                 "7030139d495a19fbeccb9449150c2b1531e15d8fb74419872a719a7580aad0f9"
fetch_verified Python-3.12.0.tar.xz           "https://www.python.org/ftp/python/3.12.0/Python-3.12.0.tar.xz"                                                  "795c34f44df45a0e9b9710c8c71c15c671871524cd412ca14def212e8ccb155d"
fetch_verified zlib-1.3.1.tar.xz              "https://github.com/madler/zlib/releases/download/v1.3.1/zlib-1.3.1.tar.xz"                                      "38ef96b8dfe510d42707d9c781877914792541133e1870841463bfa73f883e32"
fetch_verified bzip2-1.0.8.tar.gz             "https://sourceware.org/pub/bzip2/bzip2-1.0.8.tar.gz"                                                            "ab5a03176ee106d3f0fa90e381da478ddae405918153cca248e682cd0c4a2269"
fetch_verified sqlite-autoconf-3450300.tar.gz "https://www.sqlite.org/2024/sqlite-autoconf-3450300.tar.gz"                                                     "b2809ca53124c19c60f42bf627736eae011afdcc205bb48270a5ee9a38191531"
fetch_verified jpegsrc.v9f.tar.gz             "https://www.ijg.org/files/jpegsrc.v9f.tar.gz"                                                                   "04705c110cb2469caa79fb71fba3d7bf834914706e9641a4589485c1f832565b"
fetch_verified libxml2-2.12.9.tar.xz          "https://download.gnome.org/sources/libxml2/2.12/libxml2-2.12.9.tar.xz"                                          "59912db536ab56a3996489ea0299768c7bcffe57169f0235e7f962a91f483590"
fetch_verified libxslt-1.1.42.tar.xz          "https://download.gnome.org/sources/libxslt/1.1/libxslt-1.1.42.tar.xz"                                           "85ca62cac0d41fc77d3f6033da9df6fd73d20ea2fc18b0a3609ffb4110e1baeb"
fetch_verified pillow-13.0.0.tar.gz           "https://files.pythonhosted.org/packages/ce/a4/9cc30690a394a8305e8be4c9036aa16d0dfddadd09079860b582f562496d/pillow-13.0.0.tar.gz" "cdcd1ba258178f7356d74170c9a81ba4eab6a5d55748bc402a5a2a6fe6be3510"
fetch_verified lxml-5.3.0.tar.gz              "https://files.pythonhosted.org/packages/source/l/lxml/lxml-5.3.0.tar.gz"                                        "4e109ca30d1edec1ac60cdbe341905dc3b8f55b16855e03a54aaf59e51ec8c6f"
fetch_verified regex-2024.11.6.tar.gz         "https://files.pythonhosted.org/packages/8e/5f/bd69653fbfb76cf8604468d3b4ec4c403197144c7bfe0e6a5fc9e02a07cb/regex-2024.11.6.tar.gz" "7ab159b063c52a0333c884e4679f8d7a85112ee3078fe3d9004b2dd875585519"
fetch_verified numpy-1.26.4.tar.gz            "https://files.pythonhosted.org/packages/source/n/numpy/numpy-1.26.4.tar.gz"                                     "2a02aba9ed12e4ac4eb3ea9421c420301a0c6460d9830d74a9df87efa4912010"
fetch_verified pandas-2.2.3.tar.gz            "https://files.pythonhosted.org/packages/source/p/pandas/pandas-2.2.3.tar.gz"                                    "4f18ba62b61d7e192368b84517265a99b4d7ee8912f8708660fb4a366cc82667"

WASI_SDK="$CACHE_DIR/wasi-sdk-20.0"
if [[ ! -x "$WASI_SDK/bin/clang" ]]; then
  rm -rf "$WASI_SDK"
  tar -xzf "$DL/wasi-sdk-20.0-linux.tar.gz" -C "$CACHE_DIR"
fi

# Pinned build-time-only Python toolchain venv (Cython 3.0.11, meson 1.5.2, versioneer 0.29)
BUILD_VENV="$CACHE_DIR/build-venv"
if [[ ! -x "$BUILD_VENV/bin/meson" || ! -x "$BUILD_VENV/bin/cython" ]]; then
  rm -rf "$BUILD_VENV"
  "$BUILD_PYTHON" -m venv "$BUILD_VENV"
  "$BUILD_VENV/bin/pip" install --quiet --no-input "Cython==3.0.11" "meson==1.5.2" "versioneer==0.29"
fi
if ! command -v ninja >/dev/null 2>&1; then
  "$BUILD_VENV/bin/pip" install --quiet --no-input "ninja==1.10.1"
fi
export PATH="$BUILD_VENV/bin:$PATH"

CLANG="$WASI_SDK/bin/clang"
CLANGXX="$WASI_SDK/bin/clang++"
WASI_SYSROOT="$WASI_SDK/share/wasi-sysroot"
AR="$WASI_SDK/bin/llvm-ar"
RANLIB="$WASI_SDK/bin/llvm-ranlib"
export CC="$CLANG --sysroot=$WASI_SYSROOT"
export CXX="$CLANGXX --sysroot=$WASI_SYSROOT"
export AR RANLIB
export NM="$WASI_SDK/bin/llvm-nm"
export STRIP="$WASI_SDK/bin/llvm-strip"
export READELF="$WASI_SDK/bin/llvm-readelf"
WASI_CFLAGS="-O2 -g0 -I$SYSROOT/include -D_WASI_EMULATED_SIGNAL -D_WASI_EMULATED_PROCESS_CLOCKS"

# Minimal WASI setjmp.h shim (MVP Wasm has no native setjmp; fatal libjpeg ERREXIT traps cleanly).
cat > "$SYSROOT/include/setjmp.h" <<'EOF'
#ifndef PW_WASI_SETJMP_H
#define PW_WASI_SETJMP_H
typedef int jmp_buf[1];
static inline int setjmp(jmp_buf env) { (void)env; return 0; }
static inline _Noreturn void longjmp(jmp_buf env, int val) { (void)env; (void)val; __builtin_trap(); }
#endif
EOF

# 1. zlib 1.3.1
if [[ ! -f "$SYSROOT/lib/libz.a" ]]; then
  rm -rf "$WORK_DIR/src/zlib-1.3.1"
  tar -xf "$DL/zlib-1.3.1.tar.xz" -C "$WORK_DIR/src"
  (cd "$WORK_DIR/src/zlib-1.3.1" && CFLAGS="$WASI_CFLAGS" ./configure --static --prefix="$SYSROOT" && make -j"$JOBS" libz.a && cp libz.a "$SYSROOT/lib/" && cp zlib.h zconf.h "$SYSROOT/include/")
fi

# 2. bzip2 1.0.8
if [[ ! -f "$SYSROOT/lib/libbz2.a" ]]; then
  rm -rf "$WORK_DIR/src/bzip2-1.0.8"
  tar -xzf "$DL/bzip2-1.0.8.tar.gz" -C "$WORK_DIR/src"
  (cd "$WORK_DIR/src/bzip2-1.0.8" && make -j"$JOBS" CC="$CC" AR="$AR" RANLIB="$RANLIB" CFLAGS="$WASI_CFLAGS" libbz2.a && cp libbz2.a "$SYSROOT/lib/" && cp bzlib.h "$SYSROOT/include/")
fi

# 3. sqlite3 3.45.3
if [[ ! -f "$SYSROOT/lib/libsqlite3.a" ]]; then
  rm -rf "$WORK_DIR/src/sqlite-autoconf-3450300"
  tar -xzf "$DL/sqlite-autoconf-3450300.tar.gz" -C "$WORK_DIR/src"
  (
    cd "$WORK_DIR/src/sqlite-autoconf-3450300"
    $CC $WASI_CFLAGS -DSQLITE_THREADSAFE=0 -DSQLITE_OMIT_LOAD_EXTENSION=1 -DSQLITE_ENABLE_FTS5=1 -DSQLITE_ENABLE_JSON1=1 -DSQLITE_ENABLE_RTREE=1 -c sqlite3.c -o sqlite3.o
    "$AR" rcs "$SYSROOT/lib/libsqlite3.a" sqlite3.o
    "$RANLIB" "$SYSROOT/lib/libsqlite3.a"
    cp sqlite3.h sqlite3ext.h "$SYSROOT/include/"
  )
fi

# 4. libjpeg 9f
if [[ ! -f "$SYSROOT/lib/libjpeg.a" ]]; then
  rm -rf "$WORK_DIR/src/jpeg-9f"
  tar -xzf "$DL/jpegsrc.v9f.tar.gz" -C "$WORK_DIR/src"
  (
    cd "$WORK_DIR/src/jpeg-9f"
    CFLAGS="$WASI_CFLAGS" ./configure --host=wasm32-unknown-wasi --build="$(./config.guess)" --prefix="$SYSROOT" --enable-static --disable-shared
    make -j"$JOBS" libjpeg.la
    make install-libLTLIBRARIES install-includeHEADERS
    cp jconfig.h "$SYSROOT/include/"
  )
fi

# 5. libxml2 2.12.9 (--without-http --without-ftp)
if [[ ! -f "$SYSROOT/lib/libxml2.a" ]]; then
  rm -rf "$WORK_DIR/src/libxml2-2.12.9"
  tar -xf "$DL/libxml2-2.12.9.tar.xz" -C "$WORK_DIR/src"
  (
    cd "$WORK_DIR/src/libxml2-2.12.9"
    python3 -c '
p = "xmlIO.c"
s = open(p).read()
s = s.replace("int duped_fd = dup(fileno(stdin));", "int duped_fd = -1; /* WASI has no dup() */")
s = s.replace("int duped_fd = dup(fileno(stdout));", "int duped_fd = -1; /* WASI has no dup() */")
open(p, "w").write(s)
'
    CFLAGS="$WASI_CFLAGS" LDFLAGS="-L$SYSROOT/lib -lwasi-emulated-signal -lwasi-emulated-process-clocks" \
      ./configure --host=wasm32-unknown-wasi --build="$(./config.guess)" --prefix="$SYSROOT" \
        --enable-static --disable-shared --without-python --without-http --without-ftp --without-threads \
        --without-lzma --without-iconv --without-icu --without-readline --without-history --without-modules --with-zlib="$SYSROOT"
    make -j"$JOBS" libxml2.la
    make install-libLTLIBRARIES install-binSCRIPTS install-pkgconfigDATA || true
    make -C include install
  )
fi

# 6. libxslt 1.1.42
if [[ ! -f "$SYSROOT/lib/libxslt.a" ]]; then
  rm -rf "$WORK_DIR/src/libxslt-1.1.42"
  tar -xf "$DL/libxslt-1.1.42.tar.xz" -C "$WORK_DIR/src"
  (
    cd "$WORK_DIR/src/libxslt-1.1.42"
    CFLAGS="$WASI_CFLAGS -I$SYSROOT/include/libxml2" LDFLAGS="-L$SYSROOT/lib -lwasi-emulated-signal -lwasi-emulated-process-clocks" \
    LIBXML_CFLAGS="-I$SYSROOT/include/libxml2" LIBXML_LIBS="-L$SYSROOT/lib -lxml2 -lz -lm" \
      ./configure --host=wasm32-unknown-wasi --build="$(./config.guess)" --prefix="$SYSROOT" \
        --enable-static --disable-shared --without-python --without-crypto --without-plugins --without-debugger --with-libxml-prefix="$SYSROOT"
    make -j"$JOBS" -C libxslt
    make -j"$JOBS" -C libexslt
    make -C libxslt install
    make -C libexslt install
  )
fi

# 7. CPython 3.12.0 core static build
PY_SRC="$WORK_DIR/src/Python-3.12.0"
PIL_SRC="$WORK_DIR/src/pillow-13.0.0"
LXML_SRC="$WORK_DIR/src/lxml-5.3.0"
REGEX_SRC="$WORK_DIR/src/regex-2024.11.6"
NP_SRC="$WORK_DIR/src/numpy-1.26.4"
PD_SRC="$WORK_DIR/src/pandas-2.2.3"
PY_BUILD="$WORK_DIR/build-python-wasi"

[[ -d "$PY_SRC" ]]    || tar -xf "$DL/Python-3.12.0.tar.xz" -C "$WORK_DIR/src"
[[ -d "$PIL_SRC" ]]   || tar -xzf "$DL/pillow-13.0.0.tar.gz" -C "$WORK_DIR/src"
[[ -d "$LXML_SRC" ]]  || tar -xzf "$DL/lxml-5.3.0.tar.gz" -C "$WORK_DIR/src"
[[ -d "$REGEX_SRC" ]] || tar -xzf "$DL/regex-2024.11.6.tar.gz" -C "$WORK_DIR/src"
[[ -d "$NP_SRC" ]]    || tar -xzf "$DL/numpy-1.26.4.tar.gz" -C "$WORK_DIR/src"
[[ -d "$PD_SRC" ]]    || tar -xzf "$DL/pandas-2.2.3.tar.gz" -C "$WORK_DIR/src"

cat > "$PY_SRC/Modules/Setup.local" <<EOF
*static*
zlib zlibmodule.c -I$SYSROOT/include $SYSROOT/lib/libz.a
_bz2 _bz2module.c -I$SYSROOT/include $SYSROOT/lib/libbz2.a
_sqlite3 _sqlite/blob.c _sqlite/connection.c _sqlite/cursor.c _sqlite/microprotocols.c _sqlite/module.c _sqlite/prepare_protocol.c _sqlite/row.c _sqlite/statement.c _sqlite/util.c -I$PY_SRC/Modules/_sqlite -I$SYSROOT/include -DMODULE_NAME='\"sqlite3\"' $SYSROOT/lib/libsqlite3.a
EOF

if [[ ! -f "$PY_BUILD/libpython3.12.a" || ! -f "$PY_BUILD/Programs/python.o" ]]; then
  rm -rf "$PY_BUILD"
  mkdir -p "$PY_BUILD"
  (
    cd "$PY_BUILD"
    CONFIG_SITE="$PY_SRC/Tools/wasm/config.site-wasm32-wasi" \
    CFLAGS="$WASI_CFLAGS" CPPFLAGS="-I$SYSROOT/include" \
    LDFLAGS="-L$SYSROOT/lib -lwasi-emulated-signal -lwasi-emulated-process-clocks -Wl,--stack-first -Wl,-z,stack-size=1048576" \
      "$PY_SRC/configure" --host=wasm32-unknown-wasi --build="$("$PY_SRC/config.guess")" \
        --with-build-python="$BUILD_PYTHON" --prefix=/usr/local \
        --disable-ipv6 --disable-test-modules --with-ensurepip=no --without-pymalloc PKG_CONFIG=false
    make -j"$JOBS" libpython3.12.a Programs/python.o Modules/config.c \
      Modules/_decimal/libmpdec/libmpdec.a Modules/expat/libexpat.a Modules/_hacl/libHacl_Hash_SHA2.a
  )
fi

# 8. Build lxml 5.3.0 static archive
LXML_OBJ="$WORK_DIR/obj-lxml"
rm -rf "$LXML_OBJ" && mkdir -p "$LXML_OBJ"
for src in etree _elementpath; do
  "$CLANG" "--sysroot=$WASI_SYSROOT" -O2 -g0 -D_WASI_EMULATED_SIGNAL -D_WASI_EMULATED_PROCESS_CLOCKS \
    -I"$SYSROOT/include" -I"$PY_BUILD" -I"$PY_SRC/Include" -I"$PY_SRC/Include/internal" \
    -I"$SYSROOT/include/libxml2" -I"$LXML_SRC/src" -I"$LXML_SRC/src/lxml/includes" \
    -DCYTHON_CLINE_IN_TRACEBACK=0 '-DLXML_VERSION_STRING="5.3.0"' -Wno-deprecated-declarations \
    -c "$LXML_SRC/src/lxml/$src.c" -o "$LXML_OBJ/$src.o" &
done
wait
rm -f "$SYSROOT/lib/libpw_lxml.a"
"$AR" rcs "$SYSROOT/lib/libpw_lxml.a" "$LXML_OBJ/etree.o" "$LXML_OBJ/_elementpath.o"
"$RANLIB" "$SYSROOT/lib/libpw_lxml.a"

# 9. Build Pillow 13.0.0 _imaging static archive
# Pillow 13.0.0 fixed the previous 7 1-arg METH_NOARGS functions upstream, but introduced
# 2 1-arg Arrow PyCapsule METH_VARARGS callbacks; patch them to 2-arg PyCFunction for Wasm
# call_indirect type safety.
python3 - "$PIL_SRC" <<'PYEOF'
import os, sys
pil_src = sys.argv[1]
patches = {
    "src/_imaging.c": [
        ("ExportArrowSchemaPyCapsule(ImagingObject *self)", "ExportArrowSchemaPyCapsule(ImagingObject *self, PyObject *Py_UNUSED(ignored))"),
        ("ExportArrowArrayPyCapsule(ImagingObject *self)", "ExportArrowArrayPyCapsule(ImagingObject *self, PyObject *Py_UNUSED(ignored))"),
    ],
}
for rel, reps in patches.items():
    p = os.path.join(pil_src, rel)
    s = open(p).read()
    for old, new in reps:
        if new not in s:
            assert old in s, f"Pattern not found in {rel}: {old}"
            s = s.replace(old, new, 1)
    open(p, "w").write(s)
PYEOF

PIL_OBJ="$WORK_DIR/obj-pillow"
rm -rf "$PIL_OBJ" && mkdir -p "$PIL_OBJ"
python3 - "$CLANG" "$WASI_SYSROOT" "$SYSROOT" "$PY_BUILD" "$PY_SRC" "$PIL_SRC" "$PIL_OBJ" "$JOBS" <<'PYEOF'
import ast, concurrent.futures, os, subprocess, sys
clang, wasi_sysroot, sysroot, py_build, py_src, pil_src, pil_obj, jobs = sys.argv[1:]
tree = ast.parse(open(os.path.join(pil_src, "setup.py")).read())
vals = {}
for node in tree.body:
    if isinstance(node, ast.Assign) and len(node.targets) == 1 and isinstance(node.targets[0], ast.Name):
        if node.targets[0].id in ("_IMAGING", "_LIB_IMAGING"):
            vals[node.targets[0].id] = ast.literal_eval(node.value)
srcs = (
    ["src/_imaging.c"]
    + [os.path.join("src", f"{name}.c") for name in vals["_IMAGING"]]
    + ["src/libImaging/Mode.c"]
    + [os.path.join("src", "libImaging", f"{name}.c") for name in vals["_LIB_IMAGING"]]
)
base = [
    clang, f"--sysroot={wasi_sysroot}", "-O2", "-g0",
    "-D_WASI_EMULATED_SIGNAL", "-D_WASI_EMULATED_PROCESS_CLOCKS",
    f"-I{sysroot}/include", f"-I{py_build}", f"-I{py_src}/Include", f"-I{py_src}/Include/internal",
    f"-I{pil_src}/src/libImaging", "-DHAVE_LIBZ=1", "-DHAVE_LIBJPEG=1", '-DPILLOW_VERSION="13.0.0"',
    "-Werror=cast-function-type", "-Wno-cast-function-type-strict",
]
def one(rel):
    out = os.path.join(pil_obj, rel.replace("/", "__").replace(".", "_") + ".o")
    r = subprocess.run(base + ["-c", os.path.join(pil_src, rel), "-o", out], capture_output=True, text=True)
    if r.returncode != 0:
        raise RuntimeError(f"Failed {rel}:\n{r.stderr}")
with concurrent.futures.ThreadPoolExecutor(max_workers=int(jobs)) as ex:
    list(ex.map(one, srcs))
PYEOF
rm -f "$SYSROOT/lib/libpw_pillow_imaging.a"
"$AR" rcs "$SYSROOT/lib/libpw_pillow_imaging.a" $(LC_ALL=C ls "$PIL_OBJ"/*.o)
"$RANLIB" "$SYSROOT/lib/libpw_pillow_imaging.a"

# 10. Build regex 2024.11.6 static archive
python3 - "$REGEX_SRC" <<'PYEOF'
import os, sys
p = os.path.join(sys.argv[1], "regex_3", "_regex.c")
s = open(p).read()
reps = [
    ("static PyObject* match_allspans(MatchObject* self) {",
     "static PyObject* match_allspans(MatchObject* self, PyObject* Py_UNUSED(ignored)) {"),
    ("static PyObject* match_allcaptures(MatchObject* self) {",
     "static PyObject* match_allcaptures(MatchObject* self, PyObject* Py_UNUSED(ignored)) {"),
    ("static PyObject* match_capturesdict(MatchObject* self) {",
     "static PyObject* match_capturesdict(MatchObject* self, PyObject* Py_UNUSED(ignored)) {"),
    ("static PyObject* pattern_groupindex(PyObject* self_) {",
     "static PyObject* pattern_groupindex(PyObject* self_, void* Py_UNUSED(closure)) {"),
    ("static PyObject* pattern_pickled_data(PyObject* self_) {",
     "static PyObject* pattern_pickled_data(PyObject* self_, void* Py_UNUSED(closure)) {"),
]
for fn in (
    "match_groups", "match_groupdict",
    "pattern_match", "pattern_fullmatch", "pattern_search",
    "pattern_sub", "pattern_subf", "pattern_subn", "pattern_subfn",
    "pattern_split", "pattern_splititer", "pattern_findall",
    "pattern_finditer", "pattern_scanner",
):
    reps.append((f"(PyCFunction){fn}, METH_VARARGS|METH_KEYWORDS",
                 f"(PyCFunction)(void(*)(void)){fn}, METH_VARARGS|METH_KEYWORDS"))
for old, new in reps:
    if new not in s:
        assert old in s, f"Pattern not found in regex_3/_regex.c: {old}"
        s = s.replace(old, new, 1)
open(p, "w").write(s)
PYEOF

REGEX_OBJ="$WORK_DIR/obj-regex"
rm -rf "$REGEX_OBJ" && mkdir -p "$REGEX_OBJ"
for src in _regex _regex_unicode; do
  "$CLANG" "--sysroot=$WASI_SYSROOT" -O2 -g0 -D_WASI_EMULATED_SIGNAL -D_WASI_EMULATED_PROCESS_CLOCKS \
    -I"$SYSROOT/include" -I"$PY_BUILD" -I"$PY_SRC/Include" -I"$PY_SRC/Include/internal" \
    -I"$REGEX_SRC/regex_3" -Werror=cast-function-type -Wno-cast-function-type-strict \
    -c "$REGEX_SRC/regex_3/$src.c" -o "$REGEX_OBJ/$src.o" &
done
wait
rm -f "$SYSROOT/lib/libpw_regex.a"
"$AR" rcs "$SYSROOT/lib/libpw_regex.a" "$REGEX_OBJ/_regex.o" "$REGEX_OBJ/_regex_unicode.o"
"$RANLIB" "$SYSROOT/lib/libpw_regex.a"

# 11. Meson WASI cross-compilation wrappers for NumPy 1.26.4 & pandas 2.2.3
WASI_TOOLS="$WORK_DIR/wasi-tools"
NP_STAGE="$WORK_DIR/numpy-stage-pkgs"
mkdir -p "$WASI_TOOLS/pkgconfig" "$NP_STAGE"

cat > "$WASI_TOOLS/wasi-cc" <<EOF
#!/usr/bin/env bash
set -euo pipefail
WASI_SDK="$WASI_SDK"
CPY_SRC="$PY_SRC"
CPY_BLD="$PY_BUILD"
is_shared=0
out=""
objs=()
prev=""
for a in "\$@"; do
  if [[ "\$prev" == "-o" ]]; then
    out="\$a"
    prev=""
    continue
  fi
  case "\$a" in
    -shared) is_shared=1 ;;
    -o) prev="-o" ;;
    *.o) objs+=("\$a") ;;
  esac
done
if [[ "\$is_shared" -eq 1 ]]; then
  rm -f "\$out" "\${out}.a"
  if [[ \${#objs[@]} -gt 0 ]]; then
    "\$WASI_SDK/bin/llvm-ar" rcs "\${out}.a" "\${objs[@]}"
  fi
  touch "\$out"
  exit 0
fi
args=()
for a in "\$@"; do
  case "\$a" in
    -fPIC|-fpic|-Wl,--start-group|-Wl,--end-group|-Wl,--no-undefined|-Wl,--as-needed|-Wl,-Bsymbolic*|-Wl,--version-script=*|-Wl,-rpath*|-Wl,-soname=*) ;;
    -I/usr/local/include/python3.12|-I/usr/include/python3.12)
      args+=("-I\${CPY_SRC}/Include" "-I\${CPY_BLD}") ;;
    *) args+=("\$a") ;;
  esac
done
exec "\$WASI_SDK/bin/clang" \\
  --target=wasm32-wasi \\
  --sysroot="\$WASI_SDK/share/wasi-sysroot" \\
  -D_WASI_EMULATED_SIGNAL -D_WASI_EMULATED_PROCESS_CLOCKS -D_WASI_EMULATED_MMAN \\
  -DNPY_NO_SMP=1 -DNPY_NO_SIGNAL=1 \\
  -Wno-unused-command-line-argument \\
  "\${args[@]}"
EOF
chmod +x "$WASI_TOOLS/wasi-cc"

cat > "$WASI_TOOLS/wasi-cxx" <<EOF
#!/usr/bin/env bash
set -euo pipefail
WASI_SDK="$WASI_SDK"
CPY_SRC="$PY_SRC"
CPY_BLD="$PY_BUILD"
is_shared=0
out=""
objs=()
prev=""
for a in "\$@"; do
  if [[ "\$prev" == "-o" ]]; then
    out="\$a"
    prev=""
    continue
  fi
  case "\$a" in
    -shared) is_shared=1 ;;
    -o) prev="-o" ;;
    *.o) objs+=("\$a") ;;
  esac
done
if [[ "\$is_shared" -eq 1 ]]; then
  rm -f "\$out" "\${out}.a"
  if [[ \${#objs[@]} -gt 0 ]]; then
    "\$WASI_SDK/bin/llvm-ar" rcs "\${out}.a" "\${objs[@]}"
  fi
  touch "\$out"
  exit 0
fi
args=()
for a in "\$@"; do
  case "\$a" in
    -fPIC|-fpic|-Wl,--start-group|-Wl,--end-group|-Wl,--no-undefined|-Wl,--as-needed|-Wl,-Bsymbolic*|-Wl,--version-script=*|-Wl,-rpath*|-Wl,-soname=*) ;;
    -I/usr/local/include/python3.12|-I/usr/include/python3.12)
      args+=("-I\${CPY_SRC}/Include" "-I\${CPY_BLD}") ;;
    *) args+=("\$a") ;;
  esac
done
exec "\$WASI_SDK/bin/clang++" \\
  --target=wasm32-wasi \\
  --sysroot="\$WASI_SDK/share/wasi-sysroot" \\
  -fno-exceptions \\
  -D_WASI_EMULATED_SIGNAL -D_WASI_EMULATED_PROCESS_CLOCKS -D_WASI_EMULATED_MMAN \\
  -DNPY_NO_SMP=1 -DNPY_NO_SIGNAL=1 \\
  -Wno-unused-command-line-argument \\
  "\${args[@]}"
EOF
chmod +x "$WASI_TOOLS/wasi-cxx"

cat > "$WASI_TOOLS/wasi-cython" <<EOF
#!/usr/bin/env bash
exec "$BUILD_VENV/bin/cython" -I"$NP_STAGE" "\$@"
EOF
chmod +x "$WASI_TOOLS/wasi-cython"

for pc in python3.pc python-3.12.pc python-3.12-embed.pc; do
  cat > "$WASI_TOOLS/pkgconfig/$pc" <<EOF
prefix=/usr/local
exec_prefix=\${prefix}
includedir=$PY_SRC/Include
Name: Python
Description: WASI CPython 3.12.0 headers
Version: 3.12.0
Cflags: -I$PY_SRC/Include -I$PY_BUILD
Libs:
EOF
done

cat > "$WASI_TOOLS/wasi-cross.ini" <<EOF
[binaries]
c = '$WASI_TOOLS/wasi-cc'
cpp = '$WASI_TOOLS/wasi-cxx'
ar = '$WASI_SDK/bin/llvm-ar'
strip = '$WASI_SDK/bin/llvm-strip'
cython = '$BUILD_VENV/bin/cython'
pkgconfig = 'pkg-config'
python = '$BUILD_VENV/bin/python3'

[built-in options]
c_args = ['-I$PY_SRC/Include', '-I$PY_BUILD', '-O2']
cpp_args = ['-I$PY_SRC/Include', '-I$PY_BUILD', '-O2', '-fno-exceptions']
c_link_args = ['-lwasi-emulated-signal', '-lwasi-emulated-process-clocks', '-lwasi-emulated-mman']
cpp_link_args = ['-lwasi-emulated-signal', '-lwasi-emulated-process-clocks', '-lwasi-emulated-mman']

[properties]
longdouble_format = 'IEEE_QUAD_LE'
needs_exe_wrapper = true
pkg_config_libdir = '$WASI_TOOLS/pkgconfig'

[host_machine]
system = 'wasi'
cpu_family = 'wasm32'
cpu = 'wasm32'
endian = 'little'
EOF

cat > "$WASI_TOOLS/wasi-cross-pandas.ini" <<EOF
[binaries]
c = '$WASI_TOOLS/wasi-cc'
cpp = '$WASI_TOOLS/wasi-cxx'
ar = '$WASI_SDK/bin/llvm-ar'
strip = '$WASI_SDK/bin/llvm-strip'
cython = '$WASI_TOOLS/wasi-cython'
pkgconfig = 'pkg-config'
python = '$BUILD_VENV/bin/python3'

[built-in options]
c_args = ['-I$PY_SRC/Include', '-I$PY_BUILD', '-O2']
cpp_args = ['-I$PY_SRC/Include', '-I$PY_BUILD', '-O2', '-fno-exceptions']
c_link_args = ['-lwasi-emulated-signal', '-lwasi-emulated-process-clocks', '-lwasi-emulated-mman']
cpp_link_args = ['-lwasi-emulated-signal', '-lwasi-emulated-process-clocks', '-lwasi-emulated-mman']

[properties]
longdouble_format = 'IEEE_QUAD_LE'
needs_exe_wrapper = true
pkg_config_libdir = '$WASI_TOOLS/pkgconfig'

[host_machine]
system = 'wasi'
cpu_family = 'wasm32'
cpu = 'wasm32'
endian = 'little'
EOF

# 12. Build NumPy 1.26.4 (lapack_lite, no SMP/signal/SVML/SIMD dispatch)
python3 - "$NP_SRC" <<'PYEOF'
import os, sys
np_src = sys.argv[1]

# 12a. npy_cpu.h: map __wasm__ to NPY_CPU_WASM
p = os.path.join(np_src, "numpy/core/include/numpy/npy_cpu.h")
s = open(p).read()
old = "#elif defined(__EMSCRIPTEN__)"
new = "#elif defined(__EMSCRIPTEN__) || defined(__wasm__)"
if new not in s:
    assert old in s, "npy_cpu.h pattern not found"
    s = s.replace(old, new, 1)
    open(p, "w").write(s)

# 12b. legacy-distributions.h: namespace NP_RANDOM_LEGACY long-returning symbols
p = os.path.join(np_src, "numpy/random/include/legacy-distributions.h")
s = open(p).read()
if "PW_WASI_LEGACY_NS" not in s:
    hdr = """/* PW_WASI_LEGACY_NS */
#ifdef NP_RANDOM_LEGACY
#define random_multinomial legacy_priv_random_multinomial
#define random_geometric_search legacy_priv_random_geometric_search
#define random_binomial_inversion legacy_priv_random_binomial_inversion
#define random_binomial_btpe legacy_priv_random_binomial_btpe
#define random_zipf legacy_priv_random_zipf
#define random_poisson legacy_priv_random_poisson
#endif
"""
    open(p, "w").write(hdr + s)

# 12c. legacy-distributions.c: thin long->int64_t bridges for wasm32 (long is 32-bit)
p = os.path.join(np_src, "numpy/random/src/legacy/legacy-distributions.c")
s = open(p).read()
if "PW_WASI_LEGACY_BRIDGES" not in s:
    bridges = """
/* PW_WASI_LEGACY_BRIDGES */
#ifdef NP_RANDOM_LEGACY
#undef random_multinomial
#undef random_geometric_search
#undef random_binomial_inversion
#undef random_binomial_btpe
#undef random_zipf
#undef random_poisson
extern void random_multinomial(bitgen_t *bitgen_state, int64_t n, int64_t *mnix, double *pix, npy_intp d, binomial_t *binomial);
extern int64_t random_geometric_search(bitgen_t *bitgen_state, double p);
extern int64_t random_binomial_inversion(bitgen_t *bitgen_state, int64_t n, double p, binomial_t *binomial);
extern int64_t random_binomial_btpe(bitgen_t *bitgen_state, int64_t n, double p, binomial_t *binomial);
extern int64_t random_zipf(bitgen_t *bitgen_state, double a);
extern int64_t random_poisson(bitgen_t *bitgen_state, double lam);

void legacy_priv_random_multinomial(bitgen_t *bitgen_state, long n, long *mnix, double *pix, npy_intp d, binomial_t *binomial) {
    int64_t *tmp = (int64_t *)calloc((size_t)d, sizeof(int64_t));
    if (!tmp) return;
    random_multinomial(bitgen_state, (int64_t)n, tmp, pix, d, binomial);
    for (npy_intp i = 0; i < d; i++) mnix[i] = (long)tmp[i];
    free(tmp);
}
long legacy_priv_random_geometric_search(bitgen_t *bitgen_state, double p) {
    return (long)random_geometric_search(bitgen_state, p);
}
long legacy_priv_random_binomial_inversion(bitgen_t *bitgen_state, long n, double p, binomial_t *binomial) {
    return (long)random_binomial_inversion(bitgen_state, (int64_t)n, p, binomial);
}
long legacy_priv_random_binomial_btpe(bitgen_t *bitgen_state, long n, double p, binomial_t *binomial) {
    return (long)random_binomial_btpe(bitgen_state, (int64_t)n, p, binomial);
}
long legacy_priv_random_zipf(bitgen_t *bitgen_state, double a) {
    return (long)random_zipf(bitgen_state, a);
}
long legacy_priv_random_poisson(bitgen_t *bitgen_state, double lam) {
    return (long)random_poisson(bitgen_state, lam);
}
#endif
"""
    open(p, "w").write(s + bridges)
PYEOF

NP_BUILD="$WORK_DIR/build-numpy"
NP_OUT="$WORK_DIR/numpy-libs"
rm -rf "$NP_BUILD" "$NP_OUT"
mkdir -p "$NP_OUT"
(
  unset CC CXX AR RANLIB NM STRIP READELF CFLAGS CXXFLAGS LDFLAGS CPPFLAGS
  "$BUILD_VENV/bin/python3" "$NP_SRC/vendored-meson/meson/meson.py" setup "$NP_BUILD" "$NP_SRC" \
    --cross-file "$WASI_TOOLS/wasi-cross.ini" \
    --buildtype=release \
    -Dblas=none -Dlapack=none -Dallow-noblas=true \
    -Ddisable-threading=true -Ddisable-optimization=true -Ddisable-svml=true
  ninja -C "$NP_BUILD" -j"$JOBS"
)

# Deduplicate lapack_lite f2c objects, multiarray_tests, and mtrand
python3 - "$NP_BUILD" "$NP_OUT" "$AR" "$RANLIB" <<'PYEOF'
import glob, os, shutil, subprocess, sys
np_build, np_out, ar, ranlib = sys.argv[1:]

def repkg(archives, out_a, keep_pred=None):
    tmp = os.path.join(np_out, "tmp_" + os.path.basename(out_a))
    shutil.rmtree(tmp, ignore_errors=True)
    os.makedirs(tmp)
    seen = {}
    for a in archives:
        members = subprocess.check_output([ar, "t", a], text=True).splitlines()
        sub = os.path.join(tmp, os.path.basename(a))
        os.makedirs(sub, exist_ok=True)
        subprocess.run([ar, "x", a], cwd=sub, check=True)
        for m in members:
            if keep_pred and not keep_pred(m):
                continue
            if m not in seen:
                seen[m] = os.path.join(sub, m)
    if os.path.exists(out_a):
        os.unlink(out_a)
    subprocess.run([ar, "rcs", out_a] + [seen[k] for k in sorted(seen)], check=True)
    subprocess.run([ranlib, out_a], check=True)

linalg_archives = sorted(glob.glob(os.path.join(np_build, "numpy/linalg/*.so.a")))
assert len(linalg_archives) >= 2, f"Expected lapack_lite + _umath_linalg archives, got {linalg_archives}"
repkg(linalg_archives, os.path.join(np_out, "libnumpy_linalg.a"))

mt_archives = sorted(glob.glob(os.path.join(np_build, "numpy/core/_multiarray_tests*.so.a")))
assert len(mt_archives) == 1, f"Expected _multiarray_tests archive, got {mt_archives}"
repkg(mt_archives, os.path.join(np_out, "libnumpy_multiarray_tests.a"),
      keep_pred=lambda m: "_multiarray_tests" in m)

mtrand_archives = sorted(glob.glob(os.path.join(np_build, "numpy/random/mtrand*.so.a")))
assert len(mtrand_archives) == 1, f"Expected mtrand archive, got {mtrand_archives}"
repkg(mtrand_archives, os.path.join(np_out, "libnumpy_mtrand.a"),
      keep_pred=lambda m: ("mtrand" in m or "legacy-distributions" in m))
PYEOF

# Stage WASI NumPy headers and Cython .pxd files for pandas
rm -rf "$NP_STAGE/numpy"
mkdir -p "$NP_STAGE/numpy/core/include/numpy"
cp -a "$NP_SRC/numpy/__init__.pxd" "$NP_STAGE/numpy/"
cp -a "$NP_SRC/numpy/core/include/numpy/"* "$NP_STAGE/numpy/core/include/numpy/"
for gen_h in _numpyconfig.h __multiarray_api.h __ufunc_api.h; do
  found="$(find "$NP_BUILD/numpy/core" -name "$gen_h" -print -quit)"
  [[ -n "$found" ]] && cp "$found" "$NP_STAGE/numpy/core/include/numpy/$gen_h"
done
mkdir -p "$NP_STAGE/numpy/random"
cp -a "$NP_SRC/numpy/random/"*.pxd "$NP_STAGE/numpy/random/" 2>/dev/null || true
find "$NP_BUILD/numpy/random" -name '*.pxd' -exec cp {} "$NP_STAGE/numpy/random/" \;

# 13. Build pandas 2.2.3 (44 _libs modules) against WASI NumPy 1.26.4 headers
python3 - "$PD_SRC" "$NP_STAGE" <<'PYEOF'
import os, re, sys
pd_src, np_stage = sys.argv[1:]

# 13a. pandas/meson.build: point incdir_numpy directly to staged WASI NumPy headers
p = os.path.join(pd_src, "pandas/meson.build")
s = open(p).read()
if "incdir_numpy = run_command" in s:
    idx = s.index("incdir_numpy = run_command")
    end = s.index("inc_np = include_directories(incdir_numpy)")
    s = s[:idx] + f"incdir_numpy = '{np_stage}/numpy/core/include'\n\n" + s[end:]
    open(p, "w").write(s)

# 13b. khash_python.h: make traced_* allocators static inline to avoid duplicate symbols in static link
p = os.path.join(pd_src, "pandas/_libs/include/pandas/vendored/klib/khash_python.h")
s = open(p).read()
for old, new in [
    ("void *traced_malloc(size_t size) {", "static inline void *traced_malloc(size_t size) {"),
    ("void *traced_calloc(size_t num, size_t size) {", "static inline void *traced_calloc(size_t num, size_t size) {"),
    ("void *traced_realloc(void *old_ptr, size_t size) {", "static inline void *traced_realloc(void *old_ptr, size_t size) {"),
    ("void traced_free(void *ptr) {", "static inline void traced_free(void *ptr) {"),
]:
    if new not in s:
        assert old in s, f"khash_python.h pattern not found: {old}"
        s = s.replace(old, new, 1)
open(p, "w").write(s)

# 13c. window/aggregations.pyx: exception-free std::deque declaration for -fno-exceptions
p = os.path.join(pd_src, "pandas/_libs/window/aggregations.pyx")
s = open(p).read()
old = "from libcpp.deque cimport deque"
new = """cdef extern from "<deque>" namespace "std" nogil:
    cdef cppclass deque[T]:
        deque()
        bint empty()
        T& front()
        T& back()
        void push_back(T&)
        void pop_back()
        void pop_front()
"""
if new not in s:
    assert old in s, "aggregations.pyx pattern not found"
    s = s.replace(old, new, 1)
    open(p, "w").write(s)

# 13d. Namespace 7 vendored numpy datetime symbols with pd_vendored_* to avoid collisions with NumPy
syms = [
    "add_minutes_to_datetimestruct",
    "get_datetime_iso_8601_strlen",
    "get_datetime_metadata_from_dtype",
    "get_datetimestruct_days",
    "is_leapyear",
    "make_iso_8601_datetime",
    "parse_iso_8601_datetime",
]
targets = [
    "pandas/_libs/include/pandas/vendored/numpy/datetime/np_datetime.h",
    "pandas/_libs/include/pandas/vendored/numpy/datetime/np_datetime_strings.h",
    "pandas/_libs/src/vendored/numpy/datetime/np_datetime.c",
    "pandas/_libs/src/vendored/numpy/datetime/np_datetime_strings.c",
    "pandas/_libs/src/datetime/date_conversions.c",
    "pandas/_libs/src/datetime/pd_datetime.c",
]
for rel in targets:
    fp = os.path.join(pd_src, rel)
    txt = open(fp).read()
    for sym in syms:
        txt = re.sub(rf"(?<!pd_vendored_)(?<!->)(?<!\.)\b{sym}\b", f"pd_vendored_{sym}", txt)
    open(fp, "w").write(txt)
PYEOF

PD_BUILD="$WORK_DIR/build-pandas"
PD_OUT="$WORK_DIR/pandas-libs"
rm -rf "$PD_BUILD" "$PD_OUT"
mkdir -p "$PD_OUT"
(
  unset CC CXX AR RANLIB NM STRIP READELF CFLAGS CXXFLAGS LDFLAGS CPPFLAGS
  "$BUILD_VENV/bin/meson" setup "$PD_BUILD" "$PD_SRC" \
    --cross-file "$WASI_TOOLS/wasi-cross-pandas.ini" \
    --buildtype=release
  ninja -C "$PD_BUILD" -j"$JOBS"
)

# Deduplicate helper objects across all 44 pandas._libs.* static archives and emit pandas_inittab.json
python3 - "$PD_BUILD" "$PD_OUT" "$AR" "$RANLIB" <<'PYEOF'
import json, os, shutil, subprocess, sys
pd_build, pd_out, ar, ranlib = sys.argv[1:]

archives = []
for root, _, files in os.walk(os.path.join(pd_build, "pandas/_libs")):
    for fn in sorted(files):
        if fn.endswith(".so.a"):
            archives.append(os.path.join(root, fn))
archives.sort()
assert len(archives) == 44, f"Expected 44 pandas _libs archives, got {len(archives)}"

tmp = os.path.join(pd_out, "pd-objs")
shutil.rmtree(tmp, ignore_errors=True)
os.makedirs(tmp)

seen = {}
inittab = []
for idx, a in enumerate(archives):
    rel = os.path.relpath(a, pd_build)
    # e.g. pandas/_libs/tslibs/base.cpython-312-x86_64-linux-gnu.so.a -> pandas._libs.tslibs.base
    stem = rel.split(".")[0]
    mod_name = stem.replace(os.sep, ".")
    init_fn = "PyInit_" + mod_name.rsplit(".", 1)[-1]
    inittab.append([mod_name, init_fn])

    members = subprocess.check_output([ar, "t", a], text=True).splitlines()
    sub = os.path.join(tmp, f"m{idx:02d}")
    os.makedirs(sub, exist_ok=True)
    subprocess.run([ar, "x", a], cwd=sub, check=True)
    for m in members:
        if m not in seen:
            seen[m] = os.path.join(sub, m)

inittab.sort(key=lambda x: x[0])
with open(os.path.join(pd_out, "pandas_inittab.json"), "w") as f:
    json.dump(inittab, f, indent=2)

out_a = os.path.join(pd_out, "libpw_pandas.a")
if os.path.exists(out_a):
    os.unlink(out_a)
subprocess.run([ar, "rcs", out_a] + [seen[k] for k in sorted(seen)], check=True)
subprocess.run([ranlib, out_a], check=True)
print(f"Built {out_a} ({os.path.getsize(out_a)} bytes, {len(seen)} deduplicated objects, {len(inittab)} modules)")
PYEOF

# 14. Register all built-in modules in cumulative config.c and link python.wasm
LINK_DIR="$WORK_DIR/link-cumulative"
rm -rf "$LINK_DIR" && mkdir -p "$LINK_DIR"
python3 - "$PY_BUILD/Modules/config.c" "$PD_OUT/pandas_inittab.json" "$LINK_DIR/config.c" <<'PYEOF'
import json, sys
base_cfg, pd_inittab_path, out_cfg = sys.argv[1:]
s = open(base_cfg).read()
pd_inittab = json.loads(open(pd_inittab_path).read())

np_inittab = [
    ("numpy.core._multiarray_umath", "PyInit__multiarray_umath"),
    ("numpy.core._multiarray_tests", "PyInit__multiarray_tests"),
    ("_multiarray_umath", "PyInit__multiarray_umath"),
    ("numpy.linalg.lapack_lite", "PyInit_lapack_lite"),
    ("numpy.linalg._umath_linalg", "PyInit__umath_linalg"),
    ("numpy.fft._pocketfft_internal", "PyInit__pocketfft_internal"),
    ("numpy.random._common", "PyInit__common"),
    ("numpy.random._bounded_integers", "PyInit__bounded_integers"),
    ("numpy.random.bit_generator", "PyInit_bit_generator"),
    ("numpy.random.mtrand", "PyInit_mtrand"),
    ("numpy.random._generator", "PyInit__generator"),
    ("numpy.random._mt19937", "PyInit__mt19937"),
    ("numpy.random._pcg64", "PyInit__pcg64"),
    ("numpy.random._philox", "PyInit__philox"),
    ("numpy.random._sfc64", "PyInit__sfc64"),
]
other_inittab = [
    ("regex._regex", "PyInit__regex"),
    ("_regex", "PyInit__regex"),
    ("PIL._imaging", "PyInit__imaging"),
    ("_imaging", "PyInit__imaging"),
    ("lxml.etree", "PyInit_etree"),
    ("lxml._elementpath", "PyInit__elementpath"),
]

all_entries = pd_inittab + np_inittab + other_inittab
seen_fns = set()
decls = []
for _, fn in all_entries:
    if fn not in seen_fns:
        seen_fns.add(fn)
        decls.append(f"extern PyObject* {fn}(void);")
entries = [f'    {{"{mod}", {fn}}},' for mod, fn in all_entries]

s = s.replace("/* -- ADDMODULE MARKER 1 -- */", "/* -- ADDMODULE MARKER 1 -- */\n" + "\n".join(decls) + "\n", 1)
s = s.replace("/* -- ADDMODULE MARKER 2 -- */", "/* -- ADDMODULE MARKER 2 -- */\n" + "\n".join(entries) + "\n", 1)
open(out_cfg, "w").write(s)
PYEOF

"$CLANG" "--sysroot=$WASI_SYSROOT" -O2 -g0 -D_WASI_EMULATED_SIGNAL -D_WASI_EMULATED_PROCESS_CLOCKS \
  -I"$PY_BUILD" -I"$PY_SRC/Include" -I"$PY_SRC/Include/internal" \
  -c "$LINK_DIR/config.c" -o "$LINK_DIR/config.o"

python3 - "$CLANGXX" "$WASI_SYSROOT" "$SYSROOT/lib" "$PY_BUILD" "$NP_BUILD" "$NP_OUT" "$PD_OUT" "$LINK_DIR" "$OUT_DIR/bin/python.wasm" <<'PYEOF'
import glob, os, subprocess, sys
clangxx, wasi_sysroot, deps, py_build, np_build, np_out, pd_out, link_dir, out_wasm = sys.argv[1:]

def one_glob(pattern):
    matches = sorted(glob.glob(pattern))
    assert len(matches) == 1, f"Expected 1 match for {pattern}, got {matches}"
    return matches[0]

np_dispatch_libs = sorted(
    glob.glob(os.path.join(np_build, "numpy/core/libargfunc.dispatch*.a"))
    + glob.glob(os.path.join(np_build, "numpy/core/libloops_*.dispatch*.a"))
)

cmd = [
    clangxx, f"--sysroot={wasi_sysroot}",
    "-fno-exceptions",
    "-L" + deps,
    "-Wl,--stack-first", "-Wl,-z,stack-size=1048576",
    "-o", out_wasm,
    os.path.join(py_build, "Programs/python.o"),
    os.path.join(link_dir, "config.o"),
    os.path.join(py_build, "libpython3.12.a"),
    os.path.join(py_build, "Modules/_decimal/libmpdec/libmpdec.a"),
    os.path.join(py_build, "Modules/expat/libexpat.a"),
    os.path.join(py_build, "Modules/_hacl/libHacl_Hash_SHA2.a"),
    # pandas 2.2.3
    os.path.join(pd_out, "libpw_pandas.a"),
    # NumPy 1.26.4
    one_glob(os.path.join(np_build, "numpy/core/_multiarray_umath*.so.a")),
    os.path.join(np_build, "numpy/core/lib_multiarray_umath_mtargets.a"),
    *np_dispatch_libs,
    os.path.join(np_out, "libnumpy_multiarray_tests.a"),
    os.path.join(np_out, "libnumpy_linalg.a"),
    one_glob(os.path.join(np_build, "numpy/fft/_pocketfft_internal*.so.a")),
    one_glob(os.path.join(np_build, "numpy/random/_common*.so.a")),
    one_glob(os.path.join(np_build, "numpy/random/_bounded_integers*.so.a")),
    one_glob(os.path.join(np_build, "numpy/random/bit_generator*.so.a")),
    os.path.join(np_out, "libnumpy_mtrand.a"),
    one_glob(os.path.join(np_build, "numpy/random/_generator*.so.a")),
    one_glob(os.path.join(np_build, "numpy/random/_mt19937*.so.a")),
    one_glob(os.path.join(np_build, "numpy/random/_pcg64*.so.a")),
    one_glob(os.path.join(np_build, "numpy/random/_philox*.so.a")),
    one_glob(os.path.join(np_build, "numpy/random/_sfc64*.so.a")),
    os.path.join(np_build, "numpy/random/libnpyrandom.a"),
    os.path.join(np_build, "numpy/core/libnpymath.a"),
    # regex, Pillow 13.0.0, lxml, and native WASI dependencies
    os.path.join(deps, "libpw_regex.a"),
    os.path.join(deps, "libpw_pillow_imaging.a"),
    os.path.join(deps, "libpw_lxml.a"),
    os.path.join(deps, "libjpeg.a"),
    os.path.join(deps, "libexslt.a"),
    os.path.join(deps, "libxslt.a"),
    os.path.join(deps, "libxml2.a"),
    os.path.join(deps, "libsqlite3.a"),
    os.path.join(deps, "libbz2.a"),
    os.path.join(deps, "libz.a"),
    "-lwasi-emulated-signal", "-lwasi-emulated-getpid", "-lwasi-emulated-process-clocks",
    "-lc-printscan-long-double",
    "-lm",
]
subprocess.run(cmd, check=True)
PYEOF

# 15. Install stripped CPython 3.12 stdlib and package versioned guest archive
(
  cd "$PY_BUILD"
  rm -rf "$WORK_DIR/install"
  cp "$OUT_DIR/bin/python.wasm" "$PY_BUILD/python.wasm"
  make install DESTDIR="$WORK_DIR/install" >/dev/null
)

rm -rf "$OUT_DIR/lib/python3.12"
cp -a "$WORK_DIR/install/usr/local/lib/python3.12" "$OUT_DIR/lib/python3.12"
rm -rf "$OUT_DIR/lib/python3.12/test" "$OUT_DIR/lib/python3.12/idlelib" "$OUT_DIR/lib/python3.12/tkinter" "$OUT_DIR/lib/python3.12/turtledemo"
find "$OUT_DIR/lib/python3.12" -name '__pycache__' -type d -exec rm -rf {} +
find "$OUT_DIR/lib/python3.12" -name '._*' -delete

COPYFILE_DISABLE=1 tar -czf "$OUT_DIR/$GUEST_ARCHIVE_NAME" -C "$OUT_DIR" bin/python.wasm lib/python3.12
if tar -tzf "$OUT_DIR/$GUEST_ARCHIVE_NAME" | grep -E '(^|/)\._' >/dev/null; then
  echo "ERROR: AppleDouble ._* metadata entries found in $GUEST_ARCHIVE_NAME" >&2
  exit 1
fi
sha256sum "$OUT_DIR/bin/python.wasm" "$OUT_DIR/$GUEST_ARCHIVE_NAME"
