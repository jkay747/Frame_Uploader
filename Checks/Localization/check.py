#!/usr/bin/env python3
"""Checks that every piece of text in the app has a French, Italian, German and Spanish translation.

From the repository's root, on a Mac with Xcode:
  xcodebuild -exportLocalizations -project PixtureFrame.xcodeproj -localizationPath /tmp/loc -exportLanguage fr
  python3 Checks/Localization/check.py /tmp/loc

Without a path it only checks the catalogs themselves (nothing left untranslated, and every translation
has the same placeholders as the English), which needs no Mac.
"""
import json
import pathlib
import re
import sys
import xml.etree.ElementTree as ET

ROOT = pathlib.Path(__file__).resolve().parents[2]
LANGUAGES = ["fr", "it", "de", "es"]
SPECIFIER = re.compile(r"%(?:(\d+)\$)?(@|lld|arg|#@\w+@)")
problems = []


def specifiers(text):
    """The placeholders in a text as {position: kind}. A literal %% isn't one."""
    found, following = {}, 0
    for position, kind in SPECIFIER.findall(text.replace("%%", "")):
        if kind == "arg" or kind.startswith("#"):
            continue
        following += 1
        found[int(position) if position else following] = kind
    return found


def texts(localization):
    """Every text in one language's entry, with its plural forms."""
    if "stringUnit" in localization:
        yield localization["stringUnit"]["value"], localization.get("substitutions", {})
    for form in localization.get("variations", {}).get("plural", {}).values():
        yield form["stringUnit"]["value"], {}


def check_catalog(path):
    strings = json.loads(path.read_text(encoding="utf-8"))["strings"]
    for key, entry in strings.items():
        if entry.get("shouldTranslate") is False:
            continue
        for language in LANGUAGES:
            localization = entry.get("localizations", {}).get(language)
            if not localization:
                problems.append(f"{path.name}: no {language} for {key!r}")
                continue
            for text, substitutions in texts(localization):
                expected, actual = specifiers(key), specifiers(text)
                for item in substitutions.values():
                    actual[item["argNum"]] = item["formatSpecifier"]
                # A plural form may leave its number out ("one photo").
                missing = {p for p in expected if p not in actual and expected[p] != "lld"}
                if missing or any(expected.get(p) != kind for p, kind in actual.items()):
                    problems.append(f"{path.name}: {language} placeholders differ for {key!r}: {text!r}")
    return strings


def exported_keys(folder):
    """Keys Xcode found in the code, from the xliff files it exported."""
    namespace = {"x": "urn:oasis:names:tc:xliff:document:1.2"}
    keys = set()
    for file in pathlib.Path(folder).rglob("*.xliff"):
        for part in ET.parse(file).getroot().findall("x:file", namespace):
            if not part.get("original", "").endswith("Localizable.xcstrings"):
                continue
            for unit in part.iterfind(".//x:trans-unit", namespace):
                keys.add(re.split(r"\|==\|", unit.get("id"))[0])
    return keys


strings = check_catalog(ROOT / "PixtureFrame/Localizable.xcstrings")
check_catalog(ROOT / "PixtureFrame/InfoPlist.xcstrings")
if len(sys.argv) > 1:
    keys = exported_keys(sys.argv[1])
    if not keys:
        problems.append("No text found in the export. Is that the folder xcodebuild wrote?")
    # The empty key is a control without a visible title.
    for key in sorted(keys - set(strings) - {""}):
        problems.append(f"Not in the catalog: {key!r}")
print("\n".join(problems) or f"All {len(strings)} texts are translated.")
sys.exit(1 if problems else 0)
