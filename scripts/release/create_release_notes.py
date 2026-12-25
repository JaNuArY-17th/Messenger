#!/usr/bin/env python3
"""Render concise GitHub release notes from commit subjects."""
import argparse
import re
import subprocess
from pathlib import Path


def main():
    parser = argparse.ArgumentParser()
    for name in ("repo", "tag", "sha", "version", "build", "output"):
        parser.add_argument(f"--{name}", required=True)
    parser.add_argument("--channel", default="")
    parser.add_argument("--previous", default="")
    args = parser.parse_args()

    changes = {"New": [], "Fixes": [], "Improvements": []}
    if args.previous:
        subjects = subprocess.check_output(
            ["git", "log", "--format=%s", "--no-merges", f"{args.previous}..{args.sha}"],
            text=True,
        ).splitlines()
        for subject in subjects:
            match = re.match(r"^(feat|fix|refactor|perf)(?:\([^)]*\))?!?:\s*(.+)$", subject, re.I)
            if match:
                kind, description = match.groups()
            else:
                match = re.match(r"^(Add|Fix|Improve)\s+(.+)$", subject, re.I)
                if not match:
                    continue
                kind, description = match.groups()
                kind = {"add": "feat", "fix": "fix", "improve": "perf"}[kind.lower()]
            if re.search(r"\b(ci|cicd|workflow|release runner|signing)\b", description, re.I):
                continue
            section = {"feat": "New", "fix": "Fixes"}.get(kind.lower(), "Improvements")
            description = description[0].upper() + description[1:]
            if description not in changes[section]:
                changes[section].append(description)

    download = f"https://github.com/{args.repo}/releases/download/{args.tag}/Messenger-macos.dmg"
    lines = [
        f"[Download Messenger for macOS]({download})",
        "",
        "Universal DMG for Apple Silicon and Intel.",
    ]
    remaining = 6
    for section, items in changes.items():
        items = items[:remaining]
        if items:
            lines.extend(["", f"### {section}", *[f"- {item}" for item in items]])
            remaining -= len(items)
    lines.extend([
        "",
        f"Build {args.build} · [First launch guide](https://github.com/{args.repo}/blob/main/README.md#khi-gatekeeper-chặn-mở-ứng-dụng)",
    ])
    if args.previous:
        lines.append(f"[Full changelog](https://github.com/{args.repo}/compare/{args.previous}...{args.tag})")
    Path(args.output).write_text("\n".join(lines) + "\n", encoding="utf-8")


if __name__ == "__main__":
    main()
