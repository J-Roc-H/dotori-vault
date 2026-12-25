# Context routing

An agent that reads everything you know before every task is slow, expensive, and less
accurate than one that reads the right five files. Routing decides which files those are.

This is the oldest working piece of the system and the one most worth copying.

## The shape

```
user request
     |
     v
router          one small file. Decides the domain. Nothing else.
     |
     v
domain guide    per-domain working instructions
     |
     v
domain core     laws that apply to that domain
     |
     v
project docs    the specific thing being worked on
```

Each layer names the next. No layer restates the layer above it.

## The router

The router's entire job is to answer "what kind of work is this, and what should be read
because of it". It contains a table and a short list of universal rules:

```markdown
| Signal                        | Domain   | Read                          |
|-------------------------------|----------|-------------------------------|
| fiction, essays, blog posts    | writing  | writing/GUIDE.md              |
| code, scripts, add-ins, apps   | dev      | dev/GUIDE.md -> dev/CORE.md   |
| standards, naming rules        | domain-c | domain-c/GUIDE.md             |
```

**Keep it small.** A budget of roughly 30 lines is enough, and the limit is the point: the
moment domain-specific rules start accumulating in the router, every task pays to read
rules that belong to one domain.

**One router.** Putting a `CLAUDE.md` in several folders looks tidy and fails quietly —
the ones outside the working directory are never loaded, so they become documents that
describe behavior nobody gets. Keep a single router at a path the runtime always reads,
and let it point outward.

Keep that router's source in the AI vault, not in the runtime home. DOTORI publishes
`source/claude-CLAUDE.md` to `~/.claude/CLAUDE.md`, `source/codex-AGENTS.md` to
`~/.codex/AGENTS.md` and `source/antigravity-GEMINI.md` to
`~/.gemini/config/plugins/dotori/rules/AGENTS.md`, only when that source exists, backing up
the previous file and rewriting nothing when the content already matches. A router kept in step by hand drifts:
the second machine never receives the edit, and nothing reports that it did not.

## Domain guides

One per domain, describing how work in that domain is done and routing further if the
domain has sub-areas. A guide answers:

- What is *not* this domain (with a pointer to where it belongs)
- What to read before starting
- What to do when finishing

## Domain cores

Accumulated laws — the things learned the hard way, each one attached to the domain it
applies to. Rules that apply everywhere stay in a global core; a domain core never
replaces it, it adds to it.

Splitting cores per domain is what makes selective reading possible. Before the split,
"read the accumulated knowledge" meant reading all of it regardless of the task.

## Rules that keep routing honest

**Re-read the file; do not recall it.** If a guide or standard is relevant, open the
current version. A summary from an earlier session describes the file as it was.

**Point, do not copy.** When two documents state the same rule, they will disagree
eventually, and nothing tells you which one is stale. Give every rule exactly one owner
and link to it.

**Deliver the user rules, do not just point at them.** How to work with this person does
not depend on the domain, so it is not in any domain guide: it is the AI vault's
`user-rules.md`. A router line saying "read user-rules.md at session start" is not enough
— in blind tests no runtime followed it. Put the text where the runtime already looks:

- Codex and Antigravity: a line containing only `{{USER_RULES}}` in
  `source/codex-AGENTS.md` or `source/antigravity-GEMINI.md`. Every sync replaces it with
  the file's text (its own title dropped, headings moved one level down);
  `{{USER_RULES_STAMP}}` becomes its name and modification time, so a stale copy shows.
- Claude Code: an import line in `source/claude-CLAUDE.md`, for example
  `@~/<path to your vault>/user-rules.md`. Claude reads the file itself at session start.

- Every other tool: `{{USER_RULES}}` in `source/common-AGENTS.md`; see
  [below](#other-ai-tools).

When the person corrects how an agent works, correct `user-rules.md`, never a published
copy — see [memory.md](memory.md).

**Route before reading, not after.** Deciding the domain first is what keeps the context
small. Reading first and classifying afterwards has already spent what routing saves.

## Other AI tools

What gets connected is the tool, not the model: a new model inside Cursor or Claude Code
needs nothing. DOTORI knows where these tools read global rules and skills, and connects
one on the first sync after its folder appears:

| Tool | Rules | Skills |
|---|---|---|
| Cursor | a `sessionStart` hook in `~/.cursor/hooks.json` | already reads `~/.claude/skills` |
| Grok Build | `~/.grok/rules/dotori.md` | already reads `~/.claude/skills` |
| Kimi Code | `~/.agents/AGENTS.md` | `~/.kimi-code/skills` |
| OpenCode | `~/.config/opencode/AGENTS.md` | already reads `~/.claude/skills` |
| Gemini CLI | `~/.gemini/GEMINI.md` | `~/.gemini/skills` |
| Qwen Code | `~/.qwen/QWEN.md` | `~/.qwen/skills` |
| GitHub Copilot CLI | `~/.copilot/copilot-instructions.md` | `~/.copilot/skills` |

The locations come from each vendor's documentation. They have not all been confirmed in a
live session; ask the tool for a line that exists only in your rules to check yours.

- **Rules are opt-in.** Write `source/common-AGENTS.md` once and every tool above receives
  it, inside a marked block. Text you wrote around the block stays.
- **A tool DOTORI does not know** is recognised by a `skills` folder or an `AGENTS.md` in a
  dot folder of your home. It is connected in that common layout and the log says so.
- **Confirm or correct it** in `config/runtimes.json` in the vault. A row with the id of a
  tool above replaces that row, and the file reaches all your machines:

~~~json
{
  "schema": 1,
  "runtimes": [
    { "id": "newbot", "name": "New Bot", "home": "~/.newbot", "rules": "AGENTS.md", "skills": "skills" }
  ],
  "ignore": ["~/.not-an-ai-tool"]
}
~~~

Leave out `skills` when the tool already reads `~/.claude/skills`, or it lists each skill
twice. Agent definitions and session memory are not converted for these tools.
