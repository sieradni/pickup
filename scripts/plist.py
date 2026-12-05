#!/usr/bin/env python3
"""Fail the build when a configuration cannot book its background probe.

`BGAppRefreshTask` needs `fetch` in `UIBackgroundModes` and its identifier in
`BGTaskSchedulerPermittedIdentifiers`. Without the mode, `submit` reports
`notPermitted` and the probe never runs; that failure is a line in a log, not a
crash, so it is checked here instead.
"""
import pathlib
import plistlib
import re
import sys

ROOT = pathlib.Path(".")
PLISTS = [
    "Support/Info.plist",
    "Support/InfoHealth.plist",
]
TASK = "Pickup/Core/PickupTask.swift"


def identifiers() -> set[str]:
    text = (ROOT / TASK).read_text(encoding="utf-8")
    return set(re.findall(r'static let identifier = "([^"]+)"', text))


def main() -> int:
    problems = []
    wanted = identifiers()
    if not wanted:
        problems.append(f"{TASK}: no background task identifier found")

    for name in PLISTS:
        path = ROOT / name
        try:
            with open(path, "rb") as handle:
                data = plistlib.load(handle)
        except (OSError, plistlib.InvalidFileException) as error:
            problems.append(f"{name}: {error}")
            continue

        modes = data.get("UIBackgroundModes", [])
        if "fetch" not in modes:
            problems.append(f"{name}: UIBackgroundModes must contain fetch")

        permitted = set(data.get("BGTaskSchedulerPermittedIdentifiers", []))
        missing = wanted - permitted
        if missing:
            problems.append(
                f"{name}: {sorted(missing)} missing from BGTaskSchedulerPermittedIdentifiers"
            )

    if problems:
        print("\n".join(problems))
        return 1
    print("plist guard: the background probe is permitted in both builds")
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
