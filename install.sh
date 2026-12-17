#!/usr/bin/env bash
# Install mps-development-gdb — the gdb heap-debugging & reverse-engineering
# kit: OS packages (best-effort per distro), then the per-feature installers.
#
#   heapview     auto-refresh heap views (stop-hook -> one file per view, tmux panes)
#   stackview    auto-refresh stack views (same architecture)
#   gdb-plugins  peda + Pwngdb(angelheap) + gef + pwndbg -> COMMON REPO LOCATION
#                (MPS_REPO_BASE, default /srv/repo/github; NOT per-user homes),
#                six + angelheap fixes, ~/.gdbinit multiplexer + gdbrpc source
#   testprograms heap/dblfree/gods test binaries -> <repo>/out (gitignored)
#
# Toggles (defaults mirror the odem.development.gdb role):
#   MPS_GDB_ENABLE_PACKAGES    skip OS packages when 0
#   MPS_GDB_ENABLE_PLUGINS     skip plugin clones/.gdbinit wiring when 0
#   MPS_GDB_ENABLE_HEAPVIEW    skip the heapview feature when 0
#   MPS_GDB_ENABLE_STACKVIEW   skip the stackview feature when 0
#   MPS_GDB_ENABLE_TESTPROGRAMS skip test binaries build when 0
#   MPS_GDB_REPO_BASE          plugin clone base (default /srv/repo/github)
#
# Order matters: gdb-plugins FIRST — the heapview/stackview self-verify runs
# through `init-pwngdb` (a multiplexer define the plugins installer wires
# into ~/.gdbinit), and peda's bundled six must already be fixed before it
# loads inside that define. The plugins' `pwn` combo embeds
# init-heapview/init-stackview only when those blocks are already wired, so
# a fresh full install and a re-run converge on the same multiplexer.
set -euo pipefail

SRC="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"

#--- Distro detection -----------------------------------------------------------
detect_distro() {
    local id
    id="$(grep -sE '^ID=' /etc/os-release | head -1 | cut -d= -f2 | tr -d '\"')"
    case "${id}" in
        debian|ubuntu) echo "debian" ;;
        fedora|rhel)   echo "fedora" ;;
        *)
            if command -v apt-get >/dev/null 2>&1; then echo "debian"
            elif command -v dnf >/dev/null 2>&1; then echo "fedora"
            else echo "none"; fi ;;
    esac
}

#--- System: OS packages (best-effort) ------------------------------------------
ENABLE_PACKAGES="${MPS_GDB_ENABLE_PACKAGES:-1}"
if [[ "${ENABLE_PACKAGES}" != 1 ]]; then
    echo "==> mps-development-gdb: OS packages skipped (MPS_GDB_ENABLE_PACKAGES=0)"
else
    export MPS_GDB_REPO_BASE="${MPS_GDB_REPO_BASE:-/srv/repo/github}"
    case "$(detect_distro)" in
        debian) "${SRC}/install-debian.sh" || echo "==> WARN: install-debian.sh failed; continuing" ;;
        fedora)  "${SRC}/install-fedora.sh"  || echo "==> WARN: install-fedora.sh failed; continuing" ;;
        *)       echo "==> Unsupported distro — no OS packages" >&2 ;;
    esac
fi

#--- Features (each installer is idempotent + self-verifying) -------------------
ENABLE_PLUGINS="${MPS_GDB_ENABLE_PLUGINS:-1}"
ENABLE_HEAPVIEW="${MPS_GDB_ENABLE_HEAPVIEW:-1}"
ENABLE_STACKVIEW="${MPS_GDB_ENABLE_STACKVIEW:-1}"
ENABLE_TESTPROGRAMS="${MPS_GDB_ENABLE_TESTPROGRAMS:-1}"

# NB: plain `[[ x ]] && run || echo skipped` under set -e MASKS a failing
# installer as "skipped" — a rc!=0 from a feature must fail the whole run
# (the ansible role reports PASS/FAIL per feature from these exits), so
# each feature runs in an explicit if/else.
if [[ "${ENABLE_PLUGINS}" = 1 ]]; then
    bash "${SRC}/gdb-plugins/install.sh"
else
    echo "==> gdb-plugins skipped"
fi
if [[ "${ENABLE_HEAPVIEW}" = 1 ]]; then
    bash "${SRC}/heapview/install.sh"
else
    echo "==> heapview skipped"
fi
if [[ "${ENABLE_STACKVIEW}" = 1 ]]; then
    bash "${SRC}/stackview/install.sh"
else
    echo "==> stackview skipped"
fi
if [[ "${ENABLE_TESTPROGRAMS}" = 1 ]]; then
    bash "${SRC}/testprograms/install.sh"
else
    echo "==> testprograms skipped"
fi

echo "==> mps-development-gdb install complete."
echo "    In gdb: pwn   (default combo: pwndbg + pwngdb + heapview/stackview)"
echo "    Views:   bash ~/heapview/heapview-pane.sh heapinfo   (one tmux pane per view)"