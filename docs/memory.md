# Memory

Memory is what an agent learned about working — including things not yet verified. It is
not knowledge. Knowledge lives in the human vault and a person decides what goes there.

## Folders

The lifecycle field is authoritative. A folder is physical placement, not status.

| Folder | Holds | Written by |
|---|---|---|
| `<runtime>-handoff/` | A mirror of that runtime's local agent memory | the sync script — do not edit by hand |
| `shared/` | Durable memory common to all runtimes, verified | explicit human or agent move |
| `project/` | Reusable memory from one project | explicit move |
| `candidate/` | Not yet known to be worth keeping | explicit move |
| `archive/` | Low use, deliberately not deleted | explicit move |

## Runtime stores

Fresh vaults must explicitly enable native stores in memory-policy.json. See [hardening](hardening.md#native-memory-policy). Existing schema-2 vaults retain their former default on migration.

- Claude's primary project is chosen by the newest memory file, or explicitly by
  `-MemoryProject`. The directory name is stored in `MirrorRoot/memory-project.txt`; an
  explicit empty value clears the pin. `Report` shows the selection without changing it.
- The primary Claude store keeps the established cross-machine namespace. Each non-primary
  local project is reconciled under `claude-handoff-archive/<machine>/<project>/`, including
  its own index. These archives are not automatically loaded into the primary project.
- Codex's recursive `memories/` Markdown tree is reconciled under
  `codex-handoff/<machine>/`. `.git` and received `claude-handoff*` trees are excluded.
  Only the current machine's subtree is used. This preserves native indexes without
  pretending they are portable cross-machine instructions.
- All stores use the same three-way comparison, normalization and conflict preservation.
  A removed local file is restored; a missing native store is not created just to import it.
- The lifecycle counters below cover schema-bearing shared memories. Native Codex exports
  and preserved non-primary Claude archives are excluded from those counters.

The public tool does not select shared records for session context or run a
shared-memory writer. Copying a Markdown record is not proof that a runtime consumed it.

## Memory library and Recall

After Initialize, start at `memory/library/README.md` in your AI vault. Follow the topics
to individual reading notes. In the Collaboration topic, connect each note to the relevant
heading in `user-rules.md` and to the original evidence. Add a link from the rule back to
its topic or note when the example helps explain how to apply it.

Put searchable reading notes directly in `memory/library/notes/`. Start each note with:

```yaml
---
type: library-reading
---
```

From the installed vault root:

```powershell
.\sync-ai-shared.ps1 -Mode Recall -VaultRoot . -Query "sample checklist" -Limit 3
```

All whitespace-separated terms must occur in the title or body, ignoring case.
The results show the title, score and vault-relative path. Open that note and follow its
links when the original evidence or current rule matters. An empty result means no match.
Recall reads tagged notes on demand. It creates no index and runs no hooks or sync.
Archive and native mirrors stay outside the search. Notes marked as archived,
superseded, retired, rejected, or awaiting acceptance are also excluded.

## The constraint that catches everyone

**Only the mirrored folder is auto-loaded.** An agent runtime loads memory from one flat
local folder. Memory in any other folder is invisible until something explicitly reads it.

So moving a memory into `shared/` or `project/` is not filing it. It is **removing it from
what the agent sees**. Both may be what you want — just know which one you are doing, and
leave a pointer in the entry document when you move something.

Not knowing this produces the worst version of the mistake: "I organized my memory and the
agent got worse", with no obvious connection between the two.

## How to work with the person is not memory

A runtime's memory is loaded only by the runtime that wrote it. A correction such as "stop
asking me to confirm every step" written into Claude's memory never reaches Codex, and it
is gone again when the person signs in with another account. The memory still exists in
the mirror; nothing loads it.

So rules about working with this person go in the AI vault's `user-rules.md`, which every
runtime is told to read at session start (`-Mode Initialize` seeds it and never overwrites
it). Corrections are edited there when they are made, not saved to memory and moved later.

| What | Where |
|---|---|
| How agents should work with this person | `user-rules.md` in the AI vault |
| What is known and decided | the human vault |
| What one runtime learned and has not verified | that runtime's memory, mirrored here |

## Do not hand-edit the mirror

The mirrored folder is kept in step with local agent memory by a three-way comparison. Edit
both sides and you get a conflict, which by design stops that file until a human resolves
it. Fix the local copy and let the next sync carry it.

## Index files

- `MEMORY-<machine>.md` — one index per machine.
- **Never create an unnamed shared `MEMORY.md`.** Two machines will overwrite each other
  every session, and the result still looks like a valid index.
- The sync never pulls another machine's index.

## Two questions, two fields

A memory answers two independent questions, and it took a while to notice they were being
crammed into one field:

| Question | Field |
|---|---|
| How much is this worth **to the agent**? | `status` |
| Has it crossed into **what the person knows**? | `promotedTo` |

They do not line up end to end. A durable memory can be promoted and still be durable; a
promoted one does not stop having a lifecycle. Answering both with `status` meant promotion
erased where the memory sat, which is why they are separate now.

## Lifecycle

```
capture -> candidate -> active -> verified -> durable
                            |
                        archived
```

| Status | Means |
|---|---|
| `candidate` | Might be worth keeping, undecided |
| `active` | Currently true and in use |
| `verified` | Confirmed against evidence |
| `durable` | Worth keeping long term |
| `archived` | Low use, kept anyway |

Rules that make the states mean something:

- **Reaching `verified` requires named evidence** — a path, a commit, test output, an
  incident. Inference is not evidence.
- **Nothing is auto-deleted.** `archived` means kept, not removed.
- **Deletions do not propagate.** A memory missing locally is restored from the archive.
  Retiring one should be deliberate.

## Promotion

`promotedTo` holds the path in the human vault where the finding landed. Absent means not
promoted — there is no value to write for "no".

- **A person sets it, never an agent.** It names a destination only a person knows, which
  is also why nothing migrates it for you.
- **It requires evidence too.** [candidates.md](candidates.md) already demands a verified
  finding before anything is promoted, so a promotion claim with an empty `evidence` list
  is counted the same way a bare `verified` is.
- **The route is [candidates.md](candidates.md)**, not a status change: a finding goes to
  `candidates/`, a person approves it, it lands in the human vault, and only then does
  `promotedTo` get written.

**`status: promoted` is the old spelling.** It still gets evidence-checked, and the log
lists it under *Legacy promoted status* until you migrate it — see
[upgrading.md](upgrading.md).

## Why any of this is counted

The evidence counter accepts named references in inline or block lists. A verified
shared-memory extension record may instead name a nonempty `source_ref`; this only checks
that evidence is recorded, not that its contents are true. No record is rewritten.

Every sync counts statuses, lists entries missing the field, lists entries claiming a
status or a promotion with an empty `evidence` list, and counts promotions. The runtime
enforces none of it, so without the counts these would quietly become metadata nobody
updates. The evidence count in particular was missing for a long time, which left the rule
deciding whether a status means anything as the one rule with nothing watching it — see
[evolution.md](evolution.md) on why that is the same as not having the rule.
