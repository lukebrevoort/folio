import json
import tempfile
import unittest
from pathlib import Path
from check_embed import inventory


class Inputs(unittest.TestCase):
    def setUp(self):
        folder = tempfile.TemporaryDirectory()
        self.addCleanup(folder.cleanup)
        self.root = Path(folder.name)
        self.modules = "Frameworks/ExactModules.framework"
        self.receipt = dict(app={"id": "com.lukebrevoort.folio"}, platform="ios",
                            target="aarch64-apple-ios", archive="libfolio.a")
        self.embed = dict(link=dict(mode="static-archive", archive="libfolio.a", headers="include"),
                          compositionSource="ExactEmbedComposition.swift",
                          frameworks=[self.modules], resources=["PrivacyInfo.xcprivacy"])
        for name in ["include/exact.h", "libfolio.a", self.modules + "/ExactModules",
                     "ExactEmbedComposition.swift", "PrivacyInfo.xcprivacy", "compat.json"]:
            path = self.root / name
            path.parent.mkdir(parents=True, exist_ok=True)
            path.write_text("fixture")

    def check(self):
        (self.root / "receipt.json").write_text(json.dumps(self.receipt))
        (self.root / "capabilities.json").write_text(json.dumps(dict(products=["ExactKit"], embed=self.embed)))
        return inventory(self.root)

    def test_inventory(self):
        self.assertEqual(self.check()["scope"], "inventory only")

    def test_simulator(self):
        self.receipt["target"] += "-sim"
        self.assertRaises(ValueError, self.check)

    def test_wrong_app(self):
        self.receipt["app"]["id"] += ".syntheticdemo"
        self.assertRaises(ValueError, self.check)

    def test_missing_pencilkit_module(self):
        (self.root / self.modules / "ExactModules").unlink()
        self.assertRaises(FileNotFoundError, self.check)

    def test_wrong_archive(self):
        self.receipt["archive"] = "other.a"
        self.assertRaises(ValueError, self.check)

    def test_unexpected_widget(self):
        self.embed["widgets"] = {"target": "other"}
        self.assertRaises(ValueError, self.check)

    def test_absent_resource(self):
        self.embed["resources"].append("missing")
        self.assertRaises(FileNotFoundError, self.check)

    def make_package(self):
        package = self.root / "host/apple"
        module = package / "Sources/CExact/module.modulemap"
        module.parent.mkdir(parents=True)
        module.write_text('module CExact { header "../../../../kernel/tables/back-history.h" }')
        (package / "include").mkdir()
        header = self.root / "kernel/tables/back-history.h"
        header.parent.mkdir(parents=True)
        header.write_text("#include <stdint.h>\n")
        return package

    def test_project_from_receipt(self):
        import plistlib
        from project import generate

        self.receipt["build"] = {"nativeLibs": ["-lc++"]}
        self.embed.update(infoPlist={"ExactModuleConfig": {"fixture": True}},
                          entitlements={"app": {}}, resources=["PrivacyInfo.xcprivacy", "Resources/Assets.car"])
        (self.root / "Resources").mkdir()
        (self.root / "Resources/Assets.car").write_bytes(b"fixture")
        self.check()
        package = self.make_package()
        original = 'let libDir = "default"\nlet libName = "sample"\n'
        (package / "Package.swift").write_text(original)
        out = self.root / "generated"
        spec = generate(self.root, self.root, out, "1.0", "9")
        target = spec["targets"]["Folio"]
        self.assertEqual(list(spec["targets"]), ["Folio"])
        self.assertEqual(target["type"], "application")
        self.assertEqual(spec["schemes"]["Folio"]["archive"]["config"], "Release")
        settings = target["settings"]["base"]
        self.assertEqual(settings["PRODUCT_BUNDLE_IDENTIFIER"], "com.lukebrevoort.folio")
        self.assertEqual(settings["SUPPORTED_PLATFORMS"], "iphoneos")
        self.assertEqual(settings["TARGETED_DEVICE_FAMILY"], "2")
        self.assertEqual(settings["SKIP_INSTALL"], "NO")
        self.assertIn("-lc++", settings["OTHER_LDFLAGS"])
        self.assertIn("Embed/ExactEmbedComposition.swift", target["sources"])
        self.assertEqual(target["dependencies"][0]["products"], ["ExactKit"])
        self.assertTrue(target["dependencies"][1]["embed"])
        self.assertNotIn("Assets.car", json.dumps(target["sources"]))
        self.assertIn('let libName = "folio"', (out / "Exact/Package.swift").read_text())
        self.assertEqual(original, (package / "Package.swift").read_text())
        module = "Sources/CExact/module.modulemap"
        self.assertIn("../../../../kernel/", (package / module).read_text())
        self.assertIn('../../include/back-history.h', (out / "Exact" / module).read_text())
        self.assertEqual((out / "Exact/include/back-history.h").read_bytes(),
                         (self.root / "kernel/tables/back-history.h").read_bytes())
        info = plistlib.loads((out / "Info.plist").read_bytes())
        self.assertEqual(info["ExactModuleConfig"], {"fixture": True})
        self.assertFalse(info["UIApplicationSceneManifest"]["UIApplicationSupportsMultipleScenes"])
        self.assertTrue((out / "Assets.xcassets/AppIcon.appiconset/Folio.png").is_file())

    def test_unknown_package_shape(self):
        from project import bind_library
        self.assertRaises(ValueError, bind_library, "unexpected package", "libfolio.a")

    def test_release_archive_names(self):
        import plistlib
        from project import generate

        self.embed.update(infoPlist={}, entitlements={"app": {}})
        self.check()
        package = self.make_package()
        (package / "Package.swift").write_text('let libDir = ""\nlet libName = ""\n')
        out = self.root / "archive-project"
        generate(self.root, self.root, out, "1.0", "9")
        spec = json.loads((out / "project.json").read_text())
        config = spec["schemes"]["Folio"]["archive"]["config"]
        target = spec["targets"]["Folio"]["settings"]
        settings = {**target["base"], **target.get("configs", {}).get(config, {})}
        self.assertEqual(config, "Release")
        self.assertEqual(settings.get("PRODUCT_NAME"), "Folio")
        self.assertEqual(settings.get("EXECUTABLE_NAME"), "Folio")
        info = plistlib.loads((out / "Info.plist").read_bytes())
        self.assertEqual(info["CFBundleName"], "Folio")
        self.assertEqual(info["CFBundleExecutable"], "$(EXECUTABLE_NAME)")
        binary = info["CFBundleExecutable"].replace("$(EXECUTABLE_NAME)", settings["EXECUTABLE_NAME"])
        wrapper = settings["PRODUCT_NAME"] + ".app"
        self.assertEqual(f"{wrapper}/{binary}", "Folio.app/Folio")

    def test_missing_kernel_header(self):
        from project import localize_headers
        package = self.make_package()
        (self.root / "kernel/tables/back-history.h").unlink()
        self.assertRaisesRegex(ValueError, "BackHistory", localize_headers, self.root, package)

    def test_unresolved_module_header(self):
        from project import localize_headers
        package = self.make_package()
        with (package / "Sources/CExact/module.modulemap").open("a") as module:
            module.write('\nheader "../../include/missing.h"')
        self.assertRaisesRegex(ValueError, "missing.h", localize_headers, self.root, package)
