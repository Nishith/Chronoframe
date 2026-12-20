# NAS Assessment And Remote Copy

Feature notes for coding agents, moved out of `AGENTS.md` so they load only when needed. The safety invariants in `AGENTS.md` still govern; where this note and an invariant disagree, the invariant wins.

- `NASCapability.isEnabled` gates the NAS Library workspace: false in release builds, and in DEBUG only with `CHRONOFRAME_ENABLE_NAS=1`. The remote copy policy is **not** gated by it (INV-28).
- Assessment (`NASAssessmentScanner`, `NASAssessmentStore`) is read-only on the library and keeps its state under Application Support `nas/` (INV-27).
- Remote copy policy: `NASVolumeClassifier` and `NASRemoteCopyPolicy` decide what a destination is; `NASCopyDestinationQualifier` with `NASCopyDestinationRefusal` / `NASDeduplicateFolderRefusal` produce the plain-language refusals.
- Requirements, gates and ADRs are in `docs/NAS_REQUIREMENTS.md`. `ChronoframeNASProbeTool` is local-only qualification evidence, not a CI dependency.
