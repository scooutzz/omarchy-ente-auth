#!/usr/bin/env python3
"""Bitwarden helper for the Omarchy bar widget.

One JSON object per line goes in on stdin, one JSON object per line comes out
on stdout. The vault session key lives in this process and nowhere else: it
is never written to a file and never handed back to the widget.

The codes are computed here, from the keys the vault holds, so refreshing
them costs nothing. The widget only ever sees a code and the seconds it has
left.

Commands:
    {"cmd": "status"}
    {"cmd": "unlock", "password": "..."}
    {"cmd": "list"}
    {"cmd": "add", "name": "...", "username": "...", "secret": "...", "notes": "..."}
    {"cmd": "edit", "id": "...", "name": "...", "username": "...", "secret": "...", "notes": "..."}
    {"cmd": "delete", "id": "..."}
    {"cmd": "lock"}
"""

import base64
import hashlib
import hmac
import json
import math
import os
import struct
import subprocess
import sys
import time

# The CLI to talk to. The name on PATH by default.
BW = os.environ.get("BW_CLI", "bw")

# The TOTP parameters Bitwarden itself uses for a stored key.
DIGITS = 6
PERIOD = 30
ALGORITHM = "sha1"

# Bitwarden's item type 1 is a login item.
LOGIN_ITEM = 1

MAX_NAME = 200
MAX_USERNAME = 200
MAX_NOTES = 5000
MAX_SECRET = 128


class HelperError(Exception):
    """A failure the widget can show."""


def run_bw(args, session=None, env=None, stdin=None):
    """Runs the Bitwarden CLI and returns its standard output."""
    command = [BW] + list(args)
    if session:
        command += ["--session", session]

    environment = dict(os.environ)
    if env:
        environment.update(env)

    try:
        proc = subprocess.run(
            command,
            capture_output=True,
            text=True,
            env=environment,
            input=stdin,
        )
    except FileNotFoundError:
        raise HelperError("The Bitwarden CLI (bw) was not found on PATH.")

    if proc.returncode != 0:
        message = (proc.stderr or proc.stdout or "").strip()
        raise HelperError(_first_line(message) or "bw exited with status %d" % proc.returncode)

    return proc.stdout


def _first_line(text):
    for line in text.splitlines():
        if line.strip():
            return line.strip()
    return ""


# ---- one time passwords ---------------------------------------------------


def decode_secret(secret):
    """Turns a base32 key into its bytes."""
    key = (secret or "").strip().upper().replace(" ", "")
    if not key:
        raise HelperError("The secret is empty.")
    padded = key + "=" * (-len(key) % 8)
    try:
        return base64.b32decode(padded)
    except Exception:
        raise HelperError("The secret is not a base32 key.")


def totp(secret, timestamp=None, digits=DIGITS, period=PERIOD, algorithm=ALGORITHM):
    """The code a key holds right now, and the time it has left."""
    now = time.time() if timestamp is None else timestamp
    secret_bytes = decode_secret(secret)
    counter = int(now // period)
    digest = hmac.new(secret_bytes, struct.pack(">Q", counter), getattr(hashlib, algorithm)).digest()
    offset = digest[-1] & 0x0F
    code = struct.unpack(">I", digest[offset:offset + 4])[0] & 0x7FFFFFFF
    value = str(code % (10 ** digits)).zfill(digits)
    return value, seconds_left(period=period, timestamp=now)


def seconds_left(period=PERIOD, timestamp=None):
    """The seconds before the code changes."""
    now = time.time() if timestamp is None else timestamp
    # Rounded up: a code that is about to change still has a second left.
    return int(math.ceil(period - (now % period)))


# ---- the vault ------------------------------------------------------------


def session_status(session):
    """Where the vault stands: unlocked, locked, or not logged in at all."""
    if session:
        return "unlocked"

    try:
        raw = run_bw(["status", "--raw"])
    except HelperError as error:
        message = str(error)
        if "not found" in message.lower() or "enoent" in message.lower():
            return "no-cli"
        raise

    data = json.loads(raw or "{}")
    state = str(data.get("status") or "").lower()
    if state == "unlocked":
        return "unlocked"
    if state == "unauthenticated":
        return "logged-out"
    return "locked"


def vault_email():
    try:
        raw = run_bw(["status", "--raw"])
        return json.loads(raw or "{}").get("userEmail") or ""
    except Exception:
        return ""


def list_accounts(session):
    """Every login item that carries a key, with the code it holds."""
    raw = run_bw(["list", "items", "--raw"], session=session)
    try:
        items = json.loads(raw or "[]")
    except ValueError:
        raise HelperError("The vault answered with something that is not a list.")

    now = time.time()
    accounts = []
    for item in items:
        if not isinstance(item, dict) or item.get("type") != LOGIN_ITEM:
            continue
        login = item.get("login") or {}
        secret = login.get("totp")
        if not secret:
            continue
        try:
            code, expires_in = totp(secret, timestamp=now)
        except HelperError:
            continue
        accounts.append({
            "id": str(item.get("id") or ""),
            "name": str(item.get("name") or ""),
            "username": str(login.get("username") or ""),
            "code": code,
            "expiresIn": expires_in,
        })
    return accounts


def unlock(password):
    """Unlocks the vault and returns the session key."""
    if not password:
        raise HelperError("The password is empty.")

    raw = run_bw(
        ["unlock", "--raw", "--passwordenv", "BW_PASSWORD"],
        env={"BW_PASSWORD": password},
    )
    key = raw.strip().splitlines()[-1].strip() if raw.strip() else ""
    if not key:
        raise HelperError("The vault did not unlock.")
    return key


def create_item(session, name, username, secret, notes):
    """Creates a login item that carries a key."""
    template = json.loads(run_bw(["get", "template", "item"]) or "{}")
    template["type"] = LOGIN_ITEM
    template["name"] = (name or "")[:MAX_NAME]
    template["notes"] = (notes or None) or None
    login = template.setdefault("login", {})
    login["username"] = (username or "")[:MAX_USERNAME]
    login["totp"] = (secret or "").strip().upper()[:MAX_SECRET]
    login["uris"] = [{"uri": "otpauth://totp/%s" % template["name"]}] if template["name"] else []

    encoded = run_bw(["encode"], stdin=json.dumps(template)).strip()
    created = json.loads(run_bw(["create", "item", encoded], session=session) or "{}")
    return str(created.get("id") or "")


def edit_item(session, item_id, name, username, secret, notes):
    """Changes an item. A missing field is left as it was."""
    if not item_id:
        raise HelperError("No item to edit.")

    item = json.loads(run_bw(["get", "item", item_id, "--raw"], session=session) or "{}")
    if name is not None:
        item["name"] = name[:MAX_NAME]
    if notes is not None:
        item["notes"] = notes[:MAX_NOTES] or None
    login = item.setdefault("login", {})
    if username is not None:
        login["username"] = username[:MAX_USERNAME]
    if secret:
        login["totp"] = secret.strip().upper()[:MAX_SECRET]

    encoded = run_bw(["encode"], stdin=json.dumps(item)).strip()
    run_bw(["edit", "item", item_id, encoded], session=session)


def delete_item(session, item_id):
    """Sends an item to the trash, where it stays for thirty days."""
    if not item_id:
        raise HelperError("No item to delete.")
    run_bw(["delete", "item", item_id], session=session)


# ---- the loop -------------------------------------------------------------


def dispatch(session, request):
    command = str(request.get("cmd") or "")

    if command == "status":
        state = session_status(session.get("key"))
        return {"ok": True, "status": state, "email": vault_email()}

    if command == "unlock":
        session["key"] = unlock(str(request.get("password") or ""))
        return {"ok": True, "status": "unlocked"}

    if command == "list":
        if not session.get("key"):
            return {"ok": False, "status": "locked", "error": "The vault is locked."}
        return {"ok": True, "status": "unlocked", "accounts": list_accounts(session["key"])}

    if command == "add":
        if not session.get("key"):
            return {"ok": False, "status": "locked", "error": "The vault is locked."}
        item_id = create_item(
            session["key"],
            str(request.get("name") or ""),
            str(request.get("username") or ""),
            str(request.get("secret") or ""),
            str(request.get("notes") or ""),
        )
        return {"ok": True, "status": "unlocked", "id": item_id}

    if command == "edit":
        if not session.get("key"):
            return {"ok": False, "status": "locked", "error": "The vault is locked."}
        edit_item(
            session["key"],
            str(request.get("id") or ""),
            request.get("name"),
            request.get("username"),
            str(request.get("secret") or ""),
            request.get("notes"),
        )
        return {"ok": True, "status": "unlocked"}

    if command == "delete":
        if not session.get("key"):
            return {"ok": False, "status": "locked", "error": "The vault is locked."}
        delete_item(session["key"], str(request.get("id") or ""))
        return {"ok": True, "status": "unlocked"}

    if command == "lock":
        session["key"] = None
        return {"ok": True, "status": "locked"}

    if command == "ping":
        return {"ok": True, "status": "alive"}

    return {"ok": False, "error": "Unknown command: %s" % command}


def main():
    # A session the environment already carries is used as it is.
    session = {"key": os.environ.get("BW_SESSION") or None}

    for line in sys.stdin:
        line = line.strip()
        if not line:
            continue

        try:
            request = json.loads(line)
        except ValueError:
            answer = {"ok": False, "error": "The request was not understood."}
            print(json.dumps(answer), flush=True)
            continue

        try:
            answer = dispatch(session, request)
        except HelperError as error:
            answer = {"ok": False, "error": str(error)}
        except Exception as error:  # noqa: BLE001 - the widget needs an answer, not a crash
            answer = {"ok": False, "error": str(error)}

        print(json.dumps(answer), flush=True)


if __name__ == "__main__":
    main()
