# Verify my archive (B9) — blocked items

Format: `docs/plan/next-half/AGENT_RULES.md` "Blocked items". Only Nishith marks an item resolved.

### B-1 — G2 app check not run (no screen-control approval)
- **WP:** G2
- **Command:** computer-use `request_access` for `com.nishith.chronoframe` (DEBUG build `.tmp/ChronoframeDerivedData/Build/Products/Debug/Chronoframe.app`, launched with `CFFIXED_USER_HOME=/private/tmp/gvf-appcheck/home` on 12 synthetic PNGs in `/private/tmp/gvf-appcheck/Archive`)
- **Error:** "No response to the app access request within the time limit, and its approval card has closed." (owner working over Remote Control)
- **Tried:** one request with a message to the owner; the card timed out. No retry without the owner.
- **Options:** 1) Owner approves screen control in a later session and the orchestrator captures the four states (not tracked, tracked, flipped byte found, CSV). 2) Owner runs the same steps by hand and drops screenshots in `evidence/`.
- **Recommendation:** Option 1: rerun the app check before merge; fixtures and launch line are ready.
- **Status:** open
