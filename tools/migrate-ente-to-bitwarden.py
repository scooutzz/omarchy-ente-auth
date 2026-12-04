#!/usr/bin/env python3
"""Move the codes of an Ente Auth vault into Bitwarden.

    python3 tools/migrate-ente-to-bitwarden.py

The Ente CLI hands the codes over, the Bitwarden CLI takes them in. Both
vaults have to be open:

    export BW_SESSION=$(bw unlock --raw)

The Ente CLI is read on its own: `ente auth export --plaintext` hands over the
links without a password. Nothing is written to disk: the links live in this
process, and the codes go straight from one vault to the other.

Codes that are already in Bitwarden are left alone.
"""

import base64
import json
import os
import subprocess
import sys
import urllib.parse

ENTE = os.environ.get("ENTE_CLI", "ente")
BW = os.environ.get("BW_CLI", "bw")


def run(command, stdin=None, session=None):
    if session:
        command = command + ["--session", session]
    try:
        proc = subprocess.run(command, capture_output=True, text=True, input=stdin)
    except FileNotFoundError:
        raise SystemExit("%s was not found on PATH." % command[0])
    if proc.returncode != 0:
        message = (proc.stderr or proc.stdout or "").strip()
        raise SystemExit(message.splitlines()[-1] if message else "%s failed." % command[0])
    return proc.stdout


def ente_links():
    """The otpauth links of the Ente vault."""
    raw = run([ENTE, "auth", "export", "--plaintext", "--output", "-"])
    links = []
    for line in raw.splitlines():
        line = line.strip()
        if line.startswith("otpauth://"):
            links.append(line)
    return links


def parse_link(link):
    """The name, the account and the key of a link."""
    rest = link[len("otpauth://"):]
    question = rest.find("?")
    label = rest if question == -1 else rest[:question]
    query = "" if question == -1 else rest[question + 1:]

    slash = label.find("/")
    if slash != -1:
        label = label[slash + 1:]
    label = urllib.parse.unquote(label.replace("+", " "))

    params = {}
    for pair in query.split("&"):
        if "=" not in pair:
            continue
        key, _, value = pair.partition("=")
        params[urllib.parse.unquote(key).lower()] = urllib.parse.unquote(value.replace("+", " "))

    issuer = params.get("issuer", "")
    account = ""
    colon = label.find(":")
    if colon != -1:
        if not issuer:
            issuer = label[:colon]
        account = label[colon + 1:]
    else:
        account = label

    secret = params.get("secret", "").replace(" ", "").upper()
    if not secret:
        return None

    return {
        "name": issuer or account or "Authenticator",
        "username": account,
        "secret": secret,
    }


def bitwarden_items(session):
    """The logins that already carry a key."""
    raw = run([BW, "list", "items", "--raw"], session=session)
    items = json.loads(raw or "[]")
    known = {}
    for item in items:
        if not isinstance(item, dict):
            continue
        login = item.get("login") or {}
        if not login.get("totp"):
            continue
        known.setdefault((item.get("name") or "").lower(), set()).add((login.get("username") or "").lower())
    return known


def create_item(session, name, username, secret):
    template = json.loads(run([BW, "get", "template", "item"]) or "{}")
    template["type"] = 1
    template["name"] = name
    template["notes"] = None
    login = template.setdefault("login", {})
    login["username"] = username
    login["totp"] = secret
    login["uris"] = [{"uri": "otpauth://totp/%s" % name}]

    encoded = run([BW, "encode"], stdin=json.dumps(template)).strip()
    created = json.loads(run([BW, "create", "item", encoded], session=session) or "{}")
    return created.get("id", "")


def main():
    session = os.environ.get("BW_SESSION")
    if not session:
        raise SystemExit(
            "Bitwarden is locked.\n"
            "Unlock it and give the session to this script:\n\n"
            "    export BW_SESSION=$(bw unlock --raw)\n"
        )

    print("Reading the Ente vault...")
    links = ente_links()
    if not links:
        print("The Ente vault holds no codes.")
        return 0

    known = bitwarden_items(session)

    added = 0
    skipped = 0
    for link in links:
        parsed = parse_link(link)
        if not parsed:
            print("  skipped a link that is not a code")
            skipped += 1
            continue

        key = (parsed["name"].lower(), parsed["username"].lower())
        if key in known:
            print("  %s is already there" % parsed["name"])
            skipped += 1
            continue

        create_item(session, parsed["name"], parsed["username"], parsed["secret"])
        known.setdefault(key[0], set()).add(key[1])
        print("  added %s (%s)" % (parsed["name"], parsed["username"] or "no account"))
        added += 1

    print("\n%d code(s) added, %d skipped." % (added, skipped))
    return 0


if __name__ == "__main__":
    sys.exit(main())
