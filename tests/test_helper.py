#!/usr/bin/env python3
"""Unit tests for the Bitwarden helper.

    python3 tests/test_helper.py

The vault is never touched: the CLI is stubbed out, so these run anywhere.
"""

import base64
import os
import sys
import unittest

sys.path.insert(0, os.path.join(os.path.dirname(os.path.abspath(__file__)), "..", "Helper"))

import bw_helper  # noqa: E402


RFC_SECRET = "12345678901234567890"
RFC_KEY = base64.b32encode(RFC_SECRET.encode()).decode()


class TotpTest(unittest.TestCase):
    """The vectors of RFC 6238, with SHA-1 and eight digits."""

    def test_rfc6238_vectors(self):
        vectors = [
            (59, "94287082"),
            (1111111109, "07081804"),
            (1111111111, "14050471"),
            (1234567890, "89005924"),
            (2000000000, "69279037"),
            (20000000000, "65353130"),
        ]
        for timestamp, expected in vectors:
            code, _ = bw_helper.totp(RFC_KEY, timestamp=timestamp, digits=8)
            self.assertEqual(code, expected, "at %d" % timestamp)

    def test_six_digits_keep_the_zeroes(self):
        code, _ = bw_helper.totp(RFC_KEY, timestamp=59, digits=6)
        self.assertEqual(code, "287082")
        self.assertEqual(len(code), 6)

    def test_the_code_changes_with_the_period(self):
        first, _ = bw_helper.totp(RFC_KEY, timestamp=59, digits=8)
        second, _ = bw_helper.totp(RFC_KEY, timestamp=90, digits=8)
        self.assertNotEqual(first, second)

    def test_the_same_moment_gives_the_same_code(self):
        first, _ = bw_helper.totp(RFC_KEY, timestamp=1234, digits=8)
        second, _ = bw_helper.totp(RFC_KEY, timestamp=1234, digits=8)
        self.assertEqual(first, second)


class SecretTest(unittest.TestCase):
    def test_a_lower_case_key_with_spaces_is_read(self):
        self.assertEqual(bw_helper.decode_secret("jbsw y3dp ehpk 3pxp"), b"Hello!\xde\xad\xbe\xef")

    def test_an_empty_key_is_refused(self):
        with self.assertRaises(bw_helper.HelperError):
            bw_helper.decode_secret("")

    def test_a_key_that_is_not_base32_is_refused(self):
        with self.assertRaises(bw_helper.HelperError):
            bw_helper.decode_secret("not base32!")


class TimeLeftTest(unittest.TestCase):
    def test_a_fresh_code_has_the_whole_period(self):
        self.assertEqual(bw_helper.seconds_left(timestamp=0), 30)

    def test_the_last_second(self):
        self.assertEqual(bw_helper.seconds_left(timestamp=29), 1)

    def test_the_next_period_starts_over(self):
        self.assertEqual(bw_helper.seconds_left(timestamp=30), 30)


class ListTest(unittest.TestCase):
    """The accounts the helper hands over."""

    def setUp(self):
        self.saved = bw_helper.run_bw
        bw_helper.run_bw = self.fake_bw

    def tearDown(self):
        bw_helper.run_bw = self.saved

    def fake_bw(self, args, session=None, env=None, stdin=None):
        if args[:2] == ["list", "items"]:
            return """[
                {"id": "one", "type": 1, "name": "GitHub",
                 "login": {"username": "alice", "totp": "%s", "password": "hunter2"}},
                {"id": "two", "type": 1, "name": "No key",
                 "login": {"username": "bob"}},
                {"id": "three", "type": 2, "name": "A note"}
            ]""" % RFC_KEY
        raise AssertionError("unexpected command: %s" % args)

    def test_only_the_logins_with_a_key_are_listed(self):
        accounts = bw_helper.list_accounts("session")
        self.assertEqual(len(accounts), 1)
        self.assertEqual(accounts[0]["id"], "one")
        self.assertEqual(accounts[0]["name"], "GitHub")
        self.assertEqual(accounts[0]["username"], "alice")

    def test_the_code_is_computed_and_the_key_is_not_handed_over(self):
        accounts = bw_helper.list_accounts("session")
        self.assertEqual(len(accounts[0]["code"]), 6)
        self.assertTrue(accounts[0]["code"].isdigit())
        self.assertNotIn("totp", accounts[0])
        self.assertNotIn("secret", accounts[0])
        self.assertNotIn("password", accounts[0])

    def test_the_seconds_left_are_answered(self):
        accounts = bw_helper.list_accounts("session")
        self.assertGreaterEqual(accounts[0]["expiresIn"], 1)
        self.assertLessEqual(accounts[0]["expiresIn"], 30)


class DispatchTest(unittest.TestCase):
    def setUp(self):
        self.saved = bw_helper.run_bw
        self.calls = []
        bw_helper.run_bw = self.fake_bw

    def tearDown(self):
        bw_helper.run_bw = self.saved

    def fake_bw(self, args, session=None, env=None, stdin=None):
        self.calls.append((args, session, env, stdin))
        if args[:2] == ["status", "--raw"]:
            return '{"status": "locked", "userEmail": "alice@example.com"}'
        if args[:3] == ["unlock", "--raw", "--passwordenv"]:
            return "the-session-key"
        if args[:2] == ["get", "template"]:
            return '{"type": 1, "name": "", "notes": null, "login": {"username": "", "totp": "", "uris": []}}'
        if args[:2] == ["get", "item"]:
            return '{"id": "one", "type": 1, "name": "GitHub", "login": {"username": "alice", "totp": "%s"}}' % RFC_KEY
        if args[:1] == ["encode"]:
            return "encoded"
        if args[:2] == ["create", "item"]:
            return '{"id": "new-item"}'
        return "{}"

    def test_the_status_is_read(self):
        answer = bw_helper.dispatch({}, {"cmd": "status"})
        self.assertTrue(answer["ok"])
        self.assertEqual(answer["status"], "locked")
        self.assertEqual(answer["email"], "alice@example.com")

    def test_unlocking_keeps_the_key(self):
        session = {}
        answer = bw_helper.dispatch(session, {"cmd": "unlock", "password": "hunter2"})
        self.assertTrue(answer["ok"])
        self.assertEqual(session["key"], "the-session-key")
        # The password goes in the environment of the call, never in its
        # arguments.
        args, _, env, _ = self.calls[-1]
        self.assertNotIn("hunter2", " ".join(args))
        self.assertEqual(env["BW_PASSWORD"], "hunter2")

    def test_adding_an_item_uses_the_template(self):
        session = {"key": "the-session-key"}
        answer = bw_helper.dispatch(session, {"cmd": "add", "name": "GitHub", "username": "alice", "secret": RFC_KEY})
        self.assertTrue(answer["ok"])
        self.assertEqual(answer["id"], "new-item")

        encoded = [call for call in self.calls if call[0][:1] == ["encode"]][0]
        self.assertIn(RFC_KEY, encoded[3])
        self.assertIn("GitHub", encoded[3])

    def test_editing_keeps_the_key_when_no_new_one_is_given(self):
        session = {"key": "the-session-key"}
        answer = bw_helper.dispatch(session, {"cmd": "edit", "id": "one", "name": "GitHub 2"})
        self.assertTrue(answer["ok"])

        encoded = [call for call in self.calls if call[0][:1] == ["encode"]][0]
        self.assertIn("GitHub 2", encoded[3])
        self.assertIn(RFC_KEY, encoded[3])

    def test_a_command_without_a_session_is_refused(self):
        answer = bw_helper.dispatch({}, {"cmd": "list"})
        self.assertFalse(answer["ok"])
        self.assertEqual(answer["status"], "locked")

    def test_an_unknown_command_is_refused(self):
        answer = bw_helper.dispatch({}, {"cmd": "nonsense"})
        self.assertFalse(answer["ok"])
        self.assertIn("nonsense", answer["error"])


if __name__ == "__main__":
    unittest.main(verbosity=2)
