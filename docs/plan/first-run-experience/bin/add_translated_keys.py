#!/usr/bin/env python3
"""Add keys with English and German values to an Xcode String Catalog.

usage: add_translated_keys.py <catalog.xcstrings> <strings.json> [--allow-reformat]

strings.json: a JSON array of {"key": "<English string exactly as in code>", "de": "<German>"}.
- A key that is missing is added with extractionState "manual", an English stringUnit equal
  to the key and a German stringUnit, both "translated".
- A key that exists without German gets the German stringUnit added.
- A key that already has German is left untouched (reported as "kept").
- Nothing is ever deleted or renamed.
Refuses an entry whose printf placeholders (%@, %lld, %1$@ ...) differ between key and German.
Keeps the file's own JSON layout (Xcode's "key" : value or Python's "key": value, detected by
round-trip) and its key order: a new key is inserted before the first existing key that sorts
after it, case-insensitively. Refuses to write if neither layout reproduces the untouched file
byte for byte (so the diff stays limited to the new keys), unless --allow-reformat is given.
Prints counts and exits 0 on success.
"""
import json, re, sys

args = [a for a in sys.argv[1:] if not a.startswith("--")]
allow_reformat = "--allow-reformat" in sys.argv[1:]
if len(args) != 2:
    sys.exit(__doc__)
catalog_path, strings_path = args

PLACEHOLDER = re.compile(r"%(?:\d+\$)?(?:@|lld|ld|d|f|\.\d+f|s)")


def dump(obj, separators):
    return json.dumps(obj, ensure_ascii=False, indent=2, separators=separators) + "\n"


def kinds(text):
    return sorted(re.sub(r"\d+\$", "", p) for p in PLACEHOLDER.findall(text))


with open(catalog_path, encoding="utf-8") as f:
    original = f.read()
catalog = json.loads(original)
layout = next((s for s in ((",", " : "), (",", ": ")) if dump(catalog, s) == original), None)
if layout is None and not allow_reformat:
    sys.exit(
        f"refusing to write {catalog_path}: this script's JSON layout differs from the file's, "
        "so the whole file would be rewritten. Re-run with --allow-reformat only if that is intended."
    )

with open(strings_path, encoding="utf-8") as f:
    entries = json.load(f)

strings = catalog.setdefault("strings", {})
added = filled = kept = 0
for entry in entries:
    key, german = entry["key"], entry["de"]
    if not key or not german:
        sys.exit(f"empty key or German value: {entry!r}")
    if kinds(key) != kinds(german):
        sys.exit(f"placeholder mismatch for key {key!r}: German is {german!r}")
    unit = {"stringUnit": {"state": "translated", "value": german}}
    if key not in strings:
        value = {
            "extractionState": "manual",
            "localizations": {
                "de": unit,
                "en": {"stringUnit": {"state": "translated", "value": key}},
            },
        }
        items = list(strings.items())
        index = next((i for i, (k, _) in enumerate(items) if k.casefold() > key.casefold()), len(items))
        items.insert(index, (key, value))
        strings.clear()
        strings.update(items)
        added += 1
    elif "de" not in strings[key].get("localizations", {}):
        strings[key].setdefault("localizations", {})["de"] = unit
        filled += 1
    else:
        kept += 1

with open(catalog_path, "w", encoding="utf-8") as f:
    f.write(dump(catalog, layout or (",", " : ")))
print(f"{catalog_path}: added {added}, German filled {filled}, kept {kept}")
