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
#
# Nothing is run before it is checked. Each artifact comes from a pinned
# release, into a staging directory outside ~/.local/bin, and is compared
# with the digests published with that release before it is installed. The
# client handles authentication secrets, so this is not a detail.

set -eu

BIN="${HOME}/.local/bin"
PLUGIN=$(cd "$(dirname "$0")" && pwd)
REPO="scooutzz/omarchy-ente-auth"

# The Ente CLI release this plugin was reviewed against. Bump it deliberately,
# together with the digests it is checked against: the installer never takes
# whatever is newest.
ENTE_CLI_TAG="ente-cli-v0.4.7"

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

# The client release is pinned to the version of the plugin, so a plugin
# always installs the client it was reviewed with.
VERSION=$(sed -n 's/.*"version"[[:space:]]*:[[:space:]]*"\([^"]*\)".*/\1/p' \
  "${PLUGIN}/manifest.json" | head -1)
[ -n "$VERSION" ] || fail "Could not read the version of the plugin."

# Nothing is unpacked into the executable directory: everything lands here
# first, and only the expected file is taken out of it.
STAGE=$(mktemp -d)
trap 'rm -rf "$STAGE"' EXIT INT TERM

# Whether a file matches the digest the release publishes for it.
verify() {
  # $1 the file, $2 the published digests, $3 the name they use
  want=$(awk -v name="$3" '$2 == name { print $1; exit }' "$2" 2>/dev/null)
  [ -n "$want" ] || return 1
  got=$(sha256sum "$1" | cut -d' ' -f1)
  [ "$want" = "$got" ]
}

# ---- the Ente CLI: it signs in, nothing else ------------------------------

ENTE="${BIN}/ente"
if [ -x "$ENTE" ] || have ente; then
  say "The Ente CLI is already installed."
else
  [ -n "$ARCH" ] || fail "There is no Ente CLI for $(uname -m)."
  say "Installing the Ente CLI…"

  base="https://github.com/ente/ente/releases/download/${ENTE_CLI_TAG}"
  # The asset is named after the tag, which already says it is the CLI.
  archive="${ENTE_CLI_TAG}-linux-${ARCH}.tar.gz"

  curl -fsSL "${base}/${archive}" -o "${STAGE}/${archive}" \
    || fail "Could not download the Ente CLI."
  curl -fsSL "${base}/SHA256SUMS" -o "${STAGE}/ente-sums" \
    || fail "Could not download the digests of the Ente CLI."
  verify "${STAGE}/${archive}" "${STAGE}/ente-sums" "$archive" \
    || fail "The Ente CLI does not match the digests published with ${ENTE_CLI_TAG}."

  mkdir -p "${STAGE}/cli"
  tar xzf "${STAGE}/${archive}" -C "${STAGE}/cli" || fail "Could not unpack the Ente CLI."
  [ -f "${STAGE}/cli/ente" ] || fail "The Ente CLI archive holds no ente."
  install -m 0755 "${STAGE}/cli/ente" "$ENTE"
  note "Installed ${ENTE_CLI_TAG}, digest checked."
fi
[ -x "$ENTE" ] || ENTE=$(command -v ente)

# ---- the client of this plugin --------------------------------------------

CLIENT_BIN="${BIN}/ente-client"
if [ -x "$CLIENT_BIN" ]; then
  say "The client is already installed."
else
  installed=no

  # A verified client for this machine needs no toolchain at all.
  if [ -n "$CLIENT" ]; then
    base="https://github.com/${REPO}/releases/download/v${VERSION}"
    asset="ente-client-${CLIENT}"
    say "Downloading the client…"
    if curl -fsSL "${base}/${asset}" -o "${STAGE}/${asset}" \
      && curl -fsSL "${base}/SHA256SUMS" -o "${STAGE}/client-sums" \
      && verify "${STAGE}/${asset}" "${STAGE}/client-sums" "$asset"; then
      install -m 0755 "${STAGE}/${asset}" "$CLIENT_BIN"
      installed=yes
      note "Installed v${VERSION}, digest checked."
    else
      note "No verified client for $(uname -m); building instead."
    fi
  fi

  # Without one, the client is built from the source that came with the
  # plugin, with the lockfile it was reviewed with.
  if [ "$installed" = no ]; then
    have cargo || fail "There is no verified client for $(uname -m), and no Rust toolchain to build one.
Install Rust from https://rustup.rs and run this again."
    say "Building the client from source…"
    if ! (cd "${PLUGIN}/client" && cargo build --release --locked); then
      # The keyring reaches the secret service over dbus, and its bindings
      # are built against the system library.
      fail "The client did not build. If the error names the system library dbus-1,
install its headers: libdbus-1-dev on Debian and Ubuntu, dbus-devel on Fedora,
dbus on Arch. Then run this again."
    fi
    install -m 0755 "${PLUGIN}/client/target/release/ente-client" "$CLIENT_BIN"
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
