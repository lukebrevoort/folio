"""Synthetic metadata and Mach-O headers. No signing resources or Apple SDK needed."""
import json
import plistlib
import struct
import subprocess
import sys
import tempfile
import unittest
import zipfile
from pathlib import Path

CHECK = Path(__file__).resolve().parents[1] / "scripts/check-device-ipa.py"


def header(kind, cpu=0x0100000c, platform=2, minimum=17):
    return struct.pack("<14I", 0xfeedfacf, cpu, 0, kind, 1, 24, 0, 0,
                       0x32, 24, platform, minimum << 16, 0, 0)


class DeviceIPA(unittest.TestCase):
    def setUp(self):
        temp = tempfile.TemporaryDirectory()
        self.addCleanup(temp.cleanup)
        self.path = Path(temp.name) / "sample.ipa"
        self.info = dict(CFBundleIdentifier="com.lukebrevoort.folio",
                         CFBundleShortVersionString="0.1.0", CFBundleVersion="7",
                         CFBundleSupportedPlatforms=["iPhoneOS"], DTPlatformName="iphoneos",
                         MinimumOSVersion="17.0", UIDeviceFamily=[2], ExactBuildKind="archive",
                         CFBundleExecutable="Folio",
                         CFBundleIcons={"CFBundlePrimaryIcon": {"CFBundleIconName": "AppIcon"}})
        self.module = "Frameworks/ExactModules.framework/ExactModules"
        self.files = {"Folio": header(2), self.module: header(6), "Assets.car": b"fixture"}

    def run_check(self, *args):
        with zipfile.ZipFile(self.path, "w") as archive:
            self.files["Info.plist"] = plistlib.dumps(self.info, fmt=plistlib.FMT_BINARY)
            for name, data in self.files.items():
                archive.writestr("Payload/Folio.app/" + name, data)
        return subprocess.run([sys.executable, str(CHECK), str(self.path), "0.1.0", "7", *args],
                              capture_output=True, text=True)

    def test_structural_pass_only(self):
        result = self.run_check()
        self.assertEqual(result.returncode, 0, result.stderr)
        report = json.loads(result.stdout)
        self.assertFalse(report["appleValidated"])
        self.assertFalse(report["installable"])
        self.assertEqual(len(report["sha256"]), 64)

    def test_distribution_refused(self):
        result = self.run_check("--require-distribution")
        self.assertEqual(result.returncode, 2)
        self.assertIn("Apple distribution signing", result.stderr)

    def test_metadata(self):
        for key, value in dict(CFBundleIdentifier="com.example.fixture", CFBundleVersion="8",
                               CFBundleShortVersionString="0.2.0", MinimumOSVersion="18.0",
                               UIDeviceFamily=[1, 2], DTPlatformName="iphonesimulator",
                               CFBundleSupportedPlatforms=["iPhoneSimulator"],
                               ExactBuildKind="debug").items():
            with self.subTest(key=key):
                original = self.info[key]
                self.info[key] = value
                result = self.run_check()
                self.assertEqual(result.returncode, 1)
                self.assertIn(key, result.stderr)
                self.info[key] = original

    def test_binary_mismatches(self):
        for name, kind in [("Folio", 2), (self.module, 6)]:
            for bad in [header(kind, platform=7), header(kind, cpu=7), header(kind, minimum=18),
                        header(kind)[:12]]:
                with self.subTest(name=name, bad=bad):
                    self.files[name] = bad
                    self.assertEqual(self.run_check().returncode, 1)
                    self.files[name] = header(kind)

    def test_profile_refused(self):
        self.files["embedded.mobileprovision"] = b"placeholder"
        self.assertIn("provisioned build", self.run_check().stderr)

    def test_missing_icon(self):
        del self.info["CFBundleIcons"]
        self.assertIn("missing primary AppIcon", self.run_check().stderr)

    def test_empty_catalog(self):
        self.files["Assets.car"] = b""
        self.assertIn("empty icon catalog", self.run_check().stderr)

    def test_missing_modules(self):
        del self.files[self.module]
        self.assertIn("ExactModules", self.run_check().stderr)


if __name__ == "__main__":
    unittest.main()
