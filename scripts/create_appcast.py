#!/usr/bin/env python3
"""Create an appcast for the signed Messenger disk image."""
import argparse
import email.utils
import xml.etree.ElementTree as ET
from datetime import datetime, timezone
from pathlib import Path

SPARKLE = "http://www.andymatuschak.org/xml-namespaces/sparkle"
ET.register_namespace("sparkle", SPARKLE)


def main():
    parser = argparse.ArgumentParser()
    for name in ("version", "build", "url", "signature", "archive", "output"):
        parser.add_argument(f"--{name}", required=True)
    args = parser.parse_args()
    if not args.build.isdecimal() or int(args.build) < 1:
        parser.error("build must be a positive integer")
    rss = ET.Element("rss", {"version": "2.0"})
    channel = ET.SubElement(rss, "channel")
    ET.SubElement(channel, "title").text = "Messenger updates"
    item = ET.SubElement(channel, "item")
    ET.SubElement(item, "title").text = f"Messenger {args.version}"
    ET.SubElement(item, "pubDate").text = email.utils.format_datetime(datetime.now(timezone.utc))
    ET.SubElement(item, f"{{{SPARKLE}}}version").text = args.build
    ET.SubElement(item, f"{{{SPARKLE}}}shortVersionString").text = args.version
    ET.SubElement(item, f"{{{SPARKLE}}}minimumSystemVersion").text = "14.0"
    ET.SubElement(item, "enclosure", {
        "url": args.url,
        "length": str(Path(args.archive).stat().st_size),
        "type": "application/octet-stream",
        f"{{{SPARKLE}}}edSignature": args.signature,
    })
    ET.indent(rss)
    ET.ElementTree(rss).write(args.output, encoding="utf-8", xml_declaration=True)


if __name__ == "__main__":
    main()
