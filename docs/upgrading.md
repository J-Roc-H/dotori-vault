# Moving an existing installation to this version

If you already run DOTORI, this page is the whole upgrade. If you are installing for the
first time, you want [the README](../README.md) instead — none of this applies to you.

The README describes a first install. Until now nothing described a second one, which is a
gap of the same kind as the others this project keeps finding: the documents covered the
beginning and not the middle.

**To stop doing this by hand,** run `tool\dotori-update.ps1 -VaultRoot "<your vault>"` once
on each PC. It keeps the settings that PC was installed with and updates itself from then
on. Read [what that trusts](hardening.md#7-automatic-updates) first. The rest of this page is
for upgrades by hand.

The changes below preserve existing memory files. New native-memory namespaces are
additive; no lifecycle or promotion field is migrated automatically.

## Add the memory library

Replace both tool files together and run `-Mode Initialize` once. Initialize creates
only missing library guides and preserves existing guides, reading notes and
`user-rules.md`. It does not move established memory into the library. Link an existing
rule to a topic when you want to bring its evidence into the new navigation.
See [Memory library and Recall](memory.md#memory-library-and-recall).

## Native-memory and rules additions

Replace both tool files together, then run `Report` before the first `Sync`. The manifest
stays at schema 2; old records remain usable. A genuinely divergent first pair is reported
as a conflict rather than overwritten.

Claude selection now uses the newest memory file rather than alphabetical project order.
Review `Primary Claude memory` in `Report`; use `-MemoryProject <directory>` to retain a
specific project. The local pin is remembered across hook runs. Other local Claude projects
and the native Codex Markdown tree receive separate machine-scoped namespaces, as defined
in [memory.md](memory.md). No other machine's native Codex index is imported.

Rule publication is opt-in by the presence of `source/codex-AGENTS.md` or
`source/claude-CLAUDE.md`. Existing Codex and Claude rules are backed up before replacement;
delete that shared source if publication is not wanted.
The tool does not ship the author's rules.

Atomic document writes no longer fall back to in-place copying. An unsupported filesystem
or locked target now fails visibly and preserves the original. Resolve the lock or use a
filesystem supporting atomic replacement before retrying.

## Delivery: user rules, Antigravity plugin, install check

After replacing both tool files, run `-Mode Initialize` once — it leaves existing vault
files alone — and do what its closing *Install check* lists. Three things change:

- **Antigravity rules move.** They were written to `GEMINI.md` in your user folder, which
  Antigravity reads only as a directory rule, so it was not a global rule at all. They now go
  to `~/.gemini/config/plugins/dotori/` with your skills. The old `GEMINI.md` is reported and
  left in place: compare it with `source/antigravity-GEMINI.md`, then delete it yourself.
  Restart Antigravity and check `Customizations > Installed` lists `dotori`. If you passed
  `-AntigravityHome` explicitly, point it at Antigravity's config folder
  (`~/.gemini/config`), not your user folder.
- **Codex hooks need your approval.** If the check says a session hook waits for approval,
  open the Codex app, `Settings > Hooks > User config > Trust all`. Until then Codex skips
  the hook without telling you, so nothing syncs from Codex sessions.
- **`user-rules.md` can be delivered in full.** Add a line `{{USER_RULES}}` to
  `source/codex-AGENTS.md` and `source/antigravity-GEMINI.md`, and an `@` import to
  `source/claude-CLAUDE.md` — see [routing.md](routing.md). Edit `user-rules.md`, never the
  published copies.


---

## 1. The machine key is now the computer name

It used to be the account name. That satisfied half of what
[spec.md](spec.md) requires — stable across runs — and not the other half, distinct between
machines. Two machines signed in as the same account shared one manifest, one log and one
memory index, which is the failure per-machine naming exists to prevent, and it reported
nothing while it happened.

**What the first run does.** It finds your files under the old key and copies them to the
new one:

```
sync\sync-manifest-<account>.json   ->  sync\sync-manifest-<COMPUTER>.json
sync\sync-log-<account>.md          ->  sync\sync-log-<COMPUTER>.md
memory\claude-handoff\MEMORY-<account>.md -> MEMORY-<COMPUTER>.md
```

**Copies, not moves.** Deletions are never propagated here, and another machine may still
be running the old version and reading the old names. The stale copies are listed once in
the log under *Superseded per-machine files*. Delete them by hand **after every machine
sharing the vault has run this version at least once** — not before.

Your handoff read-state comes across with the manifest, so upgrading does not replay old
handoffs as new.

**If your two machines share a computer name**, pass `-MachineKey` on one of them with
something unique. You will not have to guess: the run stops with an error rather than
adopting the other machine's baseline.

## 2. Session hooks are written by `Initialize` only

They used to be rewritten on every `Sync` — which the `Stop` hook fires after *every turn*,
not once per session. Your `settings.json` was being round-tripped through a JSON serialiser
continuously.

Your existing hooks are unaffected and keep working; nothing needs doing. If you ever remove
one, run `-Mode Initialize` again to put it back.

---

## 3. `promoted` is no longer a lifecycle status

It used to be the last state after `durable`. That made promotion *replace* where a memory
sat in its own lifecycle: a durable finding accepted into the human vault stopped being
able to say it was durable. Two independent questions were sharing one field.

They are separate now:

| Question | Field |
|---|---|
| How much is this worth to the agent? | `status` — ends at `durable`, with `archived` off to the side |
| Has it crossed into human knowledge? | `promotedTo` — the path it landed at, or absent |

**Nothing rewrites your memories.** `promotedTo` names a destination in your human vault,
and no script can know where a given finding went. This is a migration you do by hand, and
there is no deadline.

**What the first run does.** It counts them and lists them under *Legacy promoted status*
in the log, and keeps applying the evidence rule to them — a `status: promoted` memory with
an empty `evidence` list is still reported. Dropping that check the moment the value left
the enum would have exempted exactly the memories the rule exists for.

**What to do with each one**, when you get to it:

1. Set `status` to what the memory actually is — usually `durable`.
2. Add `promotedTo: <path in your human vault>` with where the finding landed.
3. If you cannot find where it landed, that is worth knowing on its own. Leave the status
   as it is and deal with it when you next touch the file; nothing breaks meanwhile.

The count going to zero is the signal you are done. Until then the log tells you how many
are left, every run.

---

## Not an upgrade: what your folders are called

This section is here because the one above it is numbered and this is not. **There is
nothing to do here.** It is deliberately not step 4.

The repository now ships its starting skeletons as `vault_ai/` and `vault_human/`, and
documents the shape as a workspace holding two vaults:

```
<workspace>/
+-- <your ai vault>/       <- -VaultRoot points here
+-- <your human vault>/
```

**Your folder names are yours.** The script has never known the human vault exists and
still does not; `-VaultRoot` does not care what the folder is called or what sits beside
it. The repository needs generic words because it has to explain both sides to a stranger.
You are not a stranger to your own vault.

If yours are called `VAULT_AI` and `VAULT_JROC`, keep them. The second is a *better* name
than `vault_human` — it says whose it is, which is the one thing a personal vault should
say and the one thing a generic label cannot. The same goes for a vault that is not in a
cloud folder at all, or is called something that only makes sense to you. Renaming your
folders to match a repository is work with no payoff.

The one thing worth copying is the **shape**: two folders rather than one, so that moving
something across feels like the decision it is.

### If you rename anyway, read this first

With schema 3, Initialize is still required to update the local runner's vault path.
The direct vault hook advice below refers to legacy installations.

**Renaming your vault folder breaks every session hook that points into it.** That is not
a recoverable-by-syncing situation: the hook is what runs the sync, so a machine with a
broken hook cannot receive the fix. It has to be repaired on that machine, by hand.

So do it one machine at a time, and finish each before starting the next:

1. **Write down what you have.** On the machine, from your clone:

   ```powershell
   .\tool\sync-ai-shared.ps1 -Mode Report -VaultRoot "<current vault>" -MirrorRoot "<mirror root>"
   ```

   It writes nothing. Note the settings files it lists and the hook line it prints — that
   is what you are about to invalidate.

2. **Let the sync service settle.** Move or rename the folder, then wait for your sync
   client to finish. Renaming a synced folder can look to the service like deleting one
   tree and creating another; starting the next step mid-upload gets you a partial vault.

3. **Re-run `Initialize` on that machine**, pointed at the new path:

   ```powershell
   powershell -NoProfile -ExecutionPolicy Bypass -File "<new vault>\sync-ai-shared.ps1" `
     -Mode Initialize -VaultRoot "<new vault>"
   ```

   This rewrites the hook. It is the only step that repairs it.

4. **Delete the old hook entry** from each settings file the report named in step 1.
   `Initialize` adds the new one; it does not remove the stale one, so leaving it there
   means every session from now on starts by failing to run a script that is not there.

5. **Confirm before moving on.** Start a session and check that `sync\sync-log-<machine>.md`
   under the new path has a fresh timestamp. Only then do the next machine.

Until every machine is done you are running a split setup — some machines on the old path,
some on the new. That is survivable (they are different folders, so neither corrupts the
other) but they will not see each other's memory, so keep the window short.

---

## The upgrade, in order

Do one machine completely, confirm it, then do the next.

**1. Look first.** From your clone, pointed at your real vault:

```powershell
.\tool\sync-ai-shared.ps1 -Mode Report -VaultRoot "<your vault>" -MirrorRoot "<your mirror root>"
```

This writes nothing. Check that it names the machine key you expect and the settings files
you expect.

**2. Keep a way back.** The vault's git history lives outside the vault and already has
your current state; `.\tool\brain-git.ps1 log --oneline` will show it. If you want belt and
braces, copy `sync\` and `memory\` somewhere outside the vault first.

**3. Replace the two scripts in the vault** with the ones from this repository — the shim at
the vault root, the implementation in `scripts\`. Keep the shim's path exactly as it is for manual commands.
Legacy hooks use that path; schema 3 uses a local runner refreshed by Initialize.

**4. Copy `vault_ai\skills\wrapup\` into your vault's `skills\`** if you want the shipped finishing
routine. Skip it if you already have your own — it is generic on purpose and yours will be
better for your work.

**5. Review the schema 3 migration section below, then initialize each machine.**

```powershell
.\tool\sync-ai-shared.ps1 -Mode Initialize -VaultRoot "<your vault>" -MirrorRoot "<your mirror root>"
```

**6. Read the log.** `sync\sync-log-<COMPUTER>.md`. Expect:

| Line | What it should say |
|---|---|
| `Machine:` | your computer name, not your account name |
| `Memory:` | `conflicts 0` — an upgrade should not produce any |
| `Superseded per-machine files` | the old-key copies, listed once. Leave them for now |
| `unevidenced=N` | probably not zero, and that is fine — see below |
| `Handoffs older than 14 days` | probably not zero either |

**7. Then the next machine.** Same steps. Once every machine has run once, delete the
superseded copies the logs listed.

---

## The new counts will not be zero, and that is the point

Three counters exist now that did not before, and on an established vault they will find
things immediately:

- **`unevidenced`** — memories claiming `verified` or higher with an empty `evidence` list.
  The rule was always there; nothing checked it. Either name what you checked, or move them
  back to `active`. `active` is the honest resting place for something you have not verified,
  and there is no penalty for sitting in it.
- **Handoffs older than 14 days** — deleting one is the completion signal, so an old one is
  either forgotten or finished-and-left. Both make the next real handoff less believed.
- **Candidates waiting** — the promotion queue has a human gate, and nothing was reporting
  that the gate had not been used.

None of these are errors and none block a run. A first upgrade that surfaces a backlog is
the counters working, not the upgrade failing.

## Rolling back

Put the previous scripts back and run a sync. Nothing was deleted: the old-key files are
still there, the new-key files become the stale ones, and memory is untouched either way.
The git mirror has every state in between if you want a specific one —
`.\tool\brain-git.ps1 log --oneline` then `checkout`.


## Schema 3 migration

Before enabling the new hooks or relying on policy, read [hardening](hardening.md). Review and explicitly seal each skill on the author PC, migrate all machines using Initialize, and verify the local runner path. Do not edit the global execution policy.
