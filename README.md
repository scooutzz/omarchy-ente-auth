# Bitwarden for Omarchy

Your [Bitwarden](https://bitwarden.com) two-factor codes in the Omarchy bar.

The bar carries a single key icon. Click it and a panel opens with every
login that carries a key, the code it holds right now, and the seconds left
before that code changes. Click a code — or press Enter — and it is copied.

## How it gets the codes

The plugin talks to the official [Bitwarden CLI](https://bitwarden.com/help/cli/).
The CLI holds the vault key and computes the codes; a small helper process
wraps it and hands the widget nothing but a code and the seconds it has left.

```
bw list items                # the logins that carry a key
bw get totp <id>             # the code of one login
bw create item               # a new login with a key
bw edit item <id>            # a change
bw delete item <id>          # to the trash, where it stays thirty days
```

The codes are computed from the keys the vault holds, so refreshing them
costs nothing: the countdown and the changeover are instant.

## Requirements

The Bitwarden CLI, on your `PATH`:

```sh
npm install -g @bitwarden/cli
```

The panel offers this too: it opens a floating terminal that installs it.

A signed-in session:

```sh
bw login          # once, if the CLI does not know your account yet
```

## Install

```sh
omarchy plugin add git@github.com:scooutzz/omarchy-bitwarden-auth.git
```

The widget lands in the right-hand section of the bar. Move it wherever you
like with:

```sh
omarchy bar move bitwarden.bar --section left
```

## Using it

The panel opens on the list. The vault is unlocked from the panel itself: the
**MASTER PASSWORD** field asks for it, hands it to the CLI over its standard
input, and forgets it. The session key stays in the helper process and never
touches the disk.

Unlocking in the panel invalidates the session of any other Bitwarden CLI
you have open, so unlock in one place or the other.

| Key | What it does |
| --- | --- |
| `Ctrl-j` / `Ctrl-k` | Move between logins |
| `Up` / `Down` | Move between logins |
| `Enter` | Copy the selected code |
| `Ctrl-n` | Open the form that adds a code |
| `Ctrl-e` | Edit the selected login |
| `Ctrl-x` | Delete the selected login |
| `Esc` | Close the panel (in the form: go back to the list) |

Typing filters the logins: the first character opens the search line and
goes in.

### Adding a code

**Add code** is the first row of the list, and `Ctrl-n` opens the same form.
The form carries the fields Bitwarden keeps: the name, the account, the key
and the notes.

The QR button in the corner scans a QR code on the screen: the screen freezes,
you drag over the code, and the form fills itself in. What it reads can be
corrected before the code is added.

The QR is decoded by the same steps Omarchy's own capture command uses, but
the result comes to the widget instead of going through the clipboard: a QR
code carries a secret, and a link left in the clipboard is a secret left
behind.

### Editing and deleting

`Ctrl-e` opens the form with the login in it; the key stays in the vault, so
the field is empty unless a new one is typed in. `Ctrl-x` asks before it
sends the login to the trash, where it stays for thirty days.

## Settings

| Setting | What it does |
| --- | --- |
| `clearClipboardAfter` | How long a copied code stays in the clipboard, in seconds (30 by default, 0 keeps it). |

Settings live in `~/.config/omarchy/shell.json` under the widget's entry, and
can also be changed from the Omarchy settings panel.

## Security

- **The clipboard.** A copied code is marked sensitive, so Omarchy's clipboard
  history leaves it out, and it is cleared again after a while — but only when
  the clipboard still holds that code, never a copy of your own.
- **The process list.** The code is handed to `wl-copy` over its standard
  input, so it never appears in a command line that anything on the machine
  could read. The master password goes to the CLI over its standard input
  too.
- **The disk.** Nothing is written: no code, no key, no session. The keys
  live in the helper process and in the vault.
- **Untrusted text.** Login names come from a server. They are length limited,
  stripped of control characters and always rendered as plain text.

## Coming from Ente Auth

The codes of an Ente Auth vault can be moved over in one go:

```sh
export BW_SESSION=$(bw unlock --raw)
python3 tools/migrate-ente-to-bitwarden.py
```

Codes that are already in Bitwarden are left alone.

## Development

```sh
omarchy plugin validate ~/.config/omarchy/plugins/bitwarden.bar
python3 tests/test_catalogs.py
python3 tests/test_helper.py
node tests/test_model.js
```

The plugin reloads itself when a file under its folder changes. If a change
does not show up:

```sh
omarchy-shell shell rescanPlugins
```

## License

MIT
