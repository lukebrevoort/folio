"""Read-only input inventory for a single native Folio iPad target."""
import json
import sys
from pathlib import Path


def inventory(folder):
    def require(condition, field):
        if not condition:
            raise ValueError(field)

    def item(name):
        path = (folder / name).resolve(strict=True)
        require(folder in path.parents, "outside embed directory")
        return path

    def file(name):
        path = item(name)
        require(path.is_file() and path.stat().st_size, name)
        return path

    folder = folder.resolve()
    receipt = json.loads(file("receipt.json").read_text())
    caps = json.loads(file("capabilities.json").read_text())
    embed = caps["embed"]
    link = embed["link"]
    require(receipt["app"]["id"] == "com.lukebrevoort.folio", "bundle ID")
    require(receipt["platform"] == "ios" and receipt["target"] == "aarch64-apple-ios", "device")
    require(link["mode"] == "static-archive" and not embed.get("widgets"), "single app only")
    require("ExactKit" in caps["products"], "missing ExactKit")
    require("Frameworks/ExactModules.framework" in embed["frameworks"], "missing native module")
    require(link["archive"] == receipt["archive"], "archive mismatch")
    file(link["archive"])
    file(embed["compositionSource"])
    file("Frameworks/ExactModules.framework/ExactModules")
    file("PrivacyInfo.xcprivacy")
    file("compat.json")
    require(any(item(link["headers"]).glob("*.h")), "missing headers")
    for framework in embed["frameworks"]:
        require(item(framework).is_dir(), framework)
    for resource in embed["resources"]:
        item(resource)
    return {"products": caps["products"], "embed": embed, "scope": "inventory only",
            "bundle": receipt["app"]["id"], "nativeLibs": receipt.get("build", {}).get("nativeLibs", [])}


if __name__ == "__main__":
    try:
        print(json.dumps(inventory(Path(sys.argv[1])), indent=2))
    except (OSError, ValueError, KeyError, TypeError, IndexError) as error:
        sys.exit(f"Cannot inventory Exact embed inputs: {error}")
