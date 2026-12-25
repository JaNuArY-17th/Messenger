#!/usr/bin/env python3
"""Resolve the displayed version for local builds and releases."""
import argparse
import json
import os
import plistlib
import re
import subprocess
import sys
import xml.etree.ElementTree as ET
from pathlib import Path

ROOT = Path(__file__).resolve().parents[2]
VERSION = re.compile(r"[0-9]+\.[0-9]+\.[0-9]+")
SPARKLE = "{http://www.andymatuschak.org/xml-namespaces/sparkle}"


def version_tuple(value):
    if not VERSION.fullmatch(value):
        raise ValueError(f"Invalid version: {value}")
    return tuple(map(int, value.split(".")))


def main():
    parser = argparse.ArgumentParser()
    parser.add_argument("--next", action="store_true")
    args = parser.parse_args()
    override = os.environ.get("MESSENGER_RELEASE_VERSION")
    if override:
        version_tuple(override)
        print(override)
        return

    with (ROOT / "Resources/Info.plist").open("rb") as source:
        info = plistlib.load(source)
    versions = [version_tuple(info["CFBundleShortVersionString"])]
    if args.next:
        tags = os.environ.get("MESSENGER_RELEASE_TAGS", "").splitlines()
    else:
        try:
            tags = subprocess.check_output(
                ["git", "tag", "--list", "v*-build.*"], cwd=ROOT, text=True,
                stderr=subprocess.DEVNULL,
            ).splitlines()
        except (OSError, subprocess.CalledProcessError):
            tags = []
        try:
            feed = subprocess.run(
                ["curl", "-fsSL", "--connect-timeout", "5", "--max-time", "15", info["SUFeedURL"]],
                check=True, capture_output=True,
            ).stdout
            item = ET.fromstring(feed).find(".//item")
            current = item.findtext(SPARKLE + "shortVersionString") if item is not None else None
            if current and VERSION.fullmatch(current):
                versions.append(version_tuple(current))
        except (OSError, subprocess.CalledProcessError, ET.ParseError):
            print("Could not read the update feed. Using cached release tags.", file=sys.stderr)
    for tag in tags:
        match = re.fullmatch(r"v([0-9]+\.[0-9]+\.[0-9]+)-build\.[1-9][0-9]*", tag)
        if match:
            versions.append(version_tuple(match[1]))
    major, minor, patch = max(versions)
    if args.next:
        patch += 1
    print(f"{major}.{minor}.{patch}")


if __name__ == "__main__":
    main()
