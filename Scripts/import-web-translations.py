#!/usr/bin/env python3
"""Fills the string catalogues with translations, taking the web app's wherever it has one.

The web app (github.com/spliit-app/spliit) keeps one `messages/<locale>.json` per language. Where
the app says the same thing as the web app, this copies the web wording, so both products read
alike in every language. Everything the web app has no equivalent for — most of what is specific
to a phone — comes from `Scripts/translations/<language>.json`, translated by hand and written
into the catalogue as `needs_review`, which is what Xcode shows as "needs review" until a speaker
of the language has looked at it.

    git clone --depth 1 https://github.com/spliit-app/spliit.git ../spliit
    python3 Scripts/import-web-translations.py ../spliit/messages          # import
    python3 Scripts/import-web-translations.py ../spliit/messages --todo   # what has no web match
    python3 Scripts/import-web-translations.py ../spliit/messages --check  # validate, change nothing
    python3 Scripts/import-web-translations.py ../spliit/messages --need=ja  # one language's gaps

Re-running is safe and is how a web update is picked up: each language is rebuilt from the web
file plus its hand-translated file, in that order of preference, so a web translation that
appears later replaces the hand-translated stand-in. French is not in `LOCALES` and is never
touched. To mark a hand translation as reviewed, flip its state in the catalogue *and* delete it
from `Scripts/translations/<language>.json`, or the next run will turn it back into `needs_review`.

How a string is matched to a web message, first hit wins:

  1. an explicit entry in `Scripts/web-translation-map.json` (catalogue -> app key -> web key)
  2. the same English text as the web's `en-US.json`, ignoring case, curly quotes and a final stop
  3. the same French text as the web's `fr-FR.json` — the app's French was written to agree with it
  4. for the category catalogue, the web's `Categories.<grouping>.<name>`

Strings with placeholders (`%@`, `%lld`) are never taken from the web, whose placeholders are
ICU's `{name}` and markup, not ours.
"""
import json
import re
import sys
from pathlib import Path

REPO = Path(__file__).resolve().parent.parent

# The web app's locale file -> the language code Apple uses for it. Right-to-left languages
# (ar, fa, he) are left out until there has been a layout pass.
LOCALES = {
    "be": "be", "br": "br", "ca": "ca", "cs-CZ": "cs", "de-DE": "de", "el": "el", "es": "es",
    "et": "et", "eu": "eu", "fi": "fi", "gl": "gl", "hu": "hu", "id": "id", "it-IT": "it",
    "ja-JP": "ja", "ko": "ko", "lt": "lt", "ml": "ml", "ne": "ne", "nl-NL": "nl", "oc": "oc",
    "pl-PL": "pl", "pt-BR": "pt-BR", "pt": "pt-PT", "ro": "ro", "ru-RU": "ru", "sk": "sk",
    "sv": "sv", "tr-TR": "tr", "uk-UA": "uk", "vi": "vi", "zh-CN": "zh-Hans", "zh-TW": "zh-Hant",
}

# CLDR plural categories each language needs for a whole number (what `%lld` can be).
PLURALS = {
    "other": ["id", "ja", "ko", "vi", "zh-Hans", "zh-Hant"],
    "one other": ["de", "el", "et", "eu", "fi", "gl", "hu", "ml", "ne", "nl", "oc", "sv", "tr"],
    "one many other": ["ca", "es", "it", "pt-BR", "pt-PT"],
    "one few other": ["ro"],
    "one few many other": ["be", "cs", "lt", "pl", "ru", "sk", "uk"],
    "one two few many other": ["br"],
}
PLURAL_CATEGORIES = {code: cats.split() for cats, codes in PLURALS.items() for code in codes}

CATALOGS = {
    "app": REPO / "Spliit/Resources/Localizable.xcstrings",
    "core": REPO / "Packages/SpliitKit/Sources/SpliitCore/Resources/Localizable.xcstrings",
    "categories": REPO / "Spliit/Resources/Categories.xcstrings",
    "shortcuts": REPO / "Spliit/Resources/AppShortcuts.xcstrings",
    "infoplist": REPO / "Spliit/Resources/InfoPlist.xcstrings",
}
MAP_FILE = REPO / "Scripts/web-translation-map.json"
MANUAL_DIR = REPO / "Scripts/translations"
# Words that really are spelled the same in most of the languages, so the web app repeating the
# English one is not a gap.
SAME_EVERYWHERE = {"Hotel", "Taxi", "Parking", "OK", "Version"}
PLACEHOLDER = re.compile(r"%(?:\d+\$)?(?:lld|ld|@|d|f)|\$\{[A-Za-z]+\}|%%")


def flat(tree, prefix=""):
    for key, value in tree.items():
        if isinstance(value, dict):
            yield from flat(value, f"{prefix}{key}.")
        else:
            yield f"{prefix}{key}", value


def norm(text: str) -> str:
    text = text.lower().replace("’", "'").replace("…", "...").strip()
    text = re.sub(r"[.:]+$", "", text)
    return " ".join(text.split())


def placeholders(text: str) -> list[str]:
    return sorted(re.sub(r"\d+\$", "", p) for p in PLACEHOLDER.findall(text))


def load_web(messages: Path) -> dict[str, dict[str, str]]:
    web = {}
    for locale in ["en-US", "fr-FR", *LOCALES]:
        path = messages / f"{locale}.json"
        if path.exists():
            web[locale] = dict(flat(json.loads(path.read_text(encoding="utf-8"))))
    return web


def web_key_for(catalog: str, key: str, entry: dict, web: dict, explicit: dict) -> str | None:
    if key in explicit.get(catalog, {}):
        return explicit[catalog][key]
    if PLACEHOLDER.search(key):
        return None
    en, fr = web["en-US"], web["fr-FR"]
    if catalog == "categories":
        # An item wins over a group heading of the same name ("Home" is both).
        for suffix_ok in (lambda w: w.split(".")[-1] != "heading", lambda w: True):
            for web_key in en:
                if web_key.startswith("Categories.") and suffix_ok(web_key) \
                        and web_key.split(".")[-2 if web_key.endswith(".heading") else -1] == key:
                    return web_key
        return None
    for web_key, text in en.items():
        if "{" not in text and "<" not in text and norm(text) == norm(key):
            return web_key
    ours = entry.get("localizations", {}).get("fr", {}).get("stringUnit", {}).get("value")
    if ours:
        for web_key, text in fr.items():
            if "{" not in text and "<" not in text and norm(text) == norm(ours):
                return web_key
    return None


def unit(value: str, state: str) -> dict:
    return {"stringUnit": {"state": state, "value": value}}


def plural(values: dict[str, str], state: str) -> dict:
    return {"variations": {"plural": {cat: unit(v, state) for cat, v in values.items()}}}


def main() -> int:
    args = [a for a in sys.argv[1:] if not a.startswith("--")]
    flags = {a for a in sys.argv[1:] if a.startswith("--") and "=" not in a}
    need = next((a.split("=", 1)[1] for a in sys.argv[1:] if a.startswith("--need=")), None)
    if len(args) != 1:
        sys.exit(__doc__)
    web = load_web(Path(args[0]))
    explicit = json.loads(MAP_FILE.read_text(encoding="utf-8")) if MAP_FILE.exists() else {}
    manual = {
        code: json.loads((MANUAL_DIR / f"{code}.json").read_text(encoding="utf-8"))
        for code in LOCALES.values() if (MANUAL_DIR / f"{code}.json").exists()
    }

    catalogs = {n: json.loads(p.read_text(encoding="utf-8")) for n, p in CATALOGS.items()}
    problems: list[str] = []
    todo: dict[str, str] = {}
    counts = {code: {"web": 0, "manual": 0, "missing": 0} for code in LOCALES.values()}
    needed: dict[str, list[str]] = {code: [] for code in LOCALES.values()}

    for name, catalog in catalogs.items():
        for key, entry in catalog["strings"].items():
            if entry.get("shouldTranslate") is False:
                continue
            is_plural = any("variations" in l for l in entry.get("localizations", {}).values())
            web_key = None if is_plural else web_key_for(name, key, entry, web, explicit)
            if web_key is None:
                todo[key] = name
            for locale, code in LOCALES.items():
                localizations = entry.setdefault("localizations", {})
                value = web.get(locale, {}).get(web_key) if web_key else None
                # The web app's files fall back to English for what nobody has translated yet.
                # That is a gap, not a translation, and it is filled by hand instead.
                if value and norm(value) == norm(web["en-US"].get(web_key, "")) and key not in SAME_EVERYWHERE:
                    value = None
                if value and placeholders(value) == placeholders(key) and "{" not in value:
                    localizations[code] = unit(value, "translated")
                    counts[code]["web"] += 1
                    continue
                hand = manual.get(code, {}).get(key)
                if hand is None:
                    counts[code]["missing"] += 1
                    needed[code].append(key)
                    continue
                counts[code]["manual"] += 1
                if is_plural:
                    wanted = PLURAL_CATEGORIES[code]
                    if not isinstance(hand, dict) or sorted(hand) != sorted(wanted):
                        problems.append(f"{code}: {key!r} needs plural forms {wanted}")
                        continue
                    for text in hand.values():
                        if placeholders(text) != placeholders(key):
                            problems.append(f"{code}: placeholders differ in {key!r}: {text!r}")
                    localizations[code] = plural(hand, "needs_review")
                else:
                    if not isinstance(hand, str) or placeholders(hand) != placeholders(key):
                        problems.append(f"{code}: placeholders differ in {key!r}: {hand!r}")
                        continue
                    localizations[code] = unit(hand, "needs_review")
            entry["localizations"] = dict(sorted(entry["localizations"].items()))

    if "--canon" in flags:
        # A fixed numbering of every translatable string — those with no web match first — so a
        # translator can answer `index|text` without repeating the English.
        rest = [
            key for catalog in catalogs.values() for key, entry in catalog["strings"].items()
            if entry.get("shouldTranslate") is not False and key not in todo
        ]
        print(json.dumps([*todo, *rest], indent=1, ensure_ascii=False))
        return 0
    if "--todo" in flags:
        print(json.dumps(todo, indent=2, ensure_ascii=False))
        return 0
    if need:
        # What still has no translation in this language, one `index|English` line each — the
        # list a translator works down.
        for index, key in enumerate(needed[need]):
            print(f"{index}|{key}")
        return 0

    for code, count in counts.items():
        print(f"{code:8} web {count['web']:3}  hand-translated {count['manual']:3}  missing {count['missing']:3}")
    for problem in problems:
        print("PROBLEM", problem)

    if "--check" not in flags:
        for name, path in CATALOGS.items():
            path.write_text(json.dumps(catalogs[name], indent=2, ensure_ascii=False) + "\n", encoding="utf-8")
    return 1 if problems or any(c["missing"] for c in counts.values()) else 0


if __name__ == "__main__":
    sys.exit(main())
