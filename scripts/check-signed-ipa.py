"""Read-only local preflight for a re-signed Folio device IPA."""
import argparse
import datetime as dt
import hashlib
import json
import plistlib
import re
import runpy
import shutil
import struct
import subprocess
import sys
import tempfile
import zipfile
from pathlib import Path

device = runpy.run_path(str(Path(__file__).with_name("check-device-ipa.py")))
require = device["require"]
APP = "com.lukebrevoort.folio"
PROFILE = "embedded.mobileprovision"


def digest(path):
    with path.open("rb") as stream:
        return hashlib.file_digest(stream, "sha256").hexdigest()


def code_digest(data, kind):
    """Compare thin Mach-O bytes before the final signature, ignoring its size fields."""
    device["check_binary"](data, kind, "code")
    count, = struct.unpack_from("<I", data, 16)
    offset = 32
    link = signature = None
    for _ in range(count):
        command, size = struct.unpack_from("<II", data, offset)
        if command == 0x19 and data[offset + 8:offset + 24].rstrip(b"\0") == b"__LINKEDIT":
            require(link is None and size == 72, "unexpected linkedit")
            link = offset
        if command == 0x1D:
            require(signature is None and size == 16, "unexpected signature command")
            signature = offset
        offset += size
    require(link and signature, "missing signature or linkedit")
    start, length = struct.unpack_from("<II", data, signature + 8)
    file_offset, file_size = struct.unpack_from("<QQ", data, link + 40)
    require(offset <= file_offset <= start and length > 0 and
            start + length == file_offset + file_size == len(data), "unexpected signature range")
    code = bytearray(data[:start])
    for position, size in ((link + 32, 8), (link + 48, 8), (signature + 12, 4)):
        code[position:position + size] = bytes(size)
    return hashlib.sha256(code).digest()


def unpack(ipa, directory, signed):
    with zipfile.ZipFile(ipa) as archive:
        names = archive.namelist()
        require(len(names) == len(set(names)), "duplicate entry")
        roots = {name.split("/")[1] for name in names if re.match(r"Payload/[^/]+\.app/", name)}
        require(len(roots) == 1, "unexpected payload")
        root = "Payload/" + roots.pop() + "/"
        profile = root + PROFILE if signed else None
        device["check_paths"](archive, allowed_profile=profile)
        for member in archive.infolist():
            if member.is_dir():
                continue
            require(member.filename.startswith(root), "unexpected file outside app")
            target = directory / member.filename
            target.parent.mkdir(parents=True, exist_ok=True)
            with archive.open(member) as source, target.open("xb") as output:
                shutil.copyfileobj(source, output)
            if member.external_attr >> 16 & 0o111:
                target.chmod(0o700)
    return directory / root


def payload(app):
    info = plistlib.loads((app / "Info.plist").read_bytes())
    executable = info["CFBundleExecutable"]
    require(isinstance(executable, str) and executable not in ("", ".", "..") and
            "/" not in executable, "invalid executable")
    code = {app / executable: 2}
    for framework in (app / "Frameworks").glob("*.framework"):
        code[framework / framework.stem] = 6
    require(all(path.is_file() for path in code), "missing code")
    seals = {binary.parent / "_CodeSignature/CodeResources" for binary in code}
    files = {}
    for path in app.rglob("*"):
        if not path.is_file() or path == app / PROFILE:
            continue
        if path in seals:
            continue
        files[path.relative_to(app)] = code_digest(path.read_bytes(), code[path]) if path in code else digest(path)
    return files


def apple(*args, data=None):
    return subprocess.run(args, input=data, capture_output=True, check=True, timeout=90).stdout


def verify_profile(profile, team, now):
    grants = profile["Entitlements"]
    require(profile["CreationDate"] <= now < profile["ExpirationDate"], "profile dates")
    require(profile["TeamIdentifier"] == [team] and profile["ApplicationIdentifierPrefix"] == [team]
            and "iOS" in profile["Platform"], "profile team or platform")
    require("ProvisionedDevices" not in profile and not profile.get("ProvisionsAllDevices")
            and grants.get("beta-reports-active") is True and grants.get("get-task-allow") is False,
            "expected App Store profile")
    require(grants["application-identifier"] == team + "." + APP and
            grants["com.apple.developer.team-identifier"] == team, "profile identifier")
    return grants


def verify_entitlements(actual, grants, team):
    required = {"application-identifier", "com.apple.developer.team-identifier", "beta-reports-active"}
    require(required <= actual.keys() <= required | {"get-task-allow", "keychain-access-groups"},
            "unexpected entitlement set")
    require(actual.get("get-task-allow", False) is False and actual["beta-reports-active"] is True,
            "debug or distribution entitlement")
    require(all(actual[key] == grants[key] for key in required), "entitlement mismatch")
    if "keychain-access-groups" in actual:
        group = team + "." + APP
        allowed = grants["keychain-access-groups"]
        require(actual["keychain-access-groups"] == [group] and isinstance(allowed, list)
                and (group in allowed or team + ".*" in allowed), "keychain groups")


def verify_signing(app, team, profile_sha):
    require(re.fullmatch("[A-Z0-9]{10}", team), "team format")
    profile_path = app / PROFILE
    require(digest(profile_path) == profile_sha, "profile digest")
    profile = plistlib.loads(apple("/usr/bin/security", "cms", "-D", "-i", str(profile_path)))
    grants = verify_profile(profile, team, dt.datetime.now(dt.timezone.utc).replace(tzinfo=None))
    # Match a profile-authorized public leaf using Apple's certificate requirement syntax.
    # Only the certificate digest enters the requirement. No identity or keychain export.
    apple("/usr/bin/codesign", "--verify", "--strict", "--deep", str(app))
    for cert in profile["DeveloperCertificates"]:
        fingerprint = hashlib.sha1(cert).hexdigest()
        rule = (f'anchor apple generic and certificate leaf[subject.OU] = "{team}" '
                f'and certificate leaf[subject.CN] = "Apple Distribution:"* '
                f'and certificate leaf = H"{fingerprint}"')
        try:
            apple("/usr/bin/openssl", "x509", "-inform", "DER", "-noout", "-checkend", "0", data=cert)
            apple("/usr/bin/codesign", "--verify", "--strict", "-R",
                  f'=identifier "{APP}" and {rule}', str(app))
            for framework in (app / "Frameworks").glob("*.framework"):
                apple("/usr/bin/codesign", "--verify", "--strict", "-R", "=" + rule, str(framework))
        except subprocess.CalledProcessError:
            continue
        break
    else:
        raise ValueError("no verified distribution signer")
    signed = apple("/usr/bin/codesign", "-d", "--entitlements", "-", "--xml", str(app))
    verify_entitlements(plistlib.loads(signed), grants, team)


def check(args):
    with tempfile.TemporaryDirectory(prefix="folio-check-") as scratch:
        root = Path(scratch)
        source, candidate = root / "source.ipa", root / "candidate.ipa"
        for path, copy, expected in ((args.source, source, args.source_sha256),
                                     (args.candidate, candidate, args.candidate_sha256)):
            shutil.copyfile(path, copy)
            require(digest(copy) == expected, "IPA digest")
        device["inspect"](source, args.version, args.build)
        before = unpack(source, root / "before", False)
        after = unpack(candidate, root / "after", True)
        require(before.name == after.name and payload(before) == payload(after), "changed payload")
        verify_signing(after, args.team, args.profile_sha256)
    return {"scope": "local signing preflight", "sourceSHA256": args.source_sha256,
            "candidateSHA256": args.candidate_sha256, "version": args.version, "build": args.build,
            "appleValidated": False, "deviceTested": False, "installable": False}


class PrivateParser(argparse.ArgumentParser):
    def error(self, message):
        self.exit(2, "Invalid preflight arguments. See --help.\n")


if __name__ == "__main__":
    parser = PrivateParser(description=__doc__)
    parser.add_argument("source", type=Path)
    parser.add_argument("candidate", type=Path)
    for option in ("source-sha256", "candidate-sha256", "profile-sha256", "version", "build", "team"):
        parser.add_argument("--" + option, required=True)
    args = parser.parse_args()
    if sys.platform != "darwin":
        parser.exit(2, "Signing preflight requires macOS.\n")
    try:
        print(json.dumps(check(args)))
    except Exception:
        parser.exit(1, "Signing preflight failed. Check private inputs and Apple tool availability.\n")
