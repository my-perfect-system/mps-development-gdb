#!/usr/bin/env bash
# gdb-plugins/install.sh -- peda + Pwngdb(angelheap) + gef + pwndbg for heap debugging
#
# 0. OS packages (gdb git python3 gcc [libc6-dbg|glibc-debuginfo] python3-six
#    tmux) come from the TOP-LEVEL install.sh (per-distro
#    install-{debian,fedora}.sh) -- NOT from here.
# 1. sources: $REPO_BASE/{longld/peda,scwuaptx/Pwngdb,hugsy/gef,pwndbg/pwndbg}
#    (COMMON REPO LOCATION, MPS_GDB_REPO_BASE, default /srv/repo/github --
#    shared per host, root-owned, clone/pull via sudo; NOT per-user homes).
#    pwndbg venv built inside its clone only if missing (best-effort, optional).
# 2. six fix:          $PEDA_DIR/lib/six.py 1.9.0 -> system six (gdb16/Python3.13+
#                     "No module named 'six.moves'")  [backup: six.py.old-1.9-0]
# 3. angelheap patch:  tracemalloc() on glibc >= 2.41 (_int_malloc/_int_free removed
#                     -> breakpoints on public malloc/free, $rdi args)
#                     [backup: angelheap.py.orig, idempotent: TRACE_PUBLIC marker]
# 4. ~/.gdbinit (marker block): SyntaxWarning filter, init-peda/init-pwndbg/
#    init-gef defines (ABSOLUTE $REPO_BASE source lines -- shared clones), `pwn`
#    combo define (init-pwndbg + init-pwngdb [+ init-heapview/init-stackview when
#    installed]), hook-run (angelheap re-init), and the `# >>> gdbrpc >>>` block
#    sourcing ~/.config/gdbrpc/bootstrap.py ONLY when gdbrpc is installed.
#    ~/.gdbinit_pwndbg -> source $PWNDBG_DIR/gdbinit.py (gdb command file, NOT a symlink:
#    source on .py executes it as Python)
# 5. self-verification with /tmp test binaries
set -euo pipefail

HOME_DIR="${HOME:?}"
# Common repo location (matches odem.os.user's user_default_repo_dir root).
REPO_BASE="${MPS_GDB_REPO_BASE:-${MPS_REPO_BASE:-/srv/repo/github}}"
PEDA_DIR="$REPO_BASE/longld/peda"
PWNDB_DIR="$REPO_BASE/scwuaptx/Pwngdb"
GEF_DIR="$REPO_BASE/hugsy/gef"
PWNDBG_DIR="$REPO_BASE/pwndbg/pwndbg"
PASS=0; FAIL=0
log()  { printf '\n\033[1;36m[gdb-plugins]\033[0m %s\n' "$*"; }
info() { printf '         %s\n' "$*"; }
ok()   { printf '  \033[1;32mPASS\033[0m  %s\n' "$*"; PASS=$((PASS+1)); }
bad()  { printf '  \033[1;31mFAIL\033[0m  %s\n' "$*"; FAIL=$((FAIL+1)); }
[ "$(id -u)" -eq 0 ] && SUDO="" || SUDO="sudo"

strip_ansi() { sed -e 's/\x1b\[[0-9;]*[a-zA-Z]//g' -e 's/\x01//g' -e 's/\x02//g'; }
# show_evidence -- print the tail of a captured run on FAIL so the failing
# checks diagnose themselves (missing/mismatched libc debuginfo, venv-only
# python3, plugin tracebacks, ...) instead of guessing.
show_evidence() { echo "$1" | strip_ansi | grep -vE '^\[.*(gdbrpc|debuginfod)|Debuginfod' | tail -12 | sed 's/^/         /'; }

gdbinit_block() { # $1=name, content on stdin
    local name="$1" init="$HOME_DIR/.gdbinit"
    touch "$init"
    sed -i "/^# >>> $name >>>$/,/^# <<< $name <<</d" "$init" 2>/dev/null || true
    printf '# >>> %s >>>\n' "$name" >> "$init"
    cat >> "$init"
    printf '# <<< %s <<<\n\n' "$name" >> "$init"
}
ensure_repo() { # dir url -- clone/pull into the (root-owned) common repo base
    if [ -d "$1/.git" ]; then
        # No sudo on the pull: under odem.development.gdb the per-user run
        # cannot sudo (sudo inside `sudo -u` prompts) -- a root-owned clone
        # just stays at the revision the role pulled.
        git -C "$1" pull --ff-only --quiet >/dev/null 2>&1 \
            || info "could not update $1 -- keeping local copy (role pulls as root)"
    elif [ -w "$(dirname "$1")" ]; then
        git clone --quiet "$2" "$1"
    else
        $SUDO git clone --quiet "$2" "$1" 2>/dev/null \
            || { info "cannot clone into $1 without sudo"; return 0; }
    fi
}

# ---------------------------------------------------------------------------
log "1/5  plugin sources ($REPO_BASE/{longld,scwuaptx,hugsy,pwndbg})"
# Under the role REPO_BASE exists (root creates it) -- no sudo needed; a
# missing base only needs sudo in standalone runs.
[ -d "$REPO_BASE" ] || $SUDO install -d -m 0755 "$REPO_BASE" 2>/dev/null || true
ensure_repo "$PEDA_DIR"   https://github.com/longld/peda.git     || bad "peda clone failed"
ensure_repo "$PWNDB_DIR" https://github.com/scwuaptx/Pwngdb.git || bad "Pwngdb clone failed"
ensure_repo "$GEF_DIR"   https://github.com/hugsy/gef.git       || bad "gef clone failed"
HAVE_PWNDBG=0
if [ -d "$PWNDBG_DIR/.git" ] || $SUDO git clone --quiet https://github.com/pwndbg/pwndbg.git "$PWNDBG_DIR" 2>/dev/null; then
    git -C "$PWNDBG_DIR" pull --ff-only --quiet >/dev/null 2>&1 || true
    if [ ! -d "$PWNDBG_DIR/.venv" ]; then
        info "building pwndbg venv (first run, takes a while)..."
        ($SUDO bash -c "cd '$PWNDBG_DIR' && ./setup.sh --update") >/dev/null 2>&1 || info "pwndbg setup failed -- it stays optional"
    fi
    HAVE_PWNDBG=1
fi
[ -f "$PEDA_DIR/peda.py" ]     && ok "peda    present"      || bad "peda missing"
[ -f "$PWNDB_DIR/pwngdb.py" ] && ok "Pwngdb present"      || bad "Pwngdb missing"
[ -f "$GEF_DIR/gef.py" ]       && ok "gef     present"      || bad "gef missing"
[ "$HAVE_PWNDBG" = 1 ]              && ok "pwndbg  present"      || info "pwndbg unavailable (optional)"

# ---------------------------------------------------------------------------
log "2/5  peda six fix (bundled six 1.9.0 breaks on gdb16+/Python3.13+)"
# Resolve six via GDB's EMBEDDED interpreter: peda loads inside gdb, so the
# PATH python3 (often a per-user venv without six) is the wrong probe -- the
# copy must be importable by the interpreter that actually loads peda.
SIX_SYS="$(gdb -q -batch -ex 'python import six; print(six.__file__)' 2>/dev/null | tail -1 || true)"
if [ -n "$SIX_SYS" ] && [ -f "$SIX_SYS" ]; then
    if grep -q '__version__ = "1.9.0"' "$PEDA_DIR/lib/six.py" 2>/dev/null; then
        [ -f "$PEDA_DIR/lib/six.py.old-1-9-0" ] || cp "$PEDA_DIR/lib/six.py" "$PEDA_DIR/lib/six.py.old-1-9-0"
        cp "$SIX_SYS" "$PEDA_DIR/lib/six.py"
        rm -rf "$PEDA_DIR/lib/__pycache__"
        ok "replaced bundled six 1.9.0 with system six ($SIX_SYS)"
    else
        ok "already fixed ($(grep -m1 __version__ "$PEDA_DIR/lib/six.py" 2>/dev/null || echo 'unknown'))"
    fi
else
    bad "system six.py not found -- install python3-six"
fi

# ---------------------------------------------------------------------------
log "3/5  angelheap patch (tracemalloc on glibc >= 2.41)"
if PWNDB_DIR="$PWNDB_DIR" python3 - >/tmp/gdb-angelheap-patch.out 2>&1 <<'PYEOF'
import os, shutil, sys
p = os.path.join(os.environ["PWNDB_DIR"], "angelheap", "angelheap.py")
src = open(p).read()
MARK_TRACE = "TRACE_PUBLIC" in src                              # trace_malloc patch?
MARK_FAST = "fastbinsY member gone (glibc >= 2.44)" in src     # fastbinsY patch?
if MARK_TRACE and MARK_FAST:                                    # both -> idempotent
    print("ALREADY_PATCHED")
    sys.exit(0)
# Backup: copyFILE (never copy — copy also chmods the destination to the
# source mode, and chmod on a pre-existing root-owned .orig fails EPERM
# for a non-owner under the role). A pre-existing .orig is kept as-is.
if not os.path.exists(p + ".orig"):
    shutil.copyfile(p, p + ".orig")
    print("BACKUP", p + ".orig")
else:
    print("BACKUP EXISTS -- keeping existing", p + ".orig")

def rep(old, new):
    global src
    assert src.count(old) == 1, "anchor not unique: %r" % old[:60]
    src = src.replace(old, new)

applied = []

# Patch 1: glibc >= 2.41 removed _int_malloc/_int_free -> trace the public
# malloc()/free() entry points instead (args are in rdi there, not rsi).
if not MARK_TRACE:
    rep("system_mem = 0x21000\n",
        "system_mem = 0x21000\n\n"
        "# Pwngdb patch: when glibc >= 2.41 removed _int_malloc/_int_free, trace the\n"
        "# public malloc()/free() entry points instead (args are in rdi there, not rsi)\n"
        "TRACE_PUBLIC = False\n")

    rep('''        if arch == "x86-64":
            reg = "$rsi"
            arg = int(gdb.execute("info register " + reg,to_string=True).split()[1].strip(),16)''',
        '''        if arch == "x86-64":
            reg = "$rdi" if TRACE_PUBLIC else "$rsi"
            arg = int(gdb.execute("info register " + reg,to_string=True).split()[1].strip(),16)''')

    rep('''        if arch == "x86-64":
            reg = "$rsi"
            result = int(gdb.execute("info register " + reg,to_string=True).split()[1].strip(),16) + 0x10''',
        '''        if arch == "x86-64":
            if TRACE_PUBLIC:
                # public free(void *ptr): ptr in rdi is already the user pointer
                reg = "$rdi"
                result = int(gdb.execute("info register " + reg,to_string=True).split()[1].strip(),16)
            else:
                reg = "$rsi"
                result = int(gdb.execute("info register " + reg,to_string=True).split()[1].strip(),16) + 0x10''')

    rep('''    mallocbp = Malloc_Bp_handler("*" + "_int_malloc")
    freebp = Free_Bp_handler("*" + "_int_free")
    memalignbp = Memalign_Bp_handler("*" + "_int_memalign")
    reallocbp = Realloc_Bp_handler("*" + "_int_realloc")''',
        '''    global TRACE_PUBLIC
    # glibc >= 2.41 removed _int_malloc/_int_free; fall back to public entry points
    int_syms = True
    for s in ("_int_malloc", "_int_free"):
        try:
            gdb.parse_and_eval(s)
        except Exception:
            int_syms = False
            break
    if int_syms:
        TRACE_PUBLIC = False
        mallocbp = Malloc_Bp_handler("*" + "_int_malloc")
        freebp = Free_Bp_handler("*" + "_int_free")
    else:
        TRACE_PUBLIC = True
        mallocbp = Malloc_Bp_handler("*" + "malloc")
        freebp = Free_Bp_handler("*" + "free")
    try:
        memalignbp = Memalign_Bp_handler("*" + "_int_memalign")
    except Exception:
        memalignbp = None
    try:
        reallocbp = Realloc_Bp_handler("*" + "_int_realloc")
    except Exception:
        reallocbp = None''')

    applied.append("trace_malloc")

# Patch 2: glibc >= 2.44 removed fastbinsY from struct malloc_state (the
# fastbins are gone entirely) -> skip the fastbin dump instead of dying
# on the missing member ("There is no member named fastbinsY").
if not MARK_FAST:
    rep('''    cmd = "x/" + word + "&((struct malloc_state *)" + hex(arena) + ").fastbinsY"
    fastbinsY = int(gdb.execute(cmd,to_string=True).split(":")[0].split()[0].strip(),16)''',
        '''    # glibc >= 2.44: fastbinsY member gone (glibc >= 2.44) -- fastbins were
    # removed from malloc entirely; skip the fastbin dump instead of dying.
    try:
        cmd = "x/" + word + "&((struct malloc_state *)" + hex(arena) + ").fastbinsY"
        fastbinsY = int(gdb.execute(cmd,to_string=True).split(":")[0].split()[0].strip(),16)
    except Exception:
        print("[-] no fastbins (glibc >= 2.44)")
        return''')

    applied.append("fastbinsY")

open(p, "w").write(src)
print("PATCHED:", ", ".join(applied))
PYEOF
then
    ok "angelheap.py trace_malloc + fastbinsY compat in place"
else
    bad "angelheap patch failed"
    show_evidence "$(cat /tmp/gdb-angelheap-patch.out)"
fi
rm -f /tmp/gdb-angelheap-patch.out

# ---------------------------------------------------------------------------
log "4/5  ~/.gdbinit (multiplexer) + ~/.gdbinit_pwndbg"
# migration: legacy file (old install_gdb.bash, no marker blocks) -> backup + reset;
# custom/unknown files are kept, only our block is appended
GDBINIT="$HOME_DIR/.gdbinit"
if [ -f "$GDBINIT" ] && ! grep -q '^# >>>' "$GDBINIT"; then
    [ -f "$HOME_DIR/.gdbinit.legacy" ] || cp "$GDBINIT" "$HOME_DIR/.gdbinit.legacy"
    grep -q '^# ~/.gdbinit -- generated by install_gdb.bash' "$GDBINIT" \
        && : > "$GDBINIT" || true   # || true: custom files (no signature) must not abort
fi
{
    echo "python"
    echo "import warnings"
    echo 'warnings.filterwarnings("ignore", category=SyntaxWarning)'
    echo "end"
    echo
    echo "define init-peda"
    echo "source $PEDA_DIR/peda.py"
    echo "end"
    echo "document init-peda"
    echo "Initializes the PEDA (Python Exploit Development Assistant for GDB) framework"
    echo "end"
    echo
    echo "define init-pwngdb"
    echo "source $PEDA_DIR/peda.py"
    echo "source $PWNDB_DIR/pwngdb.py"
    echo "source $PWNDB_DIR/angelheap/gdbinit.py"
    [ -f "$HOME_DIR/heapview/heapview.py" ] && echo "source ~/heapview/heapview.py"
    [ -f "$HOME_DIR/stackview/stackview.py" ] && echo "source ~/stackview/stackview.py"
    echo "end"
    echo "document init-pwngdb"
    echo "Initializes Pwngdb (pwngdb.py + angelheap) for heap debugging"
    echo "end"
    echo
    if [ "$HAVE_PWNDBG" = "1" ]; then
        echo "define init-pwndbg"
        # pwndbg's gdbinit.py only adds the .venv site-packages when it can
        # RESOLVE the venv: PWNDBG_VENV_PATH env, a share/ wheel layout, or a
        # .pwndbg_root marker -- none exist in our checkout layout, so without
        # this the deps (capstone6pwndbg, ...) are invisible to gdb
        # (ModuleNotFoundError) while the venv itself is complete.
        echo "set environment PWNDBG_VENV_PATH \"$PWNDBG_DIR/.venv\""
        # pwndbg's gdbinit self-verifies the venv against uv.lock and runs
        # `uv sync` ITSELF when it sees a mismatch -- as a non-root user
        # against the role-owned .venv that write dies (EPERM) and takes the
        # whole plugin down. The ROLE owns the sync; gdb must not.
        echo "set environment PWNDBG_NO_AUTOUPDATE 1"
        echo "source ~/.gdbinit_pwndbg"
        echo "end"
        echo "document init-pwndbg"
        echo "Initializes PwnDBG"
        echo "end"
        echo
    fi
    if [ -f "$GEF_DIR/gef.py" ]; then
        echo "define init-gef"
        echo "source $GEF_DIR/gef.py"
        echo "end"
        echo "document init-gef"
        echo "Initializes GEF (GDB Enhanced Features)"
        echo "end"
        echo
    fi
    if [ "$HAVE_PWNDBG" = "1" ]; then
        echo "define pwn"
        echo "init-pwndbg"
        echo "init-pwngdb"
        echo "end"
        echo "document pwn"
        echo "Default combo: pwndbg + pwngdb (+peda/angelheap/heapview)"
        echo "end"
        echo
    fi
    echo "# re-init angelheap heap tracking on every 'run'"
    echo "define hook-run"
    echo "python"
    echo "try:"
    echo "    import angelheap"
    echo "    angelheap.init_angelheap()"
    echo "except Exception:"
    echo "    pass"
    echo "end"
    echo "end"
} | gdbinit_block gdb-plugins
if [ "$HAVE_PWNDBG" = "1" ]; then
    echo "source $PWNDBG_DIR/gdbinit.py" > "$HOME_DIR/.gdbinit_pwndbg"
    ok "~/.gdbinit_pwndbg -> $PWNDBG_DIR/gdbinit.py"
fi
grep -q 'define init-pwngdb' "$HOME_DIR/.gdbinit" \
    && ok "~/.gdbinit multiplexer written (backup: .gdbinit.legacy/.bak)" || bad "gdbinit block missing"
# ---------------------------------------------------------------------------
# gdbrpc bootstrap (some-random-tools/gdbrpc): source line ONLY when the
# bootstrap exists -- odem.development.gdb ensures the install; standalone
# installs opt in by installing gdbrpc first.
GDBRPC_BOOT="$HOME_DIR/.config/gdbrpc/bootstrap.py"
if [ -f "$GDBRPC_BOOT" ]; then
    printf 'source %s\n' "$GDBRPC_BOOT" | gdbinit_block gdbrpc
    ok "~/.gdbinit sources the gdbrpc bootstrap"
else
    sed -i "/^# >>> gdbrpc >>>$/,/^# <<< gdbrpc <<</d" "$HOME_DIR/.gdbinit" 2>/dev/null || true
    info "gdbrpc not installed -- no bootstrap source line"
fi

# ---------------------------------------------------------------------------
log "5/5  verification (/tmp test binaries)"
cat > /tmp/gtest.c <<'EOF'
#include <stdio.h>
#include <stdlib.h>
int main(void) {
    void *a = malloc(0x20);
    void *b = malloc(0x100);
    void *c = malloc(0x20);
    fprintf(stderr, "a=%p b=%p c=%p\n", a, b, c);
    free(b);
    free(a);
    free(c);
    return 0;
}
EOF
cat > /tmp/gdblfree.c <<'EOF'
#include <stdlib.h>
int main(void) {
    void *a = malloc(0x20);
    void *b = malloc(0x20);
    free(a);
    free(b);
    free(a);   /* double free -> tcache abort */
    return 0;
}
EOF
gcc -g -O0 -o /tmp/gtest     /tmp/gtest.c     || bad "gtest build failed"
gcc -g -O0 -o /tmp/gdblfree  /tmp/gdblfree.c  || bad "gdblfree build failed"

cat > /tmp/gt-check.gdb <<'EOF'
set pagination off
init-pwngdb
starti
break gtest.c:9
continue
heapinfo
parseheap
quit
EOF
OUT=$(cd /tmp && timeout 150 gdb -q -batch -x /tmp/gt-check.gdb ./gtest 2>&1 || true)
if echo "$OUT" | grep -q 'top:'; then ok "pwngdb heapinfo  -> arena/top/tcache"; else bad "heapinfo broken"; show_evidence "$OUT"; fi
if echo "$OUT" | grep -q 'Used'; then ok "pwngdb parseheap  -> chunk table"; else bad "parseheap broken"; show_evidence "$OUT"; fi
N=$(echo "$OUT" | grep -c 'SyntaxWarning' || true)
[ "$N" -eq 0 ]                    && ok "no SyntaxWarnings (filter active)"  || bad "$N SyntaxWarnings"

cat > /tmp/gt-trace.gdb <<'EOF'
set pagination off
init-pwngdb
starti
break main
continue
tracemalloc on
continue
quit
EOF
OUT2=$(cd /tmp && timeout 150 gdb -q -batch -x /tmp/gt-trace.gdb ./gdblfree 2>&1 || true)
if echo "$OUT2" | grep -q 'double free detected'; then ok "tracemalloc -> double-free detection"; else bad "tracemalloc broken"; show_evidence "$OUT2"; fi

cat > /tmp/gt-pwn.gdb <<'EOF'
set pagination off
pwn
starti
break gtest.c:9
continue
heap
quit
EOF
if [ "$HAVE_PWNDBG" = "1" ]; then
    OUT3=$(cd /tmp && timeout 150 gdb -q -batch -x /tmp/gt-pwn.gdb ./gtest 2>&1 || true)
    OUT3=$(echo "$OUT3" | strip_ansi)
    if echo "$OUT3" | grep -q 'Top chunk'; then ok "pwn combo -> pwndbg heap works"; else bad "pwn/heap broken"; show_evidence "$OUT3"; fi
else
    info "pwndbg missing -- skipping pwn check"
fi

cat > /tmp/gt-gef.gdb <<'EOF'
set pagination off
init-gef
starti
break gtest.c:9
continue
heap chunks
quit
EOF
if [ -f "$GEF_DIR/gef.py" ]; then
    OUT4=$(cd /tmp && timeout 150 gdb -q -batch -x /tmp/gt-gef.gdb ./gtest 2>&1 || true)
    OUT4=$(echo "$OUT4" | strip_ansi)
    echo "$OUT4" | grep -q 'Chunk(addr=' && ok "gef -> heap chunks"             || bad "gef heap broken"
else
    info "gef missing -- skipping gef check"
fi
rm -f /tmp/gt-check.gdb /tmp/gt-trace.gdb /tmp/gt-pwn.gdb /tmp/gt-gef.gdb /tmp/gtest* /tmp/gdblfree*

echo
echo "  gdb-plugins: $PASS passed, $FAIL failed"
[ "$FAIL" -eq 0 ] && exit 0 || exit 1