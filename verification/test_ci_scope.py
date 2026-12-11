import importlib.util
from pathlib import Path
import subprocess
import tempfile
import unittest

spec = importlib.util.spec_from_file_location(
    "scope", Path(__file__).resolve().parents[1] / "scripts/ci/scope.py"
)
scope = importlib.util.module_from_spec(spec)
spec.loader.exec_module(scope)


class ScopeTests(unittest.TestCase):
    def test_docs_with_spaces_and_newlines(self):
        self.assertTrue(scope.docs_only(b"README.md\0docs/first draft\nnotes.md\0"))

    def test_changes_that_need_checks(self):
        for paths in (
            b"",
            b"docs/look safe.md\0Storage/PageStore.swift\0",
            b"docs/config.yml\0",
            b".github/workflows/portable.yml\0",
            b"verification/README.md\0",
        ):
            with self.subTest(paths=paths):
                self.assertFalse(scope.docs_only(paths))

    def test_rename_to_docs_still_sees_removed_source(self):
        with tempfile.TemporaryDirectory() as checkout:
            def git(*args):
                return subprocess.check_output(["git", "-C", checkout, *args])

            git("init", "-q")
            source = Path(checkout, "app.ts")
            source.write_text("// synthetic\n")
            git("add", "app.ts")
            git("-c", "user.name=Test", "-c", "user.email=test@example.invalid",
                "commit", "-qm", "fixture")
            docs = Path(checkout, "docs")
            docs.mkdir()
            git("mv", "app.ts", "docs/example.md")
            paths = git("diff", "--cached", "--no-renames", "--name-only", "-z")
            self.assertFalse(scope.docs_only(paths))


if __name__ == "__main__":
    unittest.main()
