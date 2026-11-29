#!/usr/bin/env python3
"""Point source.json at the build that was just published."""
import datetime
import json
import os
import sys


def main() -> int:
    version = sys.argv[1]
    repository = os.environ.get("GITHUB_REPOSITORY", "sieradni/pickup")
    size = os.path.getsize("Pickup.ipa")
    url = f"https://github.com/{repository}/releases/download/v{version}/Pickup.ipa"

    path = "source.json"
    with open(path, encoding="utf-8") as handle:
        data = json.load(handle)

    app = data["apps"][0]
    entry = {
        "version": version,
        "date": datetime.datetime.now(datetime.timezone.utc).strftime("%Y-%m-%dT%H:%M:%SZ"),
        "localizedDescription": "Sleep tracked from the moment you pick up your phone.",
        "downloadURL": url,
        "size": size,
        "minOSVersion": "17.0",
    }

    versions = [item for item in app.get("versions", []) if item.get("version") != version]
    versions.insert(0, entry)
    app["versions"] = versions

    with open(path, "w", encoding="utf-8") as handle:
        json.dump(data, handle, indent=2, ensure_ascii=False)
        handle.write("\n")
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
