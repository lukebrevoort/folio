"""Generate a single device-only XcodeGen application spec from a local Exact bake."""
import argparse
import json
import plistlib
import re
import shutil
import subprocess
from pathlib import Path

from check_embed import inventory

HERE = Path(__file__).resolve().parent
ROOT = HERE.parent
PIN = "26396c4acb2ac22328b0f72f84af28f460e73c75"


def bind_library(manifest, archive):
    # Organizer can re-evaluate Package.swift without the builder's shell environment.
    if not re.fullmatch(r"lib[A-Za-z0-9_]+\.a", archive):
        raise ValueError("Unexpected Rust library name")
    replacements = {
        "libDir": 'Context.packageDirectory + "/../Embed"',
        "libName": '"' + archive[3:-2] + '"',
    }
    for key, value in replacements.items():
        manifest, count = re.subn(rf"^let {key} = .*", f"let {key} = {value}",
                                  manifest, flags=re.MULTILINE)
        if count != 1:
            raise ValueError(f"Expected one pinned SwiftPM {key} declaration")
    return manifest


def localize_headers(exact, package):
    # The upstream CExact module map reaches beyond host/apple into the kernel.
    module = package / "Sources/CExact/module.modulemap"
    text = module.read_text()
    external = 'header "../../../../kernel/tables/back-history.h"'
    source = exact / "kernel/tables/back-history.h"
    if text.count(external) != 1 or source.is_symlink() or not source.is_file():
        raise ValueError("Expected pinned CExact BackHistory declaration and kernel header")
    destination = package / "include/back-history.h"
    if destination.exists() or destination.is_symlink():
        raise ValueError("Unexpected existing BackHistory header")
    shutil.copy2(source, destination)
    text = text.replace(external, 'header "../../include/back-history.h"')
    for name in re.findall(r'\bheader\s+"([^"]+)"', text):
        header = (module.parent / name).resolve()
        if package.resolve() not in header.parents or not header.is_file():
            raise ValueError(f"Unresolved package-local CExact header: {name}")
    module.write_text(text)


def generate(folder, exact, output, version, build):
    data = inventory(folder)
    embed = data["embed"]
    app = json.loads((ROOT / "app.json").read_text())
    ios = app["host"]["ios"]
    if app["id"] != data["bundle"] or app["app"]["id"] != app["id"]:
        raise ValueError("Manifest and receipt disagree")
    if ios["deviceFamily"] != ["ipad"] or app["deploy"]["store"]["ios"] != "0":
        raise ValueError("Requires the offline iPad app")
    if not re.fullmatch(r"[0-9]+(?:\.[0-9]+){1,2}", version) or not re.fullmatch(r"[1-9][0-9]*", build):
        raise ValueError("Supply a marketing version and a positive integer build")

    output.mkdir(parents=True)
    package = output / "Exact"
    shutil.copytree(exact / "host/apple", package, symlinks=True,
                    ignore=shutil.ignore_patterns(".build", ".swiftpm", ".git"))
    localize_headers(exact, package)
    manifest = package / "Package.swift"
    manifest.write_text(bind_library(manifest.read_text(), embed["link"]["archive"]))
    (output / "Embed").symlink_to(folder.resolve(), target_is_directory=True)
    shutil.copy2(HERE / "FolioHost.swift", output)

    catalog = output / "Assets.xcassets"
    icon = catalog / "AppIcon.appiconset"
    icon.mkdir(parents=True)
    meta = {"author": "xcode", "version": 1}
    (catalog / "Contents.json").write_text(json.dumps({"info": meta}))
    image = next(i for i in app["icons"] if i["sizes"] == "1024x1024" and i["type"] == "image/png")
    shutil.copy2(ROOT / image["src"], icon / "Folio.png")
    images = [dict(idiom="universal", platform="ios", size="1024x1024", filename="Folio.png")]
    (icon / "Contents.json").write_text(json.dumps(dict(info=meta, images=images)))

    plist = dict(embed["infoPlist"], CFBundleIdentifier="$(PRODUCT_BUNDLE_IDENTIFIER)",
                 CFBundleExecutable="$(EXECUTABLE_NAME)", CFBundleName=app["name"],
                 CFBundlePackageType="APPL", CFBundleInfoDictionaryVersion="6.0",
                 CFBundleShortVersionString="$(MARKETING_VERSION)", CFBundleVersion="$(CURRENT_PROJECT_VERSION)",
                 UILaunchScreen={}, UIApplicationSceneManifest={"UIApplicationSupportsMultipleScenes": False})
    plist["UISupportedInterfaceOrientations~ipad"] = [
        "UIInterfaceOrientation" + direction for direction in
        ("Portrait", "PortraitUpsideDown", "LandscapeLeft", "LandscapeRight")]
    (output / "Info.plist").write_bytes(plistlib.dumps(plist))
    (output / "Folio.entitlements").write_bytes(plistlib.dumps(embed["entitlements"]["app"]))

    intents = embed.get("intents") or {}
    sources = ["FolioHost.swift", "Assets.xcassets", "Embed/" + embed["compositionSource"]]
    sources.extend("Embed/" + name for name in intents.get("sources", []))
    for name in embed["resources"]:
        # Folio's only asset catalog is the app icon. Xcode compiles it from the original PNG.
        if name == "Resources/Assets.car" or re.fullmatch(r"Resources/AppIcon[^/]*\.png", name):
            continue
        source = {"path": "Embed/" + name, "buildPhase": "resources"}
        if (folder / name).is_dir():
            source["type"] = "folder"
        sources.append(source)

    dependencies = [{"package": "Exact", "products": data["products"]}]
    for framework in embed["frameworks"]:
        dependencies.append({"framework": "Embed/" + framework, "embed": True,
                             "link": False, "codeSign": True})
    flags = ["$(inherited)", *data["nativeLibs"]]
    flags.extend("Embed/" + f if f.startswith("Frameworks/") else f
                 for f in intents.get("launchLink", []))
    # Keep both names explicit for the Release install and linker tasks.
    settings = dict(PRODUCT_NAME="Folio", EXECUTABLE_NAME="Folio",
                    PRODUCT_BUNDLE_IDENTIFIER=app["id"], TARGETED_DEVICE_FAMILY="2",
                    MARKETING_VERSION=version, CURRENT_PROJECT_VERSION=build,
                    INFOPLIST_FILE="Info.plist", GENERATE_INFOPLIST_FILE="NO",
                    CODE_SIGN_ENTITLEMENTS="Folio.entitlements", SKIP_INSTALL="NO",
                    ASSETCATALOG_COMPILER_APPICON_NAME="AppIcon", SWIFT_VERSION="5.0",
                    SUPPORTS_MACCATALYST="NO", SUPPORTED_PLATFORMS="iphoneos",
                    LIBRARY_SEARCH_PATHS=["$(inherited)", "$(PROJECT_DIR)/Embed"],
                    LD_RUNPATH_SEARCH_PATHS=["$(inherited)", "@executable_path/Frameworks"],
                    OTHER_LDFLAGS=flags)
    target = dict(type="application", platform="iOS", deploymentTarget=ios["minimumOS"],
                  settings={"base": settings}, dependencies=dependencies, sources=sources)
    spec = dict(name="Folio", packages={"Exact": {"path": "Exact"}}, targets={"Folio": target},
                schemes={"Folio": {"build": {"targets": {"Folio": "all"}},
                                   "archive": {"config": "Release"}}})
    (output / "project.json").write_text(json.dumps(spec, indent=2))
    return spec


if __name__ == "__main__":
    parser = argparse.ArgumentParser(description=__doc__)
    for name in ("embed", "exact", "output"):
        parser.add_argument(name, type=Path)
    parser.add_argument("version")
    parser.add_argument("build")
    args = parser.parse_args()
    git = ["git", "-C", str(args.exact)]
    if subprocess.check_output(git + ["rev-parse", "HEAD"], text=True).strip() != PIN:
        parser.error("Wrong Exact revision")
    if subprocess.check_output(git + ["status", "--porcelain", "--", "host/apple", "kernel/tables/back-history.h"]):
        parser.error("Use a clean pinned Apple package")
    generate(args.embed, args.exact, args.output, args.version, args.build)
