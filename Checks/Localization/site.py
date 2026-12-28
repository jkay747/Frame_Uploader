#!/usr/bin/env python3
"""Builds the French, Italian, German and Spanish home pages of pixtureframe.com.

    python3 Checks/Localization/site.py           writes site/{fr,it,de,es}/index.html and site/sitemap.xml
    python3 Checks/Localization/site.py --list    prints the English texts, one per line
    python3 Checks/Localization/site.py --check   fails if a text isn't translated or a page is out of date

site/index.html is the source. Change the English there, put the four translations in
site-text.json next to this script (the key is the English text exactly as it is in the page,
tags included), and run this again. The guest, sign-in and web feed pages pick the
browser's language with site/words.js instead, and this only checks nothing is missing there.
"""
import json
import re
import sys
from pathlib import Path

ROOT = Path(__file__).resolve().parents[2]
SITE = ROOT / "site"
TEXTS = Path(__file__).with_name("site-text.json")
HOME = "https://pixtureframe.com/"
LANGUAGES = {"en": "English", "fr": "Français", "it": "Italiano", "de": "Deutsch", "es": "Español"}

# Tags that belong to the text around them. Everything else ends a text.
INLINE = r"(?:b|em|a|span)"
SKIP = re.compile(r"<style>.*?</style>|<svg.*?</svg>|<!--languages-->.*?<!--/languages-->", re.S)
BLOCK = re.compile(rf"<(?!/?{INLINE}\b)[^>]*>|\n")
ATTRIBUTE = re.compile(r'(?:(?<=<meta name="description" content=")|(?<=<meta property="og:description" content=")|(?<= alt="))[^"]+')


def texts(page):
    """(start, end) of every piece of text a reader sees, in order."""
    found = [m.span() for m in ATTRIBUTE.finditer(page)]
    skipped = [m.span() for m in SKIP.finditer(page)]
    edges = sorted(skipped + [m.span() for m in BLOCK.finditer(page) if not any(a <= m.start() < b for a, b in skipped)])
    last = 0
    for start, end in edges + [(len(page), len(page))]:
        piece = page[last:start]
        words = re.sub(r"<[^>]*>|&[^;]+;", "", piece)
        # The name and the copyright line are the same in every language.
        if re.search(r"[A-Za-z]", re.sub(r"^(© \d+ )?PixtureFrame$", "", words.strip())):
            left = len(piece) - len(piece.lstrip())
            found.append((last + left, last + len(piece.rstrip())))
        last = max(last, end)
    return sorted(found)


def address(language):
    return HOME if language == "en" else f"{HOME}{language}/"


def build(page, language, translations, missing):
    out, last = [], 0
    for start, end in texts(page):
        english = page[start:end]
        translated = translations.get(english, {}).get(language)
        if translated is None:
            missing.append((language, english))
            translated = english
        out += [page[last:start], translated]
        last = end
    result = "".join(out) + page[last:]
    result = result.replace('<html lang="en">', f'<html lang="{language}">')
    for tag in ('<link rel="canonical" href="', '<meta property="og:url" content="'):
        result = result.replace(tag + HOME, tag + address(language))
    # The language being read isn't a link's destination, so mark it.
    result = result.replace(' aria-current="true"', "")
    return result.replace(f'hreflang="{language}" lang', f'hreflang="{language}" aria-current="true" lang')


def sitemap():
    links = "".join(f'<xhtml:link rel="alternate" hreflang="{l}" href="{address(l)}"/>' for l in LANGUAGES)
    urls = "\n".join(f"<url><loc>{address(l)}</loc>{links}</url>" for l in LANGUAGES)
    return ('<?xml version="1.0" encoding="UTF-8"?>\n<urlset xmlns="http://www.sitemaps.org/schemas/sitemap/0.9" '
            f'xmlns:xhtml="http://www.w3.org/1999/xhtml">\n{urls}\n</urlset>\n')


def page_words():
    """Texts the guest, sign-in and web feed pages use that words.js doesn't translate."""
    source = (SITE / "words.js").read_text()
    entries = re.findall(r'^  ("(?:[^"\\]|\\.)*"): (\[.*\]),$', source, re.M)
    words = {json.loads(key): json.loads(value) for key, value in entries}
    problems = [f"words.js needs four translations: {k}" for k, v in words.items() if len(v) != 4 or not all(v)]
    placeholder = re.compile(r"\{\w+\}|<[^>]+>")
    for key, value in words.items():
        if any(sorted(placeholder.findall(key)) != sorted(placeholder.findall(v)) for v in value):
            problems.append(f"words.js placeholders or tags differ: {key}")
    for path in sorted(SITE.glob("*/index.html")):
        page = path.read_text()
        used = re.findall(r"<(\w+)[^>]* data-t>(.*?)</\1>", page)
        calls = re.findall(r"""\bt\((?:"([^"]+)"|'([^']+)')""", page)
        for text in [text for _, text in used] + [a or b for a, b in calls]:
            if text not in words:
                problems.append(f"{path.relative_to(ROOT)}: not in words.js: {text}")
    return problems


def main():
    page = (SITE / "index.html").read_text()
    if "--list" in sys.argv:
        for text in dict.fromkeys(page[a:b] for a, b in texts(page)):
            print(text)
        return 0
    translations, missing = json.loads(TEXTS.read_text()), []
    files = {SITE / l / "index.html": build(page, l, translations, missing) for l in LANGUAGES if l != "en"}
    files[SITE / "sitemap.xml"] = sitemap()
    for language, english in missing:
        print(f"Not translated ({language}): {english}")
    unused = set(translations) - {page[a:b] for a, b in texts(page)}
    for english in sorted(unused):
        print(f"No longer on the page: {english}")
    problems = page_words()
    print(*problems, sep="\n", end="\n" if problems else "")
    if missing or unused or problems:
        return 1
    if "--check" in sys.argv:
        stale = [p for p, text in files.items() if not p.exists() or p.read_text() != text]
        for path in stale:
            print(f"Out of date, run site.py: {path.relative_to(ROOT)}")
        return 1 if stale else 0
    for path, text in files.items():
        path.parent.mkdir(exist_ok=True)
        path.write_text(text)
    print(f"Built {len(files) - 1} pages from {len(translations)} texts.")
    return 0


sys.exit(main())
