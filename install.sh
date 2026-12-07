#!/bin/sh
# Sets up what the Ente Auth panel needs.
#
#   sh install.sh              install what is missing, then sign in
#   sh install.sh --no-login   install what is missing and stop
#
# Two programs are needed, and they do different things:
#
#   ente          the official Ente CLI. It is used for one thing: signing in,
#                 which creates the vault file and the key in the keyring.
#   ente-client   the client of this plugin. It reads and writes the vault.
#
# Both go to ~/.local/bin, which needs no root and no password. Whatever is
# already installed is left alone, so the script can be run again.

set -eu

BIN="${HOME}/.local/bin"
PLUGIN=$(cd "$(dirname "$0")" && pwd)
REPO="scooutzz/omarchy-ente-auth"
mkdir -p "$BIN"

say() { printf '\n\033[1m%s\033[0m\n' "$1"; }
note() { printf '%s\n' "$1"; }
fail() { printf '\n%s\n' "$1" >&2; exit 1; }
have() { command -v "$1" >/dev/null 2>&1; }

# The architectures, the way the releases name them.
case "$(uname -m)" in
  x86_64 | amd64) ARCH=amd64; CLIENT=x86_64 ;;
  aarch64 | arm64) ARCH=arm64; CLIENT=aarch64 ;;
  *) ARCH=""; CLIENT="" ;;
esac

# ---- the Ente CLI: it signs in, nothing else ------------------------------

ENTE="${BIN}/ente"
if [ -x "$ENTE" ] || have ente; then
  say "The Ente CLI is already installed."
else
  [ -n "$ARCH" ] || fail "There is no Ente CLI for $(uname -m)."
  say "Installing the Ente CLI…"

  # The newest release of the repository is not the CLI's, so the tags are
  # read and the newest one that belongs to the CLI is picked.
  tag=$(curl -fsSL "https://api.github.com/repos/ente/ente/releases?per_page=30" \
    | grep -o '"tag_name": *"ente-cli-[^"]*"' | head -1 | cut -d'"' -f4)
  [ -n "$tag" ] || fail "Could not find the latest Ente CLI release."

  url="https://github.com/ente/ente/releases/download/${tag}/${tag}-linux-${ARCH}.tar.gz"
  archive=$(mktemp)
  curl -fsSL "$url" -o "$archive" || fail "Could not download the Ente CLI."
  tar xzf "$archive" -C "$BIN" || fail "Could not unpack the Ente CLI."
  rm -f "$archive"
  note "Installed ${tag}."
fi
[ -x "$ENTE" ] || ENTE=$(command -v ente)

# ---- the client of this plugin --------------------------------------------

CLIENT_BIN="${BIN}/ente-client"
if [ -x "$CLIENT_BIN" ]; then
  say "The client is already installed."
else
  installed=no

  # A released client for this machine needs no toolchain at all. The
  # address is the one the browser downloads from, not the one the API
  # answers on, which would hand back a description of the file instead of
  # the file.
  if [ -n "$CLIENT" ]; then
    url=$(curl -fsSL "https://api.github.com/repos/${REPO}/releases/latest" 2>/dev/null \
      | grep -o "https://github.com/[^\"]*/releases/download/[^\"]*ente-client-${CLIENT}" \
      | head -1 || true)
    if [ -n "$url" ]; then
      say "Downloading the client…"
      if curl -fsSL "$url" -o "$CLIENT_BIN" && chmod +x "$CLIENT_BIN" \
        && "$CLIENT_BIN" --version >/dev/null 2>&1; then
        installed=yes
      else
        # A download that does not run is worse than none: the build below
        # takes over.
        rm -f "$CLIENT_BIN"
        note "The download did not work; building instead."
      fi
    fi
  fi

  # Without one, the client is built from the source that came with the
  # plugin.
  if [ "$installed" = no ]; then
    have cargo || fail "There is no client for $(uname -m), and no Rust toolchain to build one.
Install Rust from https://rustup.rs and run this again."
    say "Building the client from source…"
    if ! (cd "${PLUGIN}/client" && cargo build --release); then
      # The keyring reaches the secret service over dbus, and its bindings
      # are built against the system library.
      fail "The client did not build. If the error names the system library dbus-1,
install its headers: libdbus-1-dev on Debian and Ubuntu, dbus-devel on Fedora,
dbus on Arch. Then run this again."
    fi
    cp "${PLUGIN}/client/target/release/ente-client" "$CLIENT_BIN"
  fi
  note "Installed to ${CLIENT_BIN}."
fi

# ---- sign in --------------------------------------------------------------

if [ "${1:-}" = "--no-login" ]; then
  say "Ready. Open the Ente Auth panel again."
  exit 0
fi

say "Signing in to Ente Auth…"
"$ENTE" account login --app auth || fail "The sign in did not go through. Run this again to try once more."

say "Ready. Open the Ente Auth panel again."
