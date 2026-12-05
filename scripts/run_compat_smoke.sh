#!/usr/bin/env bash
# Runs tests/pillow13_compat_smoke.py against a built libpw_cpython_wasi.{dylib,so}
# using a lightweight C dlopen() harness derived from tests/test_engine.c.
#
# Usage: scripts/run_compat_smoke.sh <lib_path> <stdlib_dir> <packages_dir> [script_path]
set -euo pipefail

LIB_PATH="$1"
STDLIB_DIR="$2"
PACKAGES_DIR="$3"
REPO_ROOT="$(cd "$(dirname "$0")/.." && pwd)"
SCRIPT_PATH="${4:-$REPO_ROOT/tests/pillow13_compat_smoke.py}"

WORK="$(mktemp -d)"
trap 'rm -rf "$WORK"' EXIT
mkdir -p "$WORK/guest-tmp"

python3 - "$REPO_ROOT/tests/test_engine.c" "$WORK/smoke_runner.c" <<'PYEOF'
import sys
src = open(sys.argv[1]).read()
prefix = src[:src.index("int main(")]

prefix = prefix.replace(
    "static const char* g_packages_dir = NULL;",
    "static const char* g_packages_dir = NULL;\nstatic const char* g_tmp_dir = NULL;",
    1,
)
prefix = prefix.replace(
    "    put_u64(dst + 32, (uint64_t)st->st_size);",
    "    put_u64(dst + 32, (uint64_t)st->st_size);\n"
    "    put_u64(dst + 40, (uint64_t)st->st_atime * 1000000000ULL);\n"
    "    put_u64(dst + 48, (uint64_t)st->st_mtime * 1000000000ULL);\n"
    "    put_u64(dst + 56, (uint64_t)st->st_ctime * 1000000000ULL);",
    1,
)
prefix = prefix.replace(
    'else if (fd == 4 && g_packages_dir != NULL && h->fds[4] >= 0) pre = "/packages";',
    'else if (fd == 4 && g_packages_dir != NULL && h->fds[4] >= 0) pre = "/packages";\n'
    '            else if (fd == 5 && g_tmp_dir != NULL && h->fds[5] >= 0) pre = "/tmp";',
)
prefix = prefix.replace(
    '    if (g_packages_dir != NULL && g_packages_dir[0] != \'\\0\') {\n'
    '        h->fds[4] = open(g_packages_dir, O_RDONLY | O_DIRECTORY);\n'
    '    }',
    '    if (g_packages_dir != NULL && g_packages_dir[0] != \'\\0\') {\n'
    '        h->fds[4] = open(g_packages_dir, O_RDONLY | O_DIRECTORY);\n'
    '    }\n'
    '    if (g_tmp_dir != NULL && g_tmp_dir[0] != \'\\0\') {\n'
    '        h->fds[5] = open(g_tmp_dir, O_RDONLY | O_DIRECTORY);\n'
    '    }',
    1,
)
prefix = prefix.replace("for (int i = 4; i < MAX_WASI_FDS; i++)", "for (int i = 6; i < MAX_WASI_FDS; i++)", 1)
prefix = prefix.replace("uint32_t min_dyn = (g_packages_dir != NULL) ? 5 : 4;", "uint32_t min_dyn = 6;", 1)
prefix = prefix.replace(
    "int flags = O_RDONLY;\n            if (oflags & 2) flags |= O_DIRECTORY;\n            int osfd = openat(h->fds[dirfd], rel, flags);",
    "int flags = (dirfd == 5 || (oflags & 1)) ? O_RDWR : O_RDONLY;\n"
    "            if (oflags & 1) flags |= O_CREAT;\n"
    "            if (oflags & 2) flags = O_RDONLY | O_DIRECTORY;\n"
    "            if (oflags & 4) flags |= O_EXCL;\n"
    "            if (oflags & 8) flags |= O_TRUNC;\n"
    "            int osfd = openat(h->fds[dirfd], rel, flags, 0600);",
    1,
)
prefix = prefix.replace(
    "                } else if (fd == 2) {\n"
    "                    size_t avail = sizeof(h->stderr_buf) - 1 - h->stderr_len;\n"
    "                    size_t cp = len < avail ? len : avail;\n"
    "                    memcpy(h->stderr_buf + h->stderr_len, mem + base, cp);\n"
    "                    h->stderr_len += cp;\n"
    "                    h->stderr_buf[h->stderr_len] = '\\0';\n"
    "                }\n"
    "                total += len;",
    "                } else if (fd == 2) {\n"
    "                    size_t avail = sizeof(h->stderr_buf) - 1 - h->stderr_len;\n"
    "                    size_t cp = len < avail ? len : avail;\n"
    "                    memcpy(h->stderr_buf + h->stderr_len, mem + base, cp);\n"
    "                    h->stderr_len += cp;\n"
    "                    h->stderr_buf[h->stderr_len] = '\\0';\n"
    "                } else if (fd < MAX_WASI_FDS && h->fds[fd] >= 0) {\n"
    "                    ssize_t w = write(h->fds[fd], mem + base, len);\n"
    "                    if (w < 0) { *out_ret = posix_to_wasi_errno(errno); return PW_PY_WASI_CONTINUE; }\n"
    "                    total += (uint32_t)w;\n"
    "                    continue;\n"
    "                }\n"
    "                total += len;",
    1,
)
prefix = prefix.replace(
    "clock_gettime(CLOCK_MONOTONIC, &ts);",
    "clock_gettime((uint32_t)args[0] == 0 ? CLOCK_REALTIME : CLOCK_MONOTONIC, &ts);",
    1,
)
prefix = prefix.replace(
    "        case PW_PY_WASI_SCHED_YIELD:",
    """        case PW_PY_WASI_PATH_UNLINK_FILE: {
            uint32_t dirfd = (uint32_t)args[0], path_p = (uint32_t)args[1], path_len = (uint32_t)args[2];
            if (dirfd >= MAX_WASI_FDS || h->fds[dirfd] < 0 || path_len >= 1024 || path_p + path_len > msz) { *out_ret = 8; return PW_PY_WASI_CONTINUE; }
            char rel[1024]; memcpy(rel, mem + path_p, path_len); rel[path_len] = '\\0';
            *out_ret = (unlinkat(h->fds[dirfd], rel, 0) == 0) ? 0 : posix_to_wasi_errno(errno);
            return PW_PY_WASI_CONTINUE;
        }
        case PW_PY_WASI_SCHED_YIELD:""",
    1,
)

runner_main = r'''
int main(int argc, char** argv) {
    if (argc < 6) {
        fprintf(stderr, "usage: smoke_runner <lib> <stdlib_dir> <packages_dir> <script.py> <tmp_dir>\n");
        return 2;
    }
    const char* lib_path = argv[1];
    g_stdlib_dir = argv[2];
    g_packages_dir = argv[3];
    const char* script_path = argv[4];
    g_tmp_dir = argv[5];

    FILE* f = fopen(script_path, "rb");
    if (!f) { perror("fopen script"); return 2; }
    fseek(f, 0, SEEK_END);
    long sz = ftell(f);
    fseek(f, 0, SEEK_SET);
    char* code = (char*)malloc((size_t)sz + 1);
    if (fread(code, 1, (size_t)sz, f) != (size_t)sz) { perror("fread"); return 2; }
    code[sz] = '\0';
    fclose(f);

    void* dl = dlopen(lib_path, RTLD_NOW | RTLD_LOCAL);
    if (!dl) { fprintf(stderr, "dlopen failed: %s\n", dlerror()); return 1; }
    g_identity = (fn_identity_t)dlsym(dl, "pw_py_engine_identity");
    g_init = (fn_init_t)dlsym(dl, "pw_py_engine_init");
    g_new = (fn_new_t)dlsym(dl, "pw_py_instance_new");
    g_run = (fn_run_t)dlsym(dl, "pw_py_instance_run");
    g_cancel = (fn_cancel_t)dlsym(dl, "pw_py_instance_cancel");
    g_mem = (fn_mem_t)dlsym(dl, "pw_py_instance_memory");
    g_free = (fn_free_t)dlsym(dl, "pw_py_instance_free");

    if (g_init() != PW_PY_STATUS_OK) { fprintf(stderr, "engine_init failed\n"); return 1; }

    test_host_t host;
    init_host(&host, code);
    pw_py_instance_config_t cfg = { sizeof(cfg), 4096, 5000000000ULL };
    pw_py_instance_t* inst = NULL;
    if (g_new(&cfg, test_wasi_cb, &host, &inst) != PW_PY_STATUS_OK) {
        fprintf(stderr, "instance_new failed\n");
        return 1;
    }
    host.inst = inst;
    pw_py_run_result_t res;
    pw_py_status_t st = g_run(inst, &res);
    if (host.stdout_len > 0) fwrite(host.stdout_buf, 1, host.stdout_len, stdout);
    if (host.stderr_len > 0) fwrite(host.stderr_buf, 1, host.stderr_len, stderr);
    printf("status=%d exit_code=%u guest_work_used=%llu peak_pages=%u\n",
           st, res.exit_code, (unsigned long long)res.guest_work_used, res.peak_memory_pages);
    g_free(inst);
    close_host(&host);
    dlclose(dl);
    free(code);
    return (st == PW_PY_STATUS_OK && strstr(host.stdout_buf, "ALL_PILLOW13_COMPAT_SMOKE_OK") != NULL) ? 0 : 1;
}
'''
open(sys.argv[2], "w").write(prefix + runner_main)
PYEOF

cc -O2 -I"$REPO_ROOT/include" "$WORK/smoke_runner.c" -o "$WORK/smoke_runner" -ldl -lpthread
"$WORK/smoke_runner" "$LIB_PATH" "$STDLIB_DIR" "$PACKAGES_DIR" "$SCRIPT_PATH" "$WORK/guest-tmp"
