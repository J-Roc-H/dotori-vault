# Synthetic-user evaluation — 2026-12-20

## Scope and evidence

A Korean synthetic-persona panel (10 people, sampled from the Paldo MCP / NVIDIA
Nemotron-Personas-Korea dataset) read the public README and quickstart only. The
situations were assigned assumptions: three multiple-PC users, three existing Git
users, two single-PC dual-runtime users, two policy-sensitive users. Responses shared
one model context; these were not ten independent human interviews. No actual usage,
market conversion, permission enforcement or security outcomes can be inferred.

Source blobs: README `964cddcd10e51b03580e5cfe41542b1637a44a7d`;
quickstart `fcf0e9663c4d64f343ed6253cba114583d1b65c7`.
Ten responses, 20 evidence quotes (19 exact, one single-wrap match on offline
revalidation). The original strict mismatch was retained. One subscription-backed
Codex CLI call, 39,521 input + 4,654 output tokens. No extra API or rerun.

## Disposition of feedback

| Panel | Finding | Disposition |
|---|---|---|
| P1 | Conversion is attractive; manual copying / missing files may block installation. | Copy and migration instructions clarified; missing-file/installation diagnosis remains an implementation test. |
| P2 | Conflict detection is not recovery; concern about normalization. | Added conflict recovery demo, retained BOM/CR-only memory comparison. Verify trailing spaces / Hangul composition in follow-up. |
| P3 | Expected session continuation; native memory differs by runtime. | Clarify boundary and link memory guide; no claim of portable live sessions. Test actual offline replication separately. |
| P4 | Git already works; runtime-internal paths can change. | Keep honest alternative guidance; test unknown or changed native paths, fail safely. |
| P5 | Existing Git is preferable without replication completeness guarantees. | Keep no-replication-guarantee warning; test partial/delayed copies and cloud conflict shapes. |
| P6 | Converted tool lists do not demonstrate enforced permission equivalence. | Separate representation from enforcement. Verify actual runtime restrictions and unsupported field behavior before making claims. |
| P7 | Single-PC value was hidden. | README now has single-PC and multiple-PC entry paths; isolated single-PC demo. |
| P8 | Existing shared/local rules migration and initial download steps unclear. | Added ZIP/clone choices, safe migration and backups. |
| P9 | Could sync inappropriate content; deletion may restore it. | Document native archive scope and revocation limitation. Content allowlist / retirement tests remain open. |
| P10 | Hook approval scope and mutable scripts in a synced folder. | Avoid blanket approval advice; review commands, do not claim integrity protection. Verify actual approval scope and target-change behavior in isolated test. |

## Verification performed

On a Windows PowerShell 5.1 machine, public implementation blob
`f7ef4b4715f1e7b703d40cf5d167bade4b7e222d`, temporary directories and synthetic sources:

- Single-PC Initialize and Sync: skill source and both runtime copies had identical SHA-256
  hashes before and after an edit; new common rule appeared in Codex AGENTS.md; Claude
  CLAUDE.md referenced the shared rules file. No real runtime consumed the test rules.
- Two-machine scratch demo: divergent edits remained on both sides after conflict; human
  resolution kept both; all three memory copies converged to the same hash; final
  conflict count zero. Duplicate machine key rejected.
- The hook check wording change is informational; no permission or sync algorithm was
  changed. Actual approval, activation, and network replication were not tested.

## Remaining validation work

- **High — Security:** synthetic allowlist/withdrawal (no sensitive fixture copied,
  deleted content not silently restored under an explicit retirement policy); hook
  scope and script change handling; safe behavior on changed native-store layout.
  Current software does not promise these properties.
- **High — Adoption:** preflight missing dependency/file cases, existing source name
  collisions, runtime-level agent permission semantics; test with non-author users.
- **Medium — Transport:** partial/delayed arrival, off-line edits and service-specific
  conflicts, with an actual second physical PC; compare against Git alternative.
- **Medium — Memory:** edge cases for Hangul normalization and meaningful Markdown
  whitespace; verify byte preservation and safe rollback without broadening normalization.

Synthetic feedback is an input to QA and documentation, not release acceptance.
