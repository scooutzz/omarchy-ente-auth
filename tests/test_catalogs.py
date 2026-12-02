#!/usr/bin/env python3
"""Checks the plugin's own files: the translation catalogs and the manifest.

Run it from the plugin folder:

    python3 tests/test_catalogs.py
"""

import json
import os
import sys

ROOT = os.path.dirname(os.path.dirname(os.path.abspath(__file__)))
I18N = os.path.join(ROOT, "i18n")

failures = []


def check(condition, message):
    if not condition:
        failures.append(message)


def load(path):
    with open(path, "r", encoding="utf-8") as handle:
        return json.load(handle)


def main():
    english_path = os.path.join(I18N, "en.json")
    check(os.path.isfile(english_path), "i18n/en.json is missing")

    if not os.path.isfile(english_path):
        return report()

    english = load(english_path)

    # Every catalog ships the same keys, so a language never falls back to
    # English for a string that only one of them has.
    for name in sorted(os.listdir(I18N)):
        if not name.endswith(".json"):
            continue
        catalog = load(os.path.join(I18N, name))
        missing = sorted(set(english) - set(catalog))
        extra = sorted(set(catalog) - set(english))
        check(not missing, "%s is missing: %s" % (name, ", ".join(missing)))
        check(not extra, "%s has unknown keys: %s" % (name, ", ".join(extra)))

        for key, value in catalog.items():
            if isinstance(value, dict):
                # A plural entry needs at least "one" and "other".
                for form in ("one", "other"):
                    check(
                        form in value,
                        "%s: plural %r is missing the %r form" % (name, key, form),
                    )
                for form, text in value.items():
                    check(
                        isinstance(text, str) and text != "",
                        "%s: plural %r/%r is empty" % (name, key, form),
                    )
            else:
                check(
                    isinstance(value, str) and value != "",
                    "%s: %r is empty or not a string" % (name, key),
                )

    # The manifest has to survive the shell's own validator.
    manifest_path = os.path.join(ROOT, "manifest.json")
    check(os.path.isfile(manifest_path), "manifest.json is missing")
    if os.path.isfile(manifest_path):
        manifest = load(manifest_path)
        check(manifest.get("schemaVersion") == 1, "manifest schemaVersion must be 1")
        check(manifest.get("id", "").startswith("omarchy.") is False,
              "the manifest id must not use the reserved omarchy.* namespace")
        entry = manifest.get("entryPoints", {}).get("barWidget", "")
        check(
            os.path.isfile(os.path.join(ROOT, entry)),
            "the bar widget entry point %r does not exist" % entry,
        )

    return report()


def report():
    if failures:
        for failure in failures:
            print("FAIL: %s" % failure)
        return 1
    print("OK: catalogs and manifest look right")
    return 0


if __name__ == "__main__":
    sys.exit(main())
