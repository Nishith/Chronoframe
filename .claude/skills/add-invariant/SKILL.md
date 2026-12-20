---
name: add-invariant
description: Add a new Chronoframe safety invariant or change how an existing one behaves (INV-NN in AGENTS.md), with its tagged test. Use when a change touches source read-only, no overwrites, Trash-only delete, receipts before mutation, revert hash checks, locking, dedupe plan rules, or any other INV-NN rule, or when a plan asks for a new invariant.
---

# Add or change a safety invariant

An invariant is a permanent promise. The definition of done is that `script/check_agents_invariants_have_tests.sh` passes with a tagged test that failed before the change, not that the code matches the description.

1. **Confirm it is a product decision.** Weakening an invariant needs the owner's explicit decision. Strengthening or adding one needs an accepted issue in `Nishith/chronoframe-planning` (not labelled `proposal`).
2. **Pick the id.** For a new invariant, use the next unused number after the highest `INV-NN` in `AGENTS.md`. Never renumber or reuse an id, including gaps such as INV-34.
3. **Write the rule** under `## Safety Invariants` in `AGENTS.md` as one bullet, `- **INV-NN:** …`, in the style of its neighbours: what is guaranteed, which type enforces it, and what happens on failure (fail closed). If a CI guard script enforces it, name the script.
4. **Write the test first.** Add or extend a test in the relevant `ui/Tests/…` target, put `// AGENTS-INVARIANT: NN` on the line above the test method, and run it to see it fail:
   ```bash
   script/swift_local.sh test SomeTestClass/testName
   ```
5. **Make the change.** In executor, revert, recovery or dedupe code, every changed line must trace to the invariant. No drive-by refactors.
6. **Prove it:**
   ```bash
   script/swift_local.sh test SomeTestClass
   script/check_agents_invariants_have_tests.sh
   ```
7. **Update the plain-language contract** in `docs/SAFETY_AND_RECOVERY.md` if users would notice the behaviour, and the relevant `docs/agents/*.md` note if it describes the mechanism.
8. Report the failing-first output, the passing run and the check script's exit code.
