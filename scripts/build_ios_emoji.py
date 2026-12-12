#!/usr/bin/env python3
"""Writes the iOS keyboard's emoji files from Unicode data.

Usage: scripts/build_ios_emoji.py <emoji-test.txt> <annotations.json> <annotationsDerived.json> iOS/Keyboard/Resources

Sources (Unicode License v3):
- https://unicode.org/Public/emoji/16.0/emoji-test.txt
- https://raw.githubusercontent.com/unicode-org/cldr-json/49.0.0/cldr-json/cldr-annotations-full/annotations/en/annotations.json
- https://raw.githubusercontent.com/unicode-org/cldr-json/49.0.0/cldr-json/cldr-annotations-derived-full/annotationsDerived/en/annotations.json

Outputs:
- emoji.txt: one line per category, in the order of the iOS emoji keyboard: the category
  name, a tab, and its fully-qualified emoji without skin tones, separated by spaces.
- emoji-search.txt: one line per emoji of emoji.txt: the emoji, the Unicode emoji version
  that added it, its English name and its other English keywords, separated by tabs. The
  words are lowercase, without accents or apostrophes, and the parts of a hyphenated word are
  keywords too.
"""
import hashlib
import json
import re
import sys
import unicodedata

SOURCES = {
    "emoji-test.txt": "24f0c534e86cf142e2496953e8f0e46a3e702392911eddcd29c6cced85139697",
    "annotations.json": "6b6b6e0e5f211bc31cf3fa39f385d80dea6cd19ee19bbc6db9071fce3ae5d360",
    "annotationsDerived.json": "7aad034f689cb6553f8d7366bfee8c4ea2818c7776907bc5118aab575223dea3",
}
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
LINE = re.compile(r"([0-9A-F ]+?)\s*;\s*fully-qualified\s*#\s*(\S+)\s+E(\d+\.\d+)\s+(.+)")
WORD = re.compile(r"\+1|-1|[^\W_]+(?:['’-][^\W_]+)*")


def read(path: str, name: str) -> bytes:
    data = open(path, "rb").read()
    digest = hashlib.sha256(data).hexdigest()
    if digest != SOURCES[name]:
        sys.exit(f"{path}: SHA-256 {digest} is not the pinned {SOURCES[name]} of {name}")
    return data


def emoji_lists(data: bytes) -> tuple[dict[str, list[str]], dict[str, str]]:
    emoji: dict[str, list[str]] = {name: [] for name in ORDER}
    versions: dict[str, str] = {}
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
        character = match.group(2)
        emoji[category].append(character)
        versions[character] = match.group(3)
    return emoji, versions


def search_words(text: str) -> list[str]:
    """The words of a name or keyword as the keyboard compares them: 'Piñata' -> ['pinata']."""
    folded = "".join(c for c in unicodedata.normalize("NFKD", text.lower()) if not unicodedata.combining(c))
    return WORD.findall(folded.replace("’", "").replace("'", ""))


def keywords(annotations: bytes, derived: bytes) -> dict[str, tuple[list[str], list[str]]]:
    table = json.loads(derived)["annotationsDerived"]["annotations"]
    table.update(json.loads(annotations)["annotations"]["annotations"])
    result = {}
    for character, entry in table.items():
        name = search_words(entry.get("tts", [""])[0])
        other: list[str] = []
        for word in [word for phrase in entry.get("default", []) for word in search_words(phrase)] + name:
            parts = word.split("-") if word not in ("+1", "-1") else []
            for candidate in ([word] if word not in name else []) + (parts if len(parts) > 1 else []):
                if candidate not in name and candidate not in other:
                    other.append(candidate)
        result[character] = (name, other)
    return result


def main(emoji_test: str, annotations: str, derived: str, folder: str) -> None:
    emoji, versions = emoji_lists(read(emoji_test, "emoji-test.txt"))
    table = keywords(read(annotations, "annotations.json"), read(derived, "annotationsDerived.json"))
    ordered = [character for name in ORDER for character in emoji[name]]

    unnamed = [character for character in ordered if character not in table and character.replace("\ufe0f", "") not in table]
    if unnamed:
        sys.exit(f"no English keywords for {unnamed}")

    with open(f"{folder}/emoji.txt", "w", encoding="utf-8") as file:
        for name in ORDER:
            file.write(name + "\t" + " ".join(emoji[name]) + "\n")
    with open(f"{folder}/emoji-search.txt", "w", encoding="utf-8") as file:
        for character in ordered:
            name, other = table.get(character) or table[character.replace("\ufe0f", "")]
            file.write(f"{character}\t{versions[character]}\t{' '.join(name)}\t{' '.join(other)}\n")
    print({name: len(emoji[name]) for name in ORDER})


if __name__ == "__main__":
    if len(sys.argv) != 5:
        sys.exit(__doc__)
    main(*sys.argv[1:])
