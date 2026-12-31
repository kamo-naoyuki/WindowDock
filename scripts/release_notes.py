#!/usr/bin/env python3
"""Checks release notes and turns them into the update dialog's and GitHub's text.

  release_notes.py check <version|next>     fail unless the notes exist in every language
  release_notes.py prepare <version>        rename next.md to the version being released
  release_notes.py appcast <version>        <description> elements for the appcast
  release_notes.py github <version>         Markdown for the GitHub release

The format is the one Sources/WindowDockCore/ReleaseNotes.swift reads.
"""
import html
import re
import sys
from pathlib import Path

FOLDER = Path(__file__).resolve().parent.parent / "release-notes"
# Appcast language codes match CFBundleLocalizations.
LANGUAGES = {
    "en": ("en", "English"), "ja": ("ja", "日本語"), "zh": ("zh-Hans", "简体中文"),
    "ko": ("ko", "한국어"), "es": ("es", "Español"),
}


def load(name):
    path = FOLDER / f"{name}.md"
    if not path.is_file():
        sys.exit(f"error: {path} is missing. Write the release notes in release-notes/next.md, "
                 "then run scripts/release_notes.py prepare <version>.")
    items, language = {}, None
    for number, line in enumerate(path.read_text(encoding="utf-8").splitlines(), 1):
        line = line.strip()
        if not line or (line == "silent" and language is None):
            continue
        if line.startswith("## ") and line[3:] in LANGUAGES and line[3:] not in items:
            language = line[3:]
            items[language] = []
        elif line.startswith("- ") and language:
            items[language].append(line[2:])
        else:
            sys.exit(f"error: {path}:{number}: unexpected line: {line}")
    counts = {language: len(items.get(language, [])) for language in LANGUAGES}
    if 0 in counts.values() or len(set(counts.values())) != 1:
        sys.exit(f"error: {path}: every language needs the same number of items: {counts}")
    return items


def to_html(item):
    return re.sub(r"\*\*(.+?)\*\*", r"<b>\1</b>", html.escape(item, quote=False))


def main():
    if len(sys.argv) != 3 or sys.argv[1] not in ("check", "prepare", "appcast", "github"):
        sys.exit(__doc__)
    command, version = sys.argv[1:]
    if version != "next" and not re.fullmatch(r"\d+(\.\d+)+", version):
        sys.exit(f"error: not a version: {version}")
    if command == "prepare":
        load("next")
        target = FOLDER / f"{version}.md"
        if version == "next" or target.exists():
            sys.exit(f"error: {target} already exists")
        (FOLDER / "next.md").rename(target)
        print(f"Created {target.relative_to(FOLDER.parent)}. Commit it, then tag v{version}.")
        return
    items = load(version)
    if command == "appcast":
        for language, (code, _) in LANGUAGES.items():
            entries = "".join(f"<li>{to_html(item)}</li>" for item in items[language])
            print(f'<description xml:lang="{code}"><![CDATA[<ul>{entries}</ul>]]></description>')
    elif command == "github":
        print("\n".join(f"- {item}" for item in items["en"]))
        for language, (_, name) in LANGUAGES.items():
            if language != "en":
                entries = "\n".join(f"- {item}" for item in items[language])
                print(f"\n<details>\n<summary>{name}</summary>\n\n{entries}\n\n</details>")


main()
