# DOTORI Vault

**One Markdown-based AI workspace for Claude Code and Codex on Windows — on one PC or across several, without requiring a Git remote.**

DOTORI gives Claude Code and Codex one source for skills and agent definitions, and
publishes them to the formats each runtime expects. It also keeps the shared vault
plain Markdown, keeps its local Git metadata *outside* the cloud-synced folder, and
stops on a real memory conflict instead of silently picking a winner.

No API. No database. No service. No daemon. No `.git` directory inside the synced vault.

[Try on one PC](docs/single-machine.md) ·
[Try two simulated PCs](docs/quickstart.md) ·
[Read the installation steps](#install-on-your-own-machine) ·
[Report a try or install](https://github.com/J-Roc-H/dotori-vault/issues/new?template=try-dotori.yml)

> **Windows and PowerShell 5.1 are required for the shipped implementation.**
> The vault format is documented separately, so another implementation can share it.

## Is DOTORI the right tool?

Choose the path that describes your setup:

- **One Windows PC, two AI tools:** use an ordinary local vault to publish shared skills
  and agent definitions to Claude Code and Codex. No cloud account or second PC is
  needed. [Try it with disposable files](docs/single-machine.md).
- **Several Windows PCs:** use a folder you already have permission to synchronize.
  DOTORI publishes the shared assets on each PC and stops on real memory conflicts.
  A Git remote is not required. [Try the two-machine demo](docs/quickstart.md).

Both paths use Windows PowerShell 5.1 and explicit opt-in sources for personal rules.
Neither is a session-transfer tool or a general-purpose synchronization service.

Choose [skillshare](https://github.com/runkids/skillshare) instead when you need broad
cross-platform runtime support, team distribution through Git repositories, MCP/plugin
management, a desktop interface, or its built-in skill audit. It supports far more agent
tools than DOTORI does and is the better general-purpose choice.

| Question | DOTORI | skillshare |
|---|---|---|
| Primary transport between machines | A folder you already sync | Git-managed source and pull/clone workflow |
| Shipped platform | Windows PowerShell 5.1 | Windows, macOS, Linux |
| Runtime coverage | Claude Code, Codex, selected Antigravity paths | Broad multi-tool coverage |
| Shared source | Plain Markdown vault | Managed configuration/source directory |
| Memory position | Conservative native-store reconciliation; real conflicts stop | Its README focuses on skills/resources rather than a DOTORI-style native-memory sync claim |
| Best fit | A Windows personal setup with Claude Code/Codex, local or approved synced folder | Most multi-tool, team, or Git-based setups |

This is a difference in constraints, not a security workaround. If one machine belongs to
an employer, both the synced folder and every file placed in it must comply with that
organization's policy. DOTORI does not inspect, filter, or authorize content for you.

## What it shares, and what it does not

~~~
                     shared Markdown vault
          agents  ·  skills  ·  explicit rule sources
                              |
              +---------------+----------------+
              |                                |
         Claude Code                         Codex
     Markdown agents/skills          TOML agents/skills
              |                                |
              +---------- synced folder -------+
                         work / home machines
~~~

| Asset | Current behavior |
|---|---|
| Skills | One sealed Markdown source publishes to Claude Code, Codex, and Antigravity's verified workspace skill path. Incomplete bundles are held. |
| Agent definitions | Claude Markdown definitions are the source; DOTORI converts only portable, unrestricted definitions to Codex TOML. Unsupported fields block conversion. Antigravity has no verified agent-definition convention, so DOTORI deliberately does not invent one. |
| Rules | Opt-in sources can publish to Claude `CLAUDE.md`, Codex `AGENTS.md` and an Antigravity global plugin (`~/.gemini/config/plugins/dotori/`); existing local rules are otherwise left alone. |
| Working with you | `user-rules.md` holds how agents should work with you. A rules source that carries a `{{USER_RULES}}` line receives its full text at every sync, so a correction given to one model reaches the others and survives an account change. Seeded once, never overwritten. |
| Claude memory | Opt-in native memory: the selected primary Claude store can be reconciled between machines with a three-way comparison. |
| Codex memory | When explicitly enabled, the native Markdown tree is preserved in a machine-scoped archive. DOTORI does **not** claim it becomes portable cross-runtime context. |
| Memory library | Browse topics in the AI vault, follow a note to its source, or search registered reading notes on demand with `-Mode Recall`. |

DOTORI does **not** sync conversation transcripts, resume an unfinished session, decide which
memory an agent should inject into context, or automatically merge a real conflict. It
keeps the environment and written state available; it does not make one agent's live
conversation magically continue in another.

For the exact store boundaries, see [docs/memory.md](docs/memory.md) and
[docs/multi-machine.md](docs/multi-machine.md).

## See it safely before installing

Start with the [single-PC demo](docs/single-machine.md) for one skill and one common rule.
The [two-machine quickstart](docs/quickstart.md) builds disposable runtime folders under your temporary
directory. It demonstrates, in roughly ten minutes:

1. `-Mode Report` resolving paths without writing anything.
2. A Markdown Claude agent becoming a Codex TOML agent.
3. A second machine receiving the shared state.
4. A deliberate memory conflict preserving the two versions, then a manual resolution and resync.

Nothing in that walkthrough touches a real vault, runtime settings file, or runtime
directory. Every path is redirected explicitly.

## Install on your own machine

Install Claude Code, Codex, or both first. Download this repository using GitHub's
**Code → Download ZIP**, or clone it if Git is available. Extract it to a local folder.
For one PC, an ordinary local vault such as `$env:USERPROFILE\dotori-vault` is sufficient.
Review the [existing rules migration guide](docs/single-machine.md#bringing-your-own-rules)
before adding shared rule sources. DOTORI will not fabricate their settings files,
because creating a configuration a runtime has never written is unsafe.

**1. Inspect the exact targets first.** This mode is read-only.

~~~powershell
powershell -NoProfile -ExecutionPolicy Bypass -File "<repo>\tool\sync-ai-shared.ps1" `
  -Mode Report -VaultRoot "D:\my-synced-folder\dotori-vault"
~~~

It reports the resolved vault, installed runtimes, settings files it would edit, and the
exact session hook command it would add.

**2. Copy the runtime files into the vault.**

- `tool\sync-ai-shared.ps1` → `<vault>\sync-ai-shared.ps1`
- `tool\scripts\sync-ai-shared.ps1` → `<vault>\scripts\sync-ai-shared.ps1`
- `vault_ai\skills\wrapup\` → `<vault>\skills\wrapup\`

The root shim is the manual entry point. On Initialize, hooks are configured to call a hash-pinned local runner under MirrorRoot, outside the vault. Use a genuinely local, non-synced MirrorRoot.

**3. Initialize deliberately.**

~~~powershell
powershell -NoProfile -ExecutionPolicy Bypass -File "<vault>\sync-ai-shared.ps1" `
  -Mode Initialize -VaultRoot "D:\my-synced-folder\dotori-vault"
~~~

`Initialize` seeds the vault and adds session hooks only to settings files that already
exist. It warns when the vault path does not resemble a known sync folder; that detection is
a hint, not proof. `Sync` is the runner mode and does not reinstall hooks every run.
Fresh vaults default to native memory disabled; existing schema-2 vaults retain the previous behavior until a policy is set. See [hardening and migration](docs/hardening.md).

**4. Do what the install check asks.** The last thing `Initialize` prints is an
*Install check*, also written to the end of `<vault>\sync\sync-log-<machine>.md`:

~~~text
Install check
  [OK] Claude: session hook installed in settings.json
  [OK] Codex: AGENTS.md contains the user-rules.md text
  [TODO] Codex: 2 session hook(s) wait for approval and will not run until approved. Review DOTORI's hook commands in Codex app > Settings > Hooks > User config
  [TODO] Antigravity: rules were just published - restart the app and check Customizations > Installed lists the dotori plugin
  2 to do, 0 to check.
~~~

`[TODO]` is something only you can do, with where to do it. `[CHECK]` names where to look.
The install is finished when it says `Nothing left to do.` — run `Initialize` again to see
it; existing files are left alone. Two of these exist because a runtime will not take an
install on trust:

- **Codex requires hook approval.** Inspect the exact DOTORI command and every other
  pending hook before approving. Do not approve all hooks just to complete installation.
  Leave the hook unapproved and run Sync manually if approval scope is unclear.
  Approval of a command is not proof that the referenced script is immutable. The launcher checks the local core hash before running it; this is not code signing.
- **Antigravity loads global rules from a plugin**, not from a `GEMINI.md` in your user
  folder. A `GEMINI.md` left there by an older version is reported, never deleted.

The full disposable walkthrough, including the expected output and a conflict example, is
[docs/quickstart.md](docs/quickstart.md). Existing users should read
[docs/upgrading.md](docs/upgrading.md).

## How synchronization stays recoverable

- A local Git mirror can record vault history, but its `.git` directory stays outside the
  cloud-synced vault. A Git remote is optional and never added unless you pass one.
- Each machine owns its own manifest, log, and memory index. A collision in the machine
  identity stops the run instead of silently sharing a baseline.
- Memory uses a baseline/local/shared three-way comparison. If both sides changed but are
  textually identical after BOM and line-ending normalization, it converges them; otherwise
  it leaves both copies untouched and logs the conflict.
- Deletions do not propagate automatically. A missing local memory is restored from the
  archive so that a sync cannot quietly erase it.
- The log calls out conflict copies created by known cloud clients, but never deletes them.

Read [docs/sync.md](docs/sync.md) for the comparison rules and
[docs/spec.md](docs/spec.md) for the on-disk contract.

## Important limits and safety

- A folder that is not actually synced still works on one machine and reaches no second
  machine. DOTORI cannot verify replication from Windows.
- The script reads runtime-internal memory locations whose layouts can change without
  notice. Check `Memory source:` in the generated log.
- The installation writes session hooks into existing runtime settings files. Use
  `-Mode Report` first and read the target paths. Hooks now execute a local pinned copy, not the shared script. Review the release and run Initialize on each PC to update that local copy. Manual Sync is available. A hash is an accidental-change check, not protection from an adversary who can modify the local launcher.
- Agent conversion accepts only a narrow portable definition. Claude tool permissions and other unsupported fields block Codex publication; no fictional TOML tool allowlist is emitted. Configure native runtime permissions independently.
- Native memory can be copied and restored, not content-filtered. Initialization can
  seed existing Claude skills and agents; unsealed skills are not published. Inspect the source and archive scope before
  putting a vault on a shared or employer-approved transport. Do not use real sensitive
  data for a rehearsal. Simply deleting one memory copy is not a revocation procedure.
- Keep credentials, runtime settings, plugin caches, session logs, and employer-specific
  information out of the shared vault unless your policy explicitly permits them there.
- A missing runtime is skipped with a warning; a real memory conflict requires a human
  decision.

For a clean-Windows rehearsal, including the behavior without Git or an installed runtime,
see [docs/fresh-machine-check.md](docs/fresh-machine-check.md).

## Feedback that helps

DOTORI is a personal setup made public for people with this particular constraint. The most
useful reports are:

- A [safe try/install report](https://github.com/J-Roc-H/dotori-vault/issues/new?template=try-dotori.yml):
  what you tried, where the first confusing step was, and whether the scratch demo or an
  actual setup completed.
- A [fresh-Windows report](https://github.com/J-Roc-H/dotori-vault/issues/new?template=fresh-install-report.yml):
  especially a result from a machine that started without a working setup.
- A [sync-service conflict-copy shape](https://github.com/J-Roc-H/dotori-vault/issues/new?template=sync-service-report.yml)
  that the log did not recognize.

Do not paste vault contents, credentials, employer data, runtime settings, or an unredacted
sync log. A redacted summary and the relevant warning or error lines are enough to begin.

## Documentation

| Document | Start here when you need… |
|---|---|
| [docs/single-machine.md](docs/single-machine.md) | One PC, two AI runtimes, and existing rules migration |
| [docs/quickstart.md](docs/quickstart.md) | Two disposable machines and manual conflict recovery |
| [docs/hardening.md](docs/hardening.md) | Seal skills, opt into native memory, migrate local hooks |
| [docs/upgrading.md](docs/upgrading.md) | To update an existing installation |
| [docs/spec.md](docs/spec.md) | The portable on-disk contract |
| [docs/multi-machine.md](docs/multi-machine.md) | Machine identity, runtime coverage, and sync-folder behavior |
| [docs/sync.md](docs/sync.md) | Three-way reconciliation and conflict handling |
| [docs/memory.md](docs/memory.md) | Native-store boundaries and the evidence lifecycle |
| [docs/evolution.md](docs/evolution.md) | The failures that shaped the design |
| [.github/CONTRIBUTING.md](.github/CONTRIBUTING.md) | What contributions are in scope |

## License

[MIT](LICENSE)
