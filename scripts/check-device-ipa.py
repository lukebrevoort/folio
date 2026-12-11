"""Inspect the pinned Exact builder's pre-sign device IPA, without extracting it."""
import argparse
import hashlib
import json
import plistlib
import re
import stat
import struct
import unicodedata
import zipfile
from pathlib import Path


def require(condition, message):
    if not condition:
        raise ValueError(message)


def check_paths(archive, *, allowed_profile=None):
    # Track implicit parent directories too, even if the ZIP omits directory records.
    paths = {}
    for entry in archive.infolist():
        name = entry.filename
        require(name == entry.orig_filename, "truncated archive name")
        kind = stat.S_IFMT(entry.external_attr >> 16)
        require(kind in (0, stat.S_IFDIR if entry.is_dir() else stat.S_IFREG),
                "unexpected ZIP member type")
        parts = name.removesuffix("/").split("/")
        prefix = ()
        for index, part in enumerate(parts):
            key = unicodedata.normalize("NFKC", part).casefold()
            require(key and not key.endswith((" ", ".")) and
                    not any(c in key for c in "/\\:"), "invalid archive path")
            profile_entry = name == allowed_profile and index == len(parts) - 1 and not entry.is_dir()
            require(key != "embedded.mobileprovision" or profile_entry,
                    "provisioned build requires separate Apple validation")
            prefix += (key,)
            directory = index < len(parts) - 1 or entry.is_dir()
            previous = paths.setdefault(prefix, (part, directory))
            require(previous == (part, directory), "ambiguous archive path")


def check_binary(data, kind, label):
    # Pinned builder emits thin little-endian MH_MAGIC_64 for arm64.
    magic, cpu, _, filetype, count, size, _, _ = struct.unpack_from("<8I", data)
    require((magic, cpu, filetype) == (0xfeedfacf, 0x0100000c, kind),
            f"{label}: expected thin arm64 Mach-O type {kind}")
    offset = 32
    end = offset + size
    require(end <= len(data), f"{label}: truncated load commands")
    platforms = []
    for _ in range(count):
        command, length = struct.unpack_from("<II", data, offset)
        require(length >= 8 and offset + length <= end, f"{label}: invalid load command")
        if command == 0x32:  # LC_BUILD_VERSION, PLATFORM_IOS = 2, simulator = 7
            require(length >= 24, f"{label}: short LC_BUILD_VERSION")
            platform, minimum = struct.unpack_from("<II", data, offset + 8)
            tools, = struct.unpack_from("<I", data, offset + 20)
            require(length == 24 + 8 * tools, f"{label}: invalid build tool table")
            platforms.append(platform)
            require(0 < minimum <= 17 << 16, f"{label}: incompatible deployment target")
        offset += length
    require(offset == end and platforms == [2], f"{label}: expected iOS device platform")


def inspect(ipa, version, build):
    require(re.fullmatch(r"[0-9]+(?:\.[0-9]+){1,2}", version), "invalid version")
    require(re.fullmatch(r"[1-9][0-9]*", build), "expected positive integer build")
    with zipfile.ZipFile(ipa) as archive:
        check_paths(archive)
        names = archive.namelist()
        require(len(names) == len(set(names)), "duplicate archive entries")
        roots = {name.split("/")[1] for name in names if re.match(r"Payload/[^/]+\.app/", name)}
        require(len(roots) == 1, "expected one Payload/*.app")
        root = "Payload/" + roots.pop() + "/"
        info = plistlib.loads(archive.read(root + "Info.plist"))
        expected = {
            "CFBundleIdentifier": "com.lukebrevoort.folio",
            "CFBundleShortVersionString": version,
            "CFBundleVersion": build,
            "CFBundleSupportedPlatforms": ["iPhoneOS"],
            "DTPlatformName": "iphoneos",
            "MinimumOSVersion": "17.0",
            "UIDeviceFamily": [2],
            "ExactBuildKind": "archive",
        }
        for key, value in expected.items():
            require(info.get(key) == value, f"{key}: expected {value}")
        require("ExactBuildPurpose" not in info and "ExactBuildHost" not in info,
                "development metadata")
        icons = info.get("CFBundleIcons~ipad", info.get("CFBundleIcons", {}))
        primary = icons.get("CFBundlePrimaryIcon", {})
        require(primary.get("CFBundleIconName") == "AppIcon" or
                any(name.startswith("AppIcon") for name in primary.get("CFBundleIconFiles", [])),
                "missing primary AppIcon")
        require(archive.getinfo(root + "Assets.car").file_size > 0, "empty icon catalog")
        executable = info.get("CFBundleExecutable")
        require(isinstance(executable, str) and executable and "/" not in executable,
                "invalid CFBundleExecutable")
        check_binary(archive.read(root + executable), 2, "app")
        module = "Frameworks/ExactModules.framework/ExactModules"
        check_binary(archive.read(root + module), 6, "ExactModules")
        require(archive.testzip() is None, "IPA CRC mismatch")
    digest = hashlib.sha256()
    with ipa.open("rb") as stream:
        for block in iter(lambda: stream.read(1024 * 1024), b""):
            digest.update(block)
    return dict(expected, sha256=digest.hexdigest(), architecture="arm64",
                scope="pre-sign structure only", appleValidated=False, installable=False)


if __name__ == "__main__":
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("ipa", type=Path)
    parser.add_argument("version")
    parser.add_argument("build")
    parser.add_argument("--require-distribution", action="store_true")
    args = parser.parse_args()
    if args.require_distribution:
        parser.error("Apple distribution signing and validation required on a release Mac")
    try:
        print(json.dumps(inspect(args.ipa, args.version, args.build), indent=2))
    except (OSError, ValueError, KeyError, TypeError, AttributeError, struct.error,
            plistlib.InvalidFileException, zipfile.BadZipFile) as error:
        parser.exit(1, f"IPA check failed: {error}\n")
