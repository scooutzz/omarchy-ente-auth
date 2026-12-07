# Ente Auth for Omarchy

The two-factor codes of your [Ente Auth](https://ente.io/auth) vault, in the
Omarchy bar.

Ente Auth is the authenticator app from [Ente](https://ente.io): it keeps the
codes that prove who you are when a site asks for a second factor, and it
keeps them end to end encrypted, so that only you can read them. This plugin
puts those codes one click away in the bar, and lets you add, change and
remove them without opening another app.

![The panel: every account, its code, and the seconds it has left](preview.png)

The bar carries a single key icon. Click it and a panel opens with every
account, its current code, and the seconds left before that code changes.
Click a code — or press Enter — and it is copied, and the panel steps aside.

Needs Omarchy 4.5 or newer. It runs inside the shell like any other bar
widget, and starts no second process.

## Install

```sh
omarchy plugin add https://github.com/scooutzz/omarchy-ente-auth.git --enable
```

The widget lands in the right-hand section of the bar. Move it wherever you
like with:

```sh
omarchy bar move io.github.scooutzz.ente-auth --section left
```

## Dependencies

| What | Why |
| --- | --- |
| `ente-client` | The client of this plugin: it reads and writes the vault. Installed by the first run. |
| `ente` | The official Ente CLI, used for one thing: signing in. Installed by the first run. |
| An Ente account | With Auth codes in it. |

Both programs go to `~/.local/bin` and need no root, and the first run
installs them for you. Nothing else is required: the panel needs no other
plugin.

If you would rather install them yourself, the client is a single Rust
binary — `cargo build --release` in `client/`, which needs a
[Rust toolchain](https://rustup.rs) and the dbus headers (`libdbus-1-dev` on
Debian and Ubuntu, `dbus-devel` on Fedora, `dbus` on Arch). The Ente CLI is
published by Ente. The panel finds both on your `PATH`.

## First run

Open the panel. It will say that Ente Auth is not set up yet, and offer a
single step. Click it, and a terminal opens that:

1. installs the official Ente CLI, used for one thing: signing in;
2. installs the client of this plugin, which reads and writes the vault;
3. signs in to your Ente account.

Nothing needs root or a password, and both programs go to `~/.local/bin`.
Whatever is already installed is left alone, so the step can be run again.

The client is downloaded from this repository's releases for your machine.
On a machine with no release to download, it is built from the source that
came with the plugin, which needs a [Rust toolchain](https://rustup.rs).

## How it gets the codes

The plugin does not talk to the Ente CLI for the codes. It talks to its own
client, `ente-client`, which speaks to the Ente API directly.

The client reads the state the Ente CLI keeps on this machine — the key in
the keyring and the vault file, which hold the master key of the account and
the token of the session — so no password is ever asked for. The codes are
sealed the way the Ente client seals them, with the same crates the Ente
client uses, so the two read each other's vaults.

The codes are cached the way the server holds them: sealed. A read that
follows a read is answered from the disk, and the panel keeps showing the
codes of the last sync when the network is away.

## Using it

**Copy** a code by clicking it, or with `Enter`.

**Add** a code with the `+` beside the title, or `Ctrl-n`. The form carries
the fields the Ente Auth app has: the type (TOTP, HOTP or Steam), the issuer,
the account and the secret. The algorithm, the number of digits and the
period sit behind **Advanced**, because they are almost always the defaults.

The QR button in the corner scans a QR code on the screen: the screen freezes,
you drag over the code, and the form fills itself in. What it reads can be
corrected before the code is added.

**Change** a code with the pencil on its row, or `Ctrl-e`. The form opens
filled with what the code already holds. What the form cannot show — the
notes, the tags, whether it is pinned, its icon, the counter of an HOTP code
— is kept as it was.

**Remove** a code with the bin on its row, or `Ctrl-d`. The panel asks first,
naming the code, because this cannot be undone.

Typing filters the accounts, so the search line takes the focus as soon as the
panel opens.

## Settings

| Setting | What it does |
| --- | --- |
| `clearClipboardAfter` | How long a copied code stays in the clipboard, in seconds (30 by default, 0 keeps it). |
| `refreshSeconds` | How often the codes are refreshed while the panel is open (25s by default). |
| `cliPath` | Path to the `ente-client` binary, when it is not on your `PATH`. |

Settings live in `~/.config/omarchy/shell.json` under the widget's entry, and
can also be changed from the Omarchy settings panel.

## Remove

```sh
omarchy plugin remove io.github.scooutzz.ente-auth
```

That takes the plugin out of the bar and deletes its folder. Two things are
left behind on purpose, because other things may be using them:

- `~/.local/bin/ente-client` — the client. Delete it if nothing else needs it.
- `~/.local/bin/ente` — the Ente CLI. It is the official tool; remove it with
  your package manager, or leave it.

The cache needs no cleaning either: it lives in
`~/.local/state/io.github.scooutzz.ente-auth/` and holds nothing a new
install could not fetch again. Your codes are in your Ente account, and
none of this touches them.

## Keyboard

| Key | What it does |
| --- | --- |
| `Up` / `Down` | Move between codes |
| `Ctrl-j` / `Ctrl-k` | Move between codes |
| `Enter` | Copy the selected code |
| `Ctrl-n` | Add a code |
| `Ctrl-e` | Change the selected code |
| `Ctrl-d` | Remove the selected code |
| `Esc` | Close the panel (in the form: go back to the list) |

The widget also answers on the shell's socket, which is handy for a
keybinding:

```sh
# open the form that adds a code
omarchy-shell io.github.scooutzz.ente-auth add
# copy the first code
omarchy-shell io.github.scooutzz.ente-auth copy 0
# sync again
omarchy-shell io.github.scooutzz.ente-auth refresh
```

## Security

- **The clipboard.** A copied code is marked sensitive, so Omarchy's clipboard
  history leaves it out, and it is cleared again after a while — but only when
  the clipboard still holds that code, never a copy of your own.
- **The process list.** The code is handed to `wl-copy` over its standard
  input, so it never appears in a command line that anything on the machine
  could read.
- **The disk.** The panel writes nothing. The client keeps a cache in
  `~/.local/state/io.github.scooutzz.ente-auth/cache.json`, readable by its
  owner alone, and it holds the codes the way the server does: sealed with
  the key of the vault. No secret reaches it in the clear.
- **Untrusted text.** Account names come from a server. They are length
  limited, stripped of control characters and always rendered as plain text.
  The one place the plugin hands text to something it does not own is the
  body of a failure notification, which the shell draws as styled text; what
  the client said is made inert before it goes there.

## Development

```sh
omarchy plugin validate ~/.config/omarchy/plugins/io.github.scooutzz.ente-auth
python3 tests/test_catalogs.py
node tests/test_model.js
node tests/test_client.js     # needs the client and a vault; skips without them
cd client && cargo test
```

The plugin reloads itself when a file under its folder changes. If a change
does not show up:

```sh
omarchy-shell shell rescanPlugins
```

A release is made by tagging: pushing a `v*` tag builds the client for
`x86_64` and `aarch64` and publishes it, which is where the setup step looks
for it.

## License

AGPL-3.0, like the Ente client whose crypto this plugin reuses. The full
text is in `LICENSE`, and `NOTICE` carries the copyright and the attribution.
