"""Synthetic preflight controls. Apple tools are replaced with fixtures."""
import datetime as dt
import hashlib
import importlib.util
import plistlib
import struct
import subprocess
import sys
import unittest
import zipfile
from pathlib import Path
from types import SimpleNamespace
from unittest.mock import patch

import test_device_ipa as fixtures

SCRIPT = Path(__file__).resolve().parents[1] / "scripts/check-signed-ipa.py"
spec = importlib.util.spec_from_file_location("signed", SCRIPT)
gate = importlib.util.module_from_spec(spec)
spec.loader.exec_module(gate)
TEAM = "TESTONLY01"
PROFILE = b"synthetic profile"


def binary(kind, signature, body=b"code"):
    prefix = fixtures.header(kind)
    prefix = prefix[:16] + struct.pack("<II", 3, 112) + prefix[24:]
    link = struct.pack("<II16s4Q4I", 0x19, 72, b"__LINKEDIT", 0, 4096, 144,
                       len(body + signature), 0, 0, 0, 0)
    return prefix + link + struct.pack("<4I", 0x1D, 16, 144 + len(body), len(signature)) + body + signature


class SignedCandidate(unittest.TestCase):
    def setUp(self):
        fixture = fixtures.DeviceIPA()
        fixture.setUp()
        self.addCleanup(fixture.doCleanups)
        self.root = fixture.path.parent
        self.module = fixture.module
        self.files = {"Info.plist": plistlib.dumps(fixture.info), "Assets.car": b"icons",
                      "Folio": binary(2, b"old"), self.module: binary(6, b"old")}
        self.args = SimpleNamespace(source=self.root / "input.ipa", candidate=self.root / "signed.ipa",
                                    version="0.1.0", build="7", team=TEAM,
                                    profile_sha256=hashlib.sha256(PROFILE).hexdigest())
        self.args.source_sha256 = self.pack(self.args.source)
        self.files.update({"Folio": binary(2, b"longer"), self.module: binary(6, b"longer"),
                           gate.PROFILE: PROFILE, "_CodeSignature/CodeResources": b"seal"})
        self.actual = {"application-identifier": TEAM + "." + gate.APP,
                       "com.apple.developer.team-identifier": TEAM,
                       "get-task-allow": False, "beta-reports-active": True}
        self.profile = {"Entitlements": self.actual.copy(), "TeamIdentifier": [TEAM],
                        "ApplicationIdentifierPrefix": [TEAM], "Platform": ["iOS"],
                        "DeveloperCertificates": [b"fixture leaf"],
                        "CreationDate": dt.datetime(2020, 1, 1), "ExpirationDate": dt.datetime(2099, 1, 1)}

    def pack(self, path):
        with zipfile.ZipFile(path, "w") as archive:
            for name, content in self.files.items():
                archive.writestr("Payload/Folio.app/" + name, content)
        return gate.digest(path)

    def run_gate(self, reject=None):
        self.args.candidate_sha256 = self.pack(self.args.candidate)
        self.commands = []

        def tool(*args, data=None):
            self.commands.append(args)
            if reject and reject in " ".join(args):
                raise subprocess.CalledProcessError(1, args)
            if "cms" in args:
                return plistlib.dumps(self.profile)
            if "--entitlements" in args:
                return plistlib.dumps(self.actual)
            return b""

        with patch.object(gate, "apple", side_effect=tool):
            return gate.check(self.args)

    def test_positive(self):
        result = self.run_gate()
        for key in ("installable", "deviceTested", "appleValidated"):
            self.assertIs(result[key], False)
        checks = [call for call in self.commands if "-R" in call]
        self.assertEqual(len(checks), 2)
        for call in checks:
            for value in ("anchor apple generic", "Apple Distribution:", TEAM,
                          hashlib.sha1(b"fixture leaf").hexdigest()):
                self.assertIn(value, call[-2])

    def test_changed_inputs(self):
        for key, data in (("Assets.car", b"changed"), ("Folio", binary(2, b"ok", b"edit")),
                          (self.module, binary(6, b"ok", b"edit")), ("../extra", b"x"),
                          ("extra", b"x"), (gate.PROFILE, b"other"), ("./embedded.mobileprovision", b"x")):
            with self.subTest(key=key), patch.dict(self.files, {key: data}), self.assertRaises(ValueError):
                self.run_gate()

    def test_wrong_source(self):
        self.args.source_sha256 = "0" * 64
        with self.assertRaises(ValueError):
            self.run_gate()

    def test_wrong_candidate(self):
        self.pack(self.args.candidate)
        self.args.candidate_sha256 = self.args.source_sha256
        with self.assertRaisesRegex(ValueError, "IPA digest"):
            gate.check(self.args)

    def test_profile(self):
        for key, value in (("ExpirationDate", dt.datetime(2020, 2, 1)), ("TeamIdentifier", ["OTHER"]),
                           ("ProvisionedDevices", []), ("ProvisionsAllDevices", True),
                           ("DeveloperCertificates", []), ("Platform", ["macOS"])):
            with self.subTest(key=key), patch.dict(self.profile, {key: value}), self.assertRaises(ValueError):
                self.run_gate()

    def test_entitlements(self):
        for key, value in (("get-task-allow", True), ("application-identifier", TEAM + ".*"),
                           ("com.apple.developer.team-identifier", "OTHER"), ("unknown", True),
                           ("keychain-access-groups", ["other"]), ("beta-reports-active", False)):
            with self.subTest(key=key), patch.dict(self.actual, {key: value}), self.assertRaises((ValueError, KeyError)):
                self.run_gate()

    def test_tool_failures(self):
        for command in ("cms", "openssl", "--deep", "=identifier", "ExactModules.framework", "--entitlements"):
            with self.subTest(command=command), self.assertRaises((ValueError, subprocess.CalledProcessError)):
                self.run_gate(reject=command)

    @unittest.skipIf(sys.platform == "darwin", "Linux refusal")
    def test_cli(self):
        result = subprocess.run([sys.executable, SCRIPT, "private-source", "private-candidate",
                                 "--version", "0.1.0", "--build", "7", "--team", TEAM,
                                 "--source-sha256", "a", "--candidate-sha256", "b", "--profile-sha256", "c"],
                                capture_output=True, text=True)
        self.assertEqual(result.returncode, 2)
        self.assertEqual(result.stdout, "")
        self.assertEqual(result.stderr, "Signing preflight requires macOS.\n")


if __name__ == "__main__":
    unittest.main()
