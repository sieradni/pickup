#!/usr/bin/env python3
"""Fail the build if the UI reintroduces a size the design promised to drop.

Type sizes must come from text styles or `@ScaledMetric`, so only literal
`font(.system(size: N` calls are rejected. Square frames between 12 and 44 pt
are rejected because every one of them is a control that shrinks below the
minimum touch target; smaller squares are decoration (status dots, rules).
"""
import pathlib
import re
import sys

FONT = re.compile(r"\.font\(\.system\(size: (\d+)")
FRAME = re.compile(r"\.frame\(width: (\d+), height: (\d+)\)")
UI = pathlib.Path("Pickup/UI")


def main() -> int:
    problems = []
    for path in sorted(UI.glob("*.swift")):
        text = path.read_text(encoding="utf-8")
        for match in FONT.finditer(text):
            problems.append(f"{path}: fixed type size {match.group(1)}")
        for match in FRAME.finditer(text):
            width, height = int(match.group(1)), int(match.group(2))
            if width == height and 12 <= width < 44:
                problems.append(f"{path}: {width}x{height} target below 44")

    if problems:
        print("\n".join(problems))
        return 1
    print("design guard: text styles only, no target below 44")
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
