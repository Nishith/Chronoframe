#!/usr/bin/env python3
"""Tests for the baseline mode of check_german_localization.py.

Each test runs a copy of the script in a throwaway Git repository with two tiny catalogs.
"""
import json
import shutil
import subprocess
import sys
import tempfile
import unittest
from pathlib import Path

SCRIPT = Path(__file__).resolve().parent / "check_german_localization.py"
APP = "ui/Sources/ChronoframeApp/Resources/Localizable.xcstrings"
CORE = "ui/Sources/ChronoframeAppCore/Resources/LocalizableCore.xcstrings"


def entry(english, german):
    unit = lambda value: {"stringUnit": {"state": "translated", "value": value}}
    return {"localizations": {"en": unit(english), "de": unit(german)}}


@unittest.skipUnless(shutil.which("xcrun"), "needs Xcode's xcstringstool")
class BaselineAllowanceTests(unittest.TestCase):
    def setUp(self):
        directory = tempfile.TemporaryDirectory()
        self.addCleanup(directory.cleanup)
        self.root = Path(directory.name)
        (self.root / "script").mkdir()
        shutil.copy(SCRIPT, self.root / "script")
        self.app = {"Undo": entry("Revert", "Widerrufen"), "Copy": entry("Copy", "Kopieren")}
        self.core = {"Done": entry("Done", "Fertig")}
        self.write()
        for command in (["init", "-q"], ["add", "ui"],
                        ["-c", "user.name=t", "-c", "user.email=t@example.invalid",
                         "-c", "commit.gpgsign=false", "commit", "-qm", "baseline"]):
            subprocess.run(["git", "-C", str(self.root), *command], check=True)

    def write(self):
        for path, strings in ((APP, self.app), (CORE, self.core)):
            file = self.root / path
            file.parent.mkdir(parents=True, exist_ok=True)
            file.write_text(json.dumps({"sourceLanguage": "en", "strings": strings, "version": "1.0"}))

    def check(self, *arguments, baseline=True):
        command = [sys.executable, str(self.root / "script" / SCRIPT.name)]
        if baseline:
            command += ["--baseline-ref", "HEAD"]
        return subprocess.run(command + list(arguments), capture_output=True, text=True, cwd=self.root)

    def change_english(self, key, value):
        self.app[key]["localizations"]["en"]["stringUnit"]["value"] = value
        self.write()

    def test_unchanged_catalogs_pass(self):
        result = self.check()
        self.assertEqual(result.returncode, 0, result.stderr)

    def test_unlisted_change_fails(self):
        self.change_english("Undo", "Undo")
        self.change_english("Copy", "Duplicate")
        result = self.check("--allow-source-change", "Undo")
        self.assertNotEqual(result.returncode, 0)
        self.assertIn("('Changed original metadata or another language', 'Copy')", result.stderr)

    def test_listed_change_passes_and_is_reported(self):
        self.change_english("Undo", "Undo")
        result = self.check("--allow-source-change", "Undo")
        self.assertEqual(result.returncode, 0, result.stderr)
        self.assertIn("app: accepted allowed source change", result.stdout)
        self.assertIn("'Undo'", result.stdout)

    def test_keys_can_come_from_a_file(self):
        self.change_english("Undo", "Undo")
        self.change_english("Copy", "Duplicate")
        (self.root / "allowed.txt").write_text("Undo\n\nCopy\n")
        result = self.check("--allow-source-change-file", "allowed.txt")
        self.assertEqual(result.returncode, 0, result.stderr)

    def test_listed_key_that_did_not_change_fails(self):
        result = self.check("--allow-source-change", "Undo")
        self.assertNotEqual(result.returncode, 0)
        self.assertIn("Allowed keys with no source change", result.stderr)

    def test_german_only_change_does_not_use_up_an_allowance(self):
        self.app["Undo"]["localizations"]["de"]["stringUnit"]["value"] = "Zurücknehmen"
        self.write()
        result = self.check("--allow-source-change", "Undo")
        self.assertNotEqual(result.returncode, 0)
        self.assertIn("Allowed keys with no source change", result.stderr)

    def test_removed_key_fails_even_when_listed(self):
        del self.app["Undo"]
        self.write()
        result = self.check("--allow-source-change", "Undo")
        self.assertNotEqual(result.returncode, 0)
        self.assertIn("Removed keys", result.stderr)

    def test_allowance_without_a_baseline_is_refused(self):
        result = self.check("--allow-source-change", "Undo", baseline=False)
        self.assertEqual(result.returncode, 2)
        self.assertIn("needs --baseline-ref", result.stderr)


if __name__ == "__main__":
    unittest.main()
