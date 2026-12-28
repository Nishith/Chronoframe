# Release 2.1: store and site text

**Status: proposal (2026-12-28), for the owner to accept. Nothing here is published.** `docs/APP_STORE_METADATA.md` and `site/` are unchanged.

Before using any of it:

- Version 2.0 is what the Mac App Store has. This text describes 2.1. Publish it on release day, not before: a push to `main` that touches `site/**` deploys the site.
- The German text has had no review by a native speaker.
- The German claim depends on the cut-off German text being fixed in this release (planning #118, #123, #125). Check those before submitting.
- One optional line says every file found is accounted for. It is marked **pending #127**. Leave it out unless that fix is in the build.

## (a) Mac App Store description

Based on the description in `docs/APP_STORE_METADATA.md`. Limit: 4,000 characters in each language. The counts below include spaces and line breaks.

### English

<!-- description-en:begin -->
```text
Chronoframe brings scattered photos and videos into a clean, dated library, then helps you review duplicates and reclaim space. Nothing is copied or moved to the Trash until you approve it.

ORGANIZE
Choose one or more source folders and a destination, select a date-based layout, and preview the plan. Chronoframe reads dates from photo and video metadata, filenames, and file dates, and flags uncertain dates for review. Your source files are only read: never moved, renamed, edited, or deleted.

FIX CAMERA CLOCK
Was a camera's clock wrong? Before you copy, shift the dates of those photos by the same amount, or give them one day. You see each old and new date and folder first. The photo files are never changed.

GOOGLE TAKEOUT DATES
A Google Takeout export keeps capture dates in .json files beside the photos. When that date is more than a day from the date Chronoframe found, it is offered on that photo. Nothing changes until you choose it. The .json file is copied beside its photo. Unzip all parts of the export into one folder first.

IMPORT FROM APPLE PHOTOS
Import copies of selected original photos and videos into your organized destination. Chronoframe reads and exports from Photos; it never changes or deletes anything in your Photos library.

WATCHED FOLDERS
Register source folders and see an estimate of new items. Review each import before it runs.

DEDUPLICATE
Find exact photo and video copies by content, plus similar photos, bursts, RAW+JPEG pairs, and Live Photo pairs. Optional similar-video matching helps you review re-encodes and resizes. Compare, choose keepers, and approve which files move to the macOS Trash. Chronoframe does not permanently delete them.

PROTECTED FOLDERS
Protect folders inside the one you are cleaning up. Deduplicate never moves a file in a protected folder to the Trash. If a protected folder can't be checked, removal pauses until you fix or remove it.

VERIFY
Check an archive folder for photos and videos that changed or went missing since Chronoframe last recorded them. Verify only reads the folder. Restore a file from your own backup. It cannot tell whether a file was already damaged before you started tracking.

SAFE BY DESIGN
• Preview before copying or trashing.
• Existing destination files are not overwritten; name collisions get distinct names.
• Copies are verified by default.
• Pair and sidecar handling protects kept companions.
• History keeps receipts and supports content-verified undo. Trashed items can be restored while they remain in the Trash unchanged.
• Interrupted work is reconciled on relaunch, with clear guidance when a drive or manual step is needed.

PRIVATE
Your media is processed on your Mac and is never uploaded by Chronoframe. There is no Chronoframe account, advertising, analytics, or tracking. Importing iCloud-only originals may require macOS to download them from your own iCloud account. Purchase and restore verification use Apple's App Store services.

FREE TO TRY
Download free. Organize 500 files and move 100 duplicates to the Trash, cumulatively per Apple Account on each Mac. Scanning, previews, duplicate review, Verify, and History are free and unlimited. One $14.99 US lifetime unlock removes the limits, with Family Sharing and no subscription. Undo and Restore never need a purchase and return the corresponding allowance. Restore Purchases is in Settings → License. Reorganizing an existing destination requires the unlock.

LANGUAGES
English and German.

REQUIREMENTS
macOS 14.0 or later. Apple Silicon and Intel. Local organizing, duplicate review, and History work offline.
```
<!-- description-en:end -->

Character count: **3,597** of 4,000.

Optional line, **pending #127**. It goes at the end of the ORGANIZE paragraph (+88 characters):

> After a copy, Chronoframe says whether every photo and video it found is accounted for.

### Deutsch

<!-- description-de:begin -->
```text
Chronoframe bringt verstreute Fotos und Videos in eine übersichtliche, nach Datum geordnete Mediathek und hilft dir dann, Duplikate zu prüfen und Platz zu schaffen. Ohne deine Zustimmung wird nichts kopiert oder in den Papierkorb gelegt.

ORGANISIEREN
Wähle einen oder mehrere Quellordner und ein Ziel, bestimme eine Ordnerstruktur nach Datum und sieh dir den Plan an. Chronoframe liest das Datum aus Metadaten, Dateinamen und Dateidaten und markiert unsichere Daten zur Prüfung. Deine Originaldateien werden nur gelesen: nie verschoben, umbenannt, bearbeitet oder gelöscht.

KAMERAUHR KORRIGIEREN
Lief die Uhr einer Kamera falsch? Verschiebe vor dem Kopieren die Daten dieser Fotos um dieselbe Zeitspanne oder lege einen gemeinsamen Tag fest. Vorher siehst du altes und neues Datum und den Ordner. Die Fotodateien selbst werden nie verändert.

GOOGLE-TAKEOUT-DATEN
Ein Google-Takeout-Export speichert das Aufnahmedatum in .json-Dateien neben den Fotos. Weicht es mehr als einen Tag vom gefundenen Datum ab, wird es beim Foto vorgeschlagen. Erst wenn du es wählst, ändert sich etwas. Die .json-Datei wird neben ihr Foto kopiert. Entpacke vorher alle Teile des Exports in einen Ordner.

AUS APPLE FOTOS IMPORTIEREN
Importiere Kopien ausgewählter Originalfotos und -videos in dein Ziel. Chronoframe liest und exportiert nur; in deiner Fotos-Mediathek wird nichts geändert oder gelöscht.

ÜBERWACHTE ORDNER
Füge Quellordner hinzu und sieh eine Schätzung neuer Dateien. Jeden Import prüfst du, bevor er läuft.

DUPLIKATE ENTFERNEN
Finde identische Fotos und Videos anhand ihres Inhalts sowie ähnliche Fotos, Serienaufnahmen, RAW+JPEG-Paare und Live-Photo-Paare. Auf Wunsch findet Chronoframe auch ähnliche Videos. Vergleiche, wähle, was bleibt, und bestätige, welche Dateien in den Papierkorb kommen. Chronoframe löscht sie nicht endgültig.

GESCHÜTZTE ORDNER
Schütze Ordner innerhalb des Ordners, den du aufräumst. Dateien in einem geschützten Ordner werden beim Entfernen von Duplikaten nie in den Papierkorb gelegt. Lässt sich ein geschützter Ordner nicht prüfen, pausiert das Entfernen.

ÜBERPRÜFEN
Prüfe einen Archivordner auf Fotos und Videos, die sich seit der letzten Erfassung verändert haben oder fehlen. Der Ordner wird nur gelesen. Eine Datei stellst du aus deinem eigenen Backup wieder her. Ob eine Datei schon vor der Erfassung beschädigt war, lässt sich nicht erkennen.

SICHERHEIT
• Vorschau, bevor etwas kopiert oder in den Papierkorb gelegt wird.
• Vorhandene Dateien im Ziel werden nicht überschrieben; gleiche Namen werden unterschieden.
• Kopien werden standardmäßig überprüft.
• Zusammengehörige Dateien wie RAW+JPEG und Begleitdateien werden geschützt.
• Der Verlauf speichert Belege. Kopien lassen sich rückgängig machen, wenn ihr Inhalt noch stimmt. Dateien im Papierkorb lassen sich wiederherstellen, solange sie dort unverändert liegen.
• Unterbrochene Vorgänge werden beim nächsten Start geklärt.

DATENSCHUTZ
Deine Medien werden auf deinem Mac verarbeitet und von Chronoframe nie hochgeladen. Kein Chronoframe-Konto, keine Werbung, keine Analyse, kein Tracking. Für Originale, die nur in iCloud liegen, lädt macOS sie eventuell aus deinem eigenen iCloud-Account. Kauf und Wiederherstellung laufen über Apples App Store.

KOSTENLOS TESTEN
Der Download ist kostenlos. Organisiere 500 Dateien und lege 100 Duplikate in den Papierkorb, insgesamt je Apple Account und Mac. Scannen, Vorschau, Duplikatprüfung, Überprüfen und Verlauf sind kostenlos und unbegrenzt. Eine einmalige Freischaltung (14,99 $ in den USA) hebt die Grenzen auf, mit Familienfreigabe und ohne Abo. Rückgängigmachen und Wiederherstellen sind immer kostenlos und geben das Kontingent zurück. „Käufe wiederherstellen“ findest du in den Einstellungen unter „Lizenz“. Neu organisieren erfordert die Freischaltung.

SPRACHEN
Deutsch und Englisch.

VORAUSSETZUNGEN
macOS 14.0 oder neuer. Apple Silicon und Intel.
```
<!-- description-de:end -->

Character count: **3,897** of 4,000.

Optional line, **pending #127**. It goes at the end of the ORGANISIEREN paragraph:

> Nach dem Kopieren sagt Chronoframe, ob alle gefundenen Fotos und Videos erfasst sind.

## (b) Site additions

Each block shows the current text and the proposed text. Only the lines shown would change.

### Home page (`site/index.html`)

**1. Meta description**

Before:

```html
<meta name="description" content="Organize photos and videos into dated folders. Find duplicates, review what stays, and keep your source originals untouched. Try 500 files free on Mac. No subscription." />
```

After:

```html
<meta name="description" content="Organize photos and videos into dated folders, find duplicates, and check your archive for changed or missing files. Your source originals stay untouched. Try 500 files free on Mac. No subscription." />
```

**2. Line under the download button**

Before:

```html
<p class="hero-compatibility">macOS 14+ &middot; No uploads &middot; No subscription</p>
```

After:

```html
<p class="hero-compatibility">macOS 14+ &middot; English &amp; German &middot; No uploads &middot; No subscription</p>
```

**3. Feature notes: three more cards**

Before (the last card, then the end of the block):

```html
<article><p class="kicker">Similar video review</p><h3>Same recording. Another export?</h3>…</article>
</div>
```

After (the card stays; these follow it):

```html
<article><p class="kicker">Similar video review</p><h3>Same recording. Another export?</h3>…</article>
<article><p class="kicker">Fix Camera Clock</p><h3>The camera had the wrong date.</h3><p>Correct the date those photos are filed under before you copy. You see the old and new date first. The photo files are never changed.</p></article>
<article><p class="kicker">Google Takeout</p><h3>The date is in the .json file.</h3><p>When Google recorded a capture date more than a day from the one Chronoframe found, it is offered on that photo. You choose, one photo at a time.</p></article>
<article><p class="kicker">Verify</p><h3>Is everything still there?</h3><p>Check an archive folder for photos and videos that changed or went missing since you started tracking it. Verify only reads the folder. It is free.</p></article>
</div>
```

The three new cards have no links. Add links when `features.html` has matching sections.

**4. Trust list: one more item**

Before:

```html
<li><strong>Your library stays yours</strong><span>On-device processing. No photo uploads, tracking, or Chronoframe account.</span></li>
</ul>
```

After:

```html
<li><strong>Your library stays yours</strong><span>On-device processing. No photo uploads, tracking, or Chronoframe account.</span></li>
<li><strong>Folders you protect are left alone</strong><span>Deduplicate never moves a file in a protected folder to Trash. It pauses removal if it can’t check that folder.</span></li>
</ul>
```

**5. What is free**

Before:

```html
<li><strong>Unlimited</strong> scanning, preview, review &amp; History</li>
```

After:

```html
<li><strong>Unlimited</strong> scanning, preview, review, Verify &amp; History</li>
```

**6. Optional, pending #127.** A sentence for step 04, "Inspect History":

> After a copy, Chronoframe says whether every photo and video it found is accounted for.

### Compare page (`site/compare/index.html`)

Only Chronoframe's own list changes. No new claims about other apps, and the price table is untouched.

Before:

```html
<li><span class="check" aria-hidden="true">&#10003;</span><span class="g-text"><strong>Content-verified undo from History</strong>Every run writes a receipt. An undo checks files against that receipt first, so it only touches what still matches the run and never anything you added or changed afterward.</span></li>
</ul>
```

After:

```html
<li><span class="check" aria-hidden="true">&#10003;</span><span class="g-text"><strong>Content-verified undo from History</strong>Every run writes a receipt. An undo checks files against that receipt first, so it only touches what still matches the run and never anything you added or changed afterward.</span></li>
<li><span class="check" aria-hidden="true">&#10003;</span><span class="g-text"><strong>Protected folders</strong>Deduplicate never moves a file in a folder you protect to Trash.</span></li>
<li><span class="check" aria-hidden="true">&#10003;</span><span class="g-text"><strong>Verify your archive</strong>Check a folder for photos and videos that changed or went missing since you started tracking it. Verify only reads the folder.</span></li>
<li><span class="check" aria-hidden="true">&#10003;</span><span class="g-text"><strong>English and German</strong>The app follows your Mac’s language setting.</span></li>
</ul>
```
