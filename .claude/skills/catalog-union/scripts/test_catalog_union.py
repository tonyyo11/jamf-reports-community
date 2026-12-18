"""Self-check for catalog_union.py. Run: python3 test_catalog_union.py"""

import json
import subprocess
import sys
import tempfile
import unittest
from pathlib import Path

SCRIPT = Path(__file__).with_name("catalog_union.py")


def entry(**langs):
    return {"localizations": {k: {"stringUnit": {"state": "translated", "value": v}}
                              for k, v in langs.items()}}


def cat(**strings):
    return {"sourceLanguage": "en", "strings": strings, "version": "1.0"}


def sync_strings_dump(d):
    # Verbatim from app/scripts/sync-strings.zsh.
    return json.dumps(d, ensure_ascii=False, indent=2, sort_keys=True, separators=(",", " : "))


class DriverTests(unittest.TestCase):
    def run_driver(self, base, ours, theirs, newline=False):
        with tempfile.TemporaryDirectory() as d:
            paths = []
            for name, data in (("base", base), ("ours", ours), ("theirs", theirs)):
                p = Path(d, name)
                p.write_text(sync_strings_dump(data) + ("\n" if newline else ""), encoding="utf8")
                paths.append(str(p))
            r = subprocess.run([sys.executable, "-I", str(SCRIPT), "--driver", *paths],
                               capture_output=True, text=True)
            return r, Path(paths[1]).read_text(encoding="utf8")

    def test_both_add_different_keys(self):
        base = cat(a=entry(en="A"))
        r, out = self.run_driver(base, cat(a=entry(en="A"), b=entry(en="B")),
                                 cat(a=entry(en="A"), c=entry(en="C")))
        self.assertEqual(r.returncode, 0, r.stderr)
        self.assertEqual(out, sync_strings_dump(cat(a=entry(en="A"), b=entry(en="B"),
                                                    c=entry(en="C"))))

    def test_language_added_while_other_language_edited(self):
        base = cat(a=entry(en="A", fr="a"))
        ours = cat(a=entry(en="A", fr="a", de="d"))
        theirs = cat(a=entry(en="A", fr="a2"))
        r, out = self.run_driver(base, ours, theirs)
        self.assertEqual(r.returncode, 0, r.stderr)
        self.assertEqual(json.loads(out)["strings"]["a"], entry(en="A", fr="a2", de="d"))

    def test_delete_vs_unchanged(self):
        base = cat(a=entry(en="A"), b=entry(en="B"))
        r, out = self.run_driver(base, cat(a=entry(en="A")), base)
        self.assertEqual(r.returncode, 0, r.stderr)
        self.assertEqual(json.loads(out)["strings"], cat(a=entry(en="A"))["strings"])

    def test_same_change_both_sides(self):
        base = cat(a=entry(en="A", fr="a"))
        side = cat(a=entry(en="A", fr="b"))
        r, out = self.run_driver(base, side, side)
        self.assertEqual(r.returncode, 0, r.stderr)
        self.assertEqual(out, sync_strings_dump(side))

    def test_real_conflict_exits_1_and_names_key_and_language(self):
        base = cat(a=entry(en="A", fr="a"))
        r, out = self.run_driver(base, cat(a=entry(en="A", fr="x")),
                                 cat(a=entry(en="A", fr="y")))
        self.assertEqual(r.returncode, 1)
        self.assertIn("strings > a > localizations > fr", r.stderr)
        self.assertEqual(out, sync_strings_dump(cat(a=entry(en="A", fr="x"))))  # ours untouched

    def test_delete_vs_change_conflicts(self):
        base = cat(a=entry(en="A"))
        r, _ = self.run_driver(base, cat(), cat(a=entry(en="A2")))
        self.assertEqual(r.returncode, 1)

    def test_top_level_field_three_way(self):
        base = cat()
        theirs = {**cat(), "version": "1.1"}
        r, out = self.run_driver(base, base, theirs)
        self.assertEqual(r.returncode, 0, r.stderr)
        self.assertEqual(json.loads(out)["version"], "1.1")

    def test_trailing_newline_follows_base(self):
        base = cat(a=entry(en="A"))
        r, out = self.run_driver(base, cat(a=entry(en="A"), b=entry(en="B")), base, newline=True)
        self.assertEqual(r.returncode, 0, r.stderr)
        self.assertTrue(out.endswith("\n") and not out.endswith("\n\n"))


class CheckTests(unittest.TestCase):
    def check(self, text):
        with tempfile.TemporaryDirectory() as d:
            p = Path(d, "c.xcstrings")
            p.write_text(text, encoding="utf8")
            return subprocess.run([sys.executable, "-I", str(SCRIPT), "--check", str(p)],
                                  capture_output=True, text=True).returncode

    def test_clean(self):
        self.assertEqual(self.check(sync_strings_dump(cat(a=entry(en="A")))), 0)

    def test_unsorted(self):
        self.assertEqual(self.check('{"strings": {}, "sourceLanguage": "en", "version": "1.0"}'), 1)

    def test_marker_and_bad_json(self):
        self.assertNotEqual(self.check("<<<<<<< HEAD\n{}\n=======\n{}\n>>>>>>> x\n"), 0)
        self.assertNotEqual(self.check("{"), 0)


if __name__ == "__main__":
    unittest.main()
