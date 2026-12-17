#!/usr/bin/env bash
# install-fedora.sh -- OS packages for mps-development-gdb (RedHat family).
# dnf CLI (NOT ansible; this is the standalone installer) — gdb + git/gcc,
# python3-six (peda fix), tmux (view panes). glibc-debuginfo is the Fedora
# counterpart of Debian's libc6-dbg (full malloc/main_arena symbols for
# pwngdb/angelheap): the package lives in the debuginfo repo — best-effort,
# pwngdb degrades gracefully without it.
set -euo pipefail

[ "$(id -u)" -eq 0 ] && SUDO="" || SUDO="sudo"

if $SUDO dnf install -y gdb git python3 gcc python3-six tmux >/dev/null 2>&1; then
    echo "==> install-fedora.sh: packages installed/present"
else
    echo "==> WARN: dnf install failed — check network/repos" >&2
    exit 1
fi

# Full libc debug symbols (main_arena struct): separate repo on Fedora.
if $SUDO dnf install -y glibc-debuginfo >/dev/null 2>&1 \
    || $SUDO dnf debuginfo-install -y glibc >/dev/null 2>&1; then
    echo "==> install-fedora.sh: glibc-debuginfo installed"
else
    echo "==> WARN: glibc-debuginfo unavailable — pwngdb heapinfo may lack full arena symbols" >&2
fi