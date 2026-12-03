#!/usr/bin/env python3
"""Give every pushed build a version of its own.

The app reports MARKETING_VERSION from project.yml. Building the same version
twice leaves the installer unable to tell the two apart, so the pipeline picks
the higher of that value and the newest published release: a hand-written
version ships as written, and a version that has already shipped is bumped by a
patch. Raise minor or major by hand in project.yml; every other push is a patch.
"""
import argparse
import re
import sys
from pathlib import Path

MARKETING = re.compile(r'(MARKETING_VERSION:\s*)("[^"]*"|\'[^\']*\'|\S+)')
BUILD = re.compile(r'(CURRENT_PROJECT_VERSION:\s*)("[^"]*"|\'[^\']*\'|\S+)')


def read(path: str) -> tuple[str, str]:
    text = Path(path).read_text(encoding="utf-8")
    version = MARKETING.search(text)
    if not version:
        raise SystemExit(f"{path}: no MARKETING_VERSION")
    build = BUILD.search(text)
    return (
        version.group(2).strip("\"'"),
        build.group(2).strip("\"'") if build else "1",
    )


def parts(version: str):
    """1.2 / 1.2.3 -> (1, 2, 0) / (1, 2, 3); None when it is not a version."""
    version = version.strip().lstrip("vV")
    try:
        numbers = [int(part) for part in version.split(".")]
    except ValueError:
        return None
    if not 1 <= len(numbers) <= 3 or any(number < 0 for number in numbers):
        return None
    return tuple(numbers + [0] * (3 - len(numbers)))


def text(numbers) -> str:
    return ".".join(str(number) for number in numbers)


def build_number(numbers) -> int:
    """Monotonic with the version, so an installer sees the build move."""
    return numbers[0] * 100000 + numbers[1] * 1000 + numbers[2]


def next_version(repo: str, latest: str):
    current, released = parts(repo), parts(latest) if latest else None
    if current is None and released is None:
        raise SystemExit(f"cannot read a version from {repo!r} or {latest!r}")
    # A version in the file the last release does not have is the one the
    # author means to ship; anything else has shipped already.
    if current is not None and (released is None or current > released):
        return current
    assert released is not None
    return (released[0], released[1], released[2] + 1)


def write(path: str, numbers) -> None:
    target = Path(path)
    source = target.read_text(encoding="utf-8")
    source, _ = MARKETING.subn(lambda m: m.group(1) + f'"{text(numbers)}"', source, count=1)
    source, _ = BUILD.subn(
        lambda m: m.group(1) + f'"{build_number(numbers)}"', source, count=1
    )
    target.write_text(source, encoding="utf-8")


def main() -> int:
    parser = argparse.ArgumentParser(description=__doc__.splitlines()[0])
    parser.add_argument("command", nargs="?", choices=["show", "bump"], default="show")
    parser.add_argument("--file", default="project.yml")
    parser.add_argument("--latest", default="", help="newest published tag, e.g. v1.2.0")
    parser.add_argument("--print-only", action="store_true")
    args = parser.parse_args()

    version, _ = read(args.file)
    if args.command == "show":
        print(version)
        return 0

    chosen = next_version(version, args.latest)
    if not args.print_only:
        write(args.file, chosen)
    print(text(chosen))
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
