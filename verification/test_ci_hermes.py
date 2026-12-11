import os
from pathlib import Path
import subprocess
import tempfile
import unittest

SCRIPT = Path(__file__).resolve().parents[1] / "scripts/ci/install-hermes.sh"


class HermesRetryTests(unittest.TestCase):
    def run_installer(self, first, second=""):
        with tempfile.TemporaryDirectory() as directory:
            root = Path(directory)
            cargo = root / "cargo"
            cargo.write_text(
                "#!/bin/bash\n"
                "printf '%s\\n' \"$*\" >> calls\n"
                "message=$FIRST\n"
                "if [[ $(wc -l < calls) -gt 1 ]]; then message=$SECOND; fi\n"
                "[[ -z $message ]] && exit 0\n"
                "printf '%s\\n' \"$message\" >&2\n"
                "exit 17\n"
            )
            sleep = root / "sleep"
            sleep.write_text("#!/bin/bash\ntest \"$*\" = 5\n")
            for stub in (cargo, sleep):
                stub.chmod(0o755)
            result = subprocess.run(
                ["bash", str(SCRIPT)],
                env={
                    **os.environ, "EXACT_ROOT": directory,
                    "PATH": f"{directory}:{os.environ['PATH']}",
                    "FIRST": first, "SECOND": second,
                },
                capture_output=True,
                text=True,
                timeout=10,
            )
            calls = (root / "calls").read_text().splitlines()
            for call in calls:
                self.assertIn("run --locked", call)
                self.assertTrue(call.endswith("--target aarch64-apple-ios-sim"))
            return result.returncode, len(calls)

    def test_transient_response_retries_once(self):
        transient = "cannot download pinned Hermes bundle https://example.invalid: http status: 503"
        self.assertEqual(self.run_installer(transient), (0, 2))
        self.assertEqual(self.run_installer(transient, transient), (17, 2))

    def test_404_and_hash_mismatch_fail_immediately(self):
        for message in (
            "cannot download pinned Hermes bundle https://example.invalid: http status: 404",
            "SHA-256 mismatch for pinned Hermes bundle",
        ):
            with self.subTest(message=message):
                self.assertEqual(self.run_installer(message), (17, 1))


if __name__ == "__main__":
    unittest.main()
