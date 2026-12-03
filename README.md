# Ente Auth for Omarchy

Your [Ente Auth](https://ente.io/auth) two-factor codes in the Omarchy bar.

The bar carries a single key icon. Click it and a panel opens with every
account, its current code, and the seconds left before that code changes.
Click a code — or press Enter — and it is copied, and the panel steps aside.

## How it gets the codes

The plugin talks to the official [Ente CLI](https://ente.com/help/cli). The
CLI is the only thing that ever holds your account secrets: it decrypts them
and hands back a finished code. The plugin never sees a secret, and no code is
written to disk.

```
ente auth code list --json --no-input     # the accounts
ente auth code view <id> --json --no-input # one code and its expiry
```

## Requirements

The Ente CLI, on your `PATH`. The panel offers to install it for you — it
opens a floating terminal that fetches the current release, no root and no
password needed:

```sh
mkdir -p $HOME/.local/bin
url=$(curl -fsSL https://api.github.com/repos/ente/ente/releases/latest \
  | grep -o 'https://[^"]*linux-amd64.tar.gz' | head -1)
curl -fsSL $url | tar xz -C $HOME/.local/bin
```

The AUR package works too, and the plugin falls back to it:

```sh
omarchy pkg aur add ente-cli-bin
```

A copy of the CLI installed for the user (`~/.local/bin/ente`) is preferred
over the one the system has, so a release and an older package can live side
by side.

Then sign in once. The panel offers this as well, in a floating terminal:

```sh
ente account login --app auth
```

The codes themselves are still managed in the Ente Auth app; the CLI only
reads them.

## Install

```sh
omarchy plugin add git@github.com:scooutzz/omarchy-ente-auth.git
```

The widget lands in the right-hand section of the bar. Move it wherever you
like with:

```sh
omarchy bar move enteauth.bar --section left
```

## Adding a code

**Add code** is the first row of the list. Click it, or walk to it with
`Ctrl-k` and press Enter. The screen freezes, you drag over the QR code, and
the Ente Auth app imports it — the codes live in the app's vault, and the CLI
reads them from there.

The QR code is decoded by Omarchy's own capture command, which puts the
result in the clipboard marked sensitive, because a QR code carries a secret.
The widget reads it back, hands it to the app and clears the clipboard.

If the app is not signed in, it says so and the code is not added.

## Settings

| Setting | What it does |
| --- | --- |
| `clearClipboardAfter` | How long a copied code stays in the clipboard, in seconds (30 by default, 0 keeps it). |
| `refreshSeconds` | How often the codes are refreshed while the panel is open (25s by default). |
| `cliPath` | Path to the `ente` binary, when it is not on your `PATH`. |

Settings live in `~/.config/omarchy/shell.json` under the widget's entry, and
can also be changed from the Omarchy settings panel.

## Keyboard

| Key | What it does |
| --- | --- |
| `Ctrl-j` / `Ctrl-k` | Move between accounts |
| `Up` / `Down` | Move between accounts |
| `Enter` | Copy the selected code |
| `Esc` | Close the panel |

Typing filters the accounts, so the search line takes the focus as soon as the
panel opens.

The widget also answers on the shell's socket, which is handy for a
keybinding:

```sh
omarchy-shell enteauth.bar add              # scan a QR code and import it
omarchy-shell enteauth.bar copy 0           # copy the first code
omarchy-shell enteauth.bar refresh          # sync again
```

## Security

- **The clipboard.** A copied code is marked sensitive, so Omarchy's clipboard
  history leaves it out, and it is cleared again after a while — but only when
  the clipboard still holds that code, never a copy of your own.
- **The process list.** The code is handed to `wl-copy` over its standard
  input, so it never appears in a command line that anything on the machine
  could read. The one exception is the import: the Ente Auth app takes the
  `otpauth://` link as an argument, which is how the app receives it, and the
  link is cleared from the clipboard right after.
- **The disk.** Nothing is written: no code, no secret, no cache file. The
  CLI keeps its own encrypted cache where it keeps it.
- **Untrusted text.** Account names come from a server. They are length
  limited, stripped of control characters and always rendered as plain text.

## Development

```sh
omarchy plugin validate ~/.config/omarchy/plugins/enteauth.bar
python3 tests/test_catalogs.py
```

The plugin reloads itself when a file under its folder changes. If a change
does not show up:

```sh
omarchy-shell shell rescanPlugins
```

The Ente CLI caches its codes locally, so a panel opened without a network
still shows the codes from the last sync, marked as offline.

## License

MIT
