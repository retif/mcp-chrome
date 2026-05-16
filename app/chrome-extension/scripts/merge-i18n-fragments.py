#!/usr/bin/env python3
"""Merge scripts/i18n-fragments/*.json into _locales/{en,zh_CN}/messages.json.

Fragment entry shape:
  "key": { "en": "...", "zh": "...", "desc": "...",
           "placeholders": ["NAME", ...] | "placeholder": "NAME" }

Chrome messages.json entry shape:
  "key": { "message": "...", "description": "...",
           "placeholders": { "name": { "content": "$1" }, ... } }
"""
import glob
import json
import os
import sys

ROOT = os.path.dirname(os.path.dirname(os.path.abspath(__file__)))
FRAG_DIR = os.path.join(ROOT, "scripts", "i18n-fragments")


def load(path):
    with open(path, encoding="utf-8") as fh:
        return json.load(fh)


def norm_placeholders(entry):
    ph = entry.get("placeholders")
    if ph is None and entry.get("placeholder"):
        ph = [entry["placeholder"]]
    return ph or []


def chrome_entry(text, desc, ph_names):
    e = {"message": text, "description": desc}
    if ph_names:
        e["placeholders"] = {
            name: {"content": f"${i + 1}"} for i, name in enumerate(ph_names)
        }
    return e


def main():
    merged = {}  # key -> fragment entry
    conflicts = []
    for path in sorted(glob.glob(os.path.join(FRAG_DIR, "*.json"))):
        frag = load(path)
        for key, entry in frag.items():
            if key in merged:
                prev = merged[key]
                if prev["en"] != entry["en"] or prev["zh"] != entry["zh"]:
                    conflicts.append(
                        f"{key}: {os.path.basename(path)} "
                        f"en={entry['en']!r}/{prev['en']!r} "
                        f"zh={entry['zh']!r}/{prev['zh']!r}"
                    )
                continue
            merged[key] = entry

    if conflicts:
        print("CONFLICTS (kept first occurrence):", file=sys.stderr)
        for c in conflicts:
            print("  " + c, file=sys.stderr)

    for locale, field in (("en", "en"), ("zh_CN", "zh")):
        mpath = os.path.join(ROOT, "_locales", locale, "messages.json")
        msgs = load(mpath)
        added = 0
        for key, entry in merged.items():
            ph = norm_placeholders(entry)
            new = chrome_entry(entry[field], entry.get("desc", ""), ph)
            if key in msgs:
                # only overwrite if different, but never clobber an existing
                # hand-authored key silently — report it
                if msgs[key].get("message") != new["message"]:
                    print(
                        f"  SKIP existing {locale}/{key} "
                        f"(existing={msgs[key].get('message')!r})",
                        file=sys.stderr,
                    )
                continue
            msgs[key] = new
            added += 1
        with open(mpath, "w", encoding="utf-8") as fh:
            json.dump(msgs, fh, ensure_ascii=False, indent=2)
            fh.write("\n")
        print(f"{locale}: +{added} keys -> {len(msgs)} total")

    print(f"merged {len(merged)} unique keys from fragments")


if __name__ == "__main__":
    main()
