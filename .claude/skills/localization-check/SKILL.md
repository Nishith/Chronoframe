---
name: localization-check
description: Check Chronoframe's German localization after changing user-visible text (SwiftUI views, AppKit controls, error messages, Core display strings, plurals). Use before committing any change that adds or edits user-facing copy, or when asked to audit or fix German strings.
---

# Localization check

Chronoframe ships English and German. App copy is in `ui/Sources/ChronoframeApp/Resources/Localizable.xcstrings`; Core and AppCore copy is in `LocalizableCore.xcstrings`, looked up with `CoreL10n.text`. There is no native German reviewer: the check script and model review are the only gate.

## Rules while writing copy

- SwiftUI string literals localize automatically. Plain `String` values, interpolated sentences and AppKit controls do not.
- Look up a template containing `%@` first (`AppLocalization.format`), then fill it in. Never look up an already-interpolated sentence.
- A count before a plural noun needs a complete singular phrase: use `TimelinePlurals`/`PluralPhrases.swift` (App) or `CorePlurals.swift` (AppCore). Never append an English "s".
- Keep user paths, names, persisted identifiers and diagnostic prefixes verbatim.
- Never delete a catalog key that exists on `origin/main`: retire it by leaving it in place.
- Never add a punctuation-only key (for example a lone em dash): it breaks the SwiftPM build while the Xcode build and this check still pass.

## Run the check

```bash
xcodebuild -project ui/Chronoframe.xcodeproj -scheme Chronoframe -configuration Debug -derivedDataPath .tmp/ChronoframeDerivedData -destination "platform=macOS,arch=arm64" CODE_SIGNING_ALLOWED=NO SWIFT_EMIT_LOC_STRINGS=YES build
python3 script/check_german_localization.py --baseline-ref origin/main --stringsdata-directory .tmp/ChronoframeDerivedData/Build/Intermediates.noindex/Chronoframe.build/Debug/ChronoframeApp.build/Objects-normal/arm64
script/swift_local.sh test GermanLocalizationTests
```

Also run `script/swift_local.sh build`, because only the SwiftPM build catches a malformed catalog key.

The baseline comparison fails on any change to an existing entry other than German. If you meant to change an English value, name that key and check that its German still fits:

```bash
python3 script/check_german_localization.py --baseline-ref origin/main --allow-source-change 'KEY'
```

Repeat the option for more keys, or put them one per line in a file and pass `--allow-source-change-file PATH`. List only keys you changed on purpose: a listed key that did not change fails, and a removed key always fails.

## Fixing gaps

Add the German value to the matching catalog. Match the existing register (informal "du", plain, reassuring), and for plurals give the case-correct phrase ("1 geplante Datei", "von 1 geplanten Datei"). Report each key you added with its English and German text so the owner can skim them.
