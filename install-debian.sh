#!/usr/bin/env bash
# install-debian.sh -- OS packages for mps-development-gdb (Debian family).
# gdb + git/gcc (kit + test binaries), libc6-dbg (full malloc/main_arena
# symbols for pwngdb/angelheap), python3-six (peda fix), tmux (view panes).
set -euo pipefail

export DEBIAN_FRONTEND=noninteractive
[ "$(id -u)" -eq 0 ] && SUDO="" || SUDO="sudo"

$SUDO apt-get update -qq >/dev/null 2>&1 || echo "==> apt update failed (offline?) — continuing"
if $SUDO apt-get install -y gdb git python3 gcc libc6-dbg python3-six tmux >/dev/null 2>&1; then
    echo "==> install-debian.sh: packages installed/present"
else
    echo "==> WARN: apt install failed — check network/sources" >&2
    exit 1
fi