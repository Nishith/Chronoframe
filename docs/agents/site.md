# Marketing Website

Feature notes for coding agents, moved out of `AGENTS.md` so they load only when needed. The safety invariants in `AGENTS.md` still govern; where this note and an invariant disagree, the invariant wins.

`site/` is a static GitHub Pages site (no framework/build step). `site/README.md` documents
preview, publishing, and the offer verification checklist. Run `python3 script/check_site.py`
for HTML/link/media checks; use `python3 script/preview_site.py` for a local preview with
MP4 byte-range support. `Check Website` runs on site PRs, including
`python3 script/test_site_release_gate.py`, which exercises the actual Pages validation
command against isolated publication states. `Deploy Site` runs `check_site.py --release`
before artifact upload and deployment. Run that release check immediately before
merging the publishing PR; it accepts verified proof or recorded explicit owner
approval for early website publication. Draft PR checks permit held work.
The owner approved publishing ahead of public V2 on 2026-10-18 (recorded in `site/assets/product-proof.json`). Asset checksums, approval and release observations live in
`site/assets/product-proof.json`. The self-hosted one-minute demo has native controls, WebVTT and
an HTML transcript; optional `site.js` adds chapter shortcuts. Keep playback user-initiated.
Keep visible pricing and JSON-LD in sync. Early website publication does not authorize
changing the submitted app or its storefront. Development requirements and features
can differ from the live App Store.
`site/quick-start.html` is the concise on-site Organize guide; keep its steps aligned
with public product docs. Support topic anchors (including `#purchases`) and the
homepage's linked full-size preview are native keyboard paths; preserve them.
