#!/usr/bin/env python3
"""Resolve the published Sparkle build for a local app bundle."""
import plistlib
import re
import subprocess
import sys
import xml.etree.ElementTree as ET
from pathlib import Path

ROOT = Path(__file__).resolve().parents[1]
SPARKLE = "{http://www.andymatuschak.org/xml-namespaces/sparkle}"


def main():
    with (ROOT / "Resources/Info.plist").open("rb") as source:
        info = plistlib.load(source)
    minimum = int(info.get("CFBundleVersion", "1"))
    feed_url = info.get("SUFeedURL")
    if feed_url:
        try:
            feed = subprocess.run(
                ["curl", "-fsSL", "--connect-timeout", "5", "--max-time", "15", feed_url],
                check=True, capture_output=True,
            ).stdout
            item = ET.fromstring(feed).find(".//item")
            version = item.findtext(SPARKLE + "version") if item is not None else None
            if version and re.fullmatch(r"[1-9][0-9]*", version):
                print(max(minimum, int(version)))
                return
        except (OSError, subprocess.CalledProcessError, ET.ParseError):
            pass
        print("Could not read the update feed. Using cached release tags.", file=sys.stderr)

    try:
        tags = subprocess.check_output(
            ["git", "tag", "--list", "v*-build.*"], cwd=ROOT, text=True
        ).splitlines()
    except (OSError, subprocess.CalledProcessError):
        tags = []
    numbers = [int(match[1]) for tag in tags if (match := re.search(r"-build\.([1-9][0-9]*)$", tag))]
    print(max([minimum, *numbers]))


if __name__ == "__main__":
    main()
