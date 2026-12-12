#!/usr/bin/env python3
"""Writes the iOS keyboard's emoji list from Unicode's emoji-test.txt.

Usage: scripts/build_ios_emoji.py <emoji-test.txt> iOS/Keyboard/Resources/emoji.txt

Source: https://unicode.org/Public/emoji/16.0/emoji-test.txt (Unicode License v3).
The output has one line per category, in the order of the iOS emoji keyboard:
the category name, a tab, and its emoji separated by spaces. It keeps the
fully-qualified emoji and leaves out skin-tone variants.
"""
import hashlib
import re
import sys

SOURCE_SHA256 = "24f0c534e86cf142e2496953e8f0e46a3e702392911eddcd29c6cced85139697"
CATEGORIES = {
    "Smileys & Emotion": "Smileys & People",
    "People & Body": "Smileys & People",
    "Animals & Nature": "Animals & Nature",
    "Food & Drink": "Food & Drink",
    "Activities": "Activity",
    "Travel & Places": "Travel & Places",
    "Objects": "Objects",
    "Symbols": "Symbols",
    "Flags": "Flags",
}
ORDER = ["Smileys & People", "Animals & Nature", "Food & Drink", "Activity", "Travel & Places", "Objects", "Symbols", "Flags"]
SKIN_TONES = range(0x1F3FB, 0x1F400)
LINE = re.compile(r"([0-9A-F ]+?)\s*;\s*fully-qualified\s*#\s*(\S+)\s+E\d+\.\d+")


def main(source: str, output: str) -> None:
    data = open(source, "rb").read()
    digest = hashlib.sha256(data).hexdigest()
    if digest != SOURCE_SHA256:
        sys.exit(f"{source}: SHA-256 {digest} is not the pinned {SOURCE_SHA256}")

    emoji = {name: [] for name in ORDER}
    category = None
    for line in data.decode("utf-8").splitlines():
        group = re.match(r"# group: (.*)", line)
        if group:
            category = CATEGORIES.get(group.group(1))
            continue
        match = LINE.match(line)
        if category is None or match is None:
            continue
        scalars = [int(value, 16) for value in match.group(1).split()]
        if any(scalar in SKIN_TONES for scalar in scalars):
            continue
        emoji[category].append(match.group(2))

    with open(output, "w", encoding="utf-8") as file:
        for name in ORDER:
            file.write(name + "\t" + " ".join(emoji[name]) + "\n")
    print({name: len(emoji[name]) for name in ORDER})


if __name__ == "__main__":
    if len(sys.argv) != 3:
        sys.exit(__doc__)
    main(sys.argv[1], sys.argv[2])
