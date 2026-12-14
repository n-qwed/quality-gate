# qg — Quality Gate for Claude Code

Claude Code implements. **Codex CLI reviews, independently.** A commit only
happens after the exact staged diff has passed review.

**Off by default.** Installing this plugin changes nothing until you opt a
repository in with `/qg:enable`. Every other repository keeps its normal Git
workflow.

```
Implement → Test → Codex Review → Fix → Re-test → Codex Re-review
→ Stage → Final Codex Review → Exact Diff Approval → Commit
```

## Commands

| Command | What it does |
| --- | --- |
| `/qg:enable` | Opt this repository in |
| `/qg:status` | Show gate state, Codex/cmux availability, pending approval |
| `/qg:gate` | Run the full gate and commit at the end |
| `/qg:standard` | Same gate, medium-depth Codex reviews (the everyday default) |
| `/qg:quick` | Same gate, faster/shallower Codex reviews |
| `/qg:disable` | Opt out, back to the normal Git workflow |

## Install

This repository is also a Claude Code plugin marketplace (`quality-gate`).
In Claude Code 2.1.275 or later:

```
/plugin install qg --marketplace n-qwed/quality-gate
```

Or in two steps (any version with marketplaces):

```
/plugin marketplace add n-qwed/quality-gate
/plugin install qg@quality-gate
```

It loads as `qg@quality-gate`.

**Update.** Users receive a new release when `version` in
`.claude-plugin/plugin.json` is raised, so bump it with every release.
Marketplaces you add yourself do not auto-update by default: run
`/plugin marketplace update quality-gate`, or turn on auto-update for it in the
`/plugin` Marketplaces tab.

**Uninstall** with `/plugin uninstall qg@quality-gate`
(`/plugin disable qg@quality-gate` to switch it off temporarily).

**Team rollout (optional).** Commit this to a project's `.claude/settings.json`
so teammates are offered the marketplace once they trust the folder:

```json
{
  "extraKnownMarketplaces": {
    "quality-gate": {
      "source": { "source": "github", "repo": "n-qwed/quality-gate" }
    }
  },
  "enabledPlugins": { "qg@quality-gate": true }
}
```

Each teammate still installs it once with
`claude plugin install qg@quality-gate --scope project`.

### Developing from a clone

To hack on the plugin itself, clone it into the skills directory instead:

```bash
git clone git@github.com:n-qwed/quality-gate.git ~/.claude/skills/qg
```

Then `/reload-plugins`; it loads as `qg@skills-dir`. If the marketplace copy is
also installed, it takes precedence and the clone shows as "Not loaded" in the
`/plugin` Errors tab, so disable `qg@quality-gate` while you work on the clone.

## Requirements

| | |
| --- | --- |
| **Required** | `git`, `jq`, Bash, [Codex CLI](https://github.com/openai/codex) 0.177.1 or later, authenticated |
| **Claude Code** | 2.1.314 or later. Earlier versions do not run the hook for commands started through the Monitor tool, so a commit made that way skips the gate. |
| **Optional** | [cmux](https://cmux.dev) for sidebar progress and a completion notification — the gate works fine without it |
| **Platforms** | macOS and Linux. Written for **bash 3.2** (the macOS default), so no GNU coreutils and no bash 4 features: `sha256sum`/`shasum` are auto-detected and a built-in watchdog replaces `timeout`. |

## How the gate is enforced

A `PreToolUse` hook on the Bash tool (`hooks/hooks.json`) denies `git commit`
**only** when the current repository has the gate enabled. It stays completely
silent otherwise, so it never interferes with normal work, and it never touches
`git commit` typed by you in your own terminal — it only sees commands Claude
Code runs through the Bash tool and, from Claude Code 2.1.314, the Monitor tool.

The repository is judged where each `git commit` actually runs: the session
directory, followed through `cd <dir>`, subshells `( ... )`, command
substitutions `$( ... )` / backticks (parsed recursively) and `git -C <dir>`.
Quotes are respected, so a message like `-m "fix(api): x && cd y"` is not
mistaken for a command. Here-document bodies fed to a shell (`bash <<EOF`,
`cat <<EOF | sh`) are judged as commands; other bodies are data, but one that
looks like `git ... commit` still counts as a commit at that point.

It fails closed on doubt. When the directory cannot be known — a variable,
`cd -`, `pushd`/`popd`, `--git-dir`/`--work-tree`, `GIT_DIR=...`, or a `cd`
whose effect depends on control flow (after `&&`/`||`, or before `||`, `|`,
`&`) — every directory the command visited, including the session directory,
is checked as well.

Commits go through `scripts/commit-reviewed.sh`, which immediately before
committing re-checks that `HEAD` and the SHA-256 of the staged diff still match
what was approved after the final Codex review. Any drift is refused and the
stale approval is invalidated.

The staged diff is the whole index, read with `git diff-index`, so the hash
does not depend on the directory the script runs in or on `diff.relative` and
`diff.external`. The review itself runs from the top level of the repository
for the same reason.

### Documentation-only commits

A change that is only documentation does not need a review:

```bash
scripts/commit-reviewed.sh --docs-only -m "docs: describe the retry policy"
```

This commits without Codex review and without an approval, but only when every
staged file is a regular, non-executable `*.md`, `*.markdown`, `*.rst` or
`*.adoc` file. If anything else is staged, it lists those files and commits
nothing. `/qg:gate` takes this path by itself when a task changed documentation
only.

Markdown that instructs an agent is treated as code and always needs the full
gate: `CLAUDE.md`, `AGENTS.md`, `AGENTS.override.md`, `AGENT.md`, `GEMINI.md`,
`SKILL.md`, `copilot-instructions.md`, and any file under a dot-directory
(`.claude/`, `.github/`) or under `skills/`, `commands/` or `agents/`. Renames
are checked as a deletion plus an addition, so renaming a code file to
`README.md` is refused. Symlinks, executable files and submodule changes are
refused whatever their name. The whole index is checked, from any directory and
whatever `diff.relative` is set to.

That list holds known names; it cannot know what an agent reads. An ordinary
document that `CLAUDE.md` imports with `@path`, or tells the agent to read, is
still committed without a review.

## Seeing it work

A Codex review is one long blocking call, so the gate reports progress
out-of-band. While `codex exec review` runs, a cmux pill is refreshed every 5
seconds with the elapsed time and the command Codex is currently running:

```
[⚡ Running]  [🔍 Codex 1:23 · ls -la; git ls-files]
```

It is cleared when the call returns. Without cmux this is a silent no-op and the
review is unaffected. The review artifact also records every command Codex ran,
so you can check afterwards that it really looked at your changes.

## State lives inside the Git directory

Markers are written to paths from `git rev-parse --git-path`:

| Marker | Meaning |
| --- | --- |
| `quality-gate-enabled` | the gate is on for this repository/worktree |
| `quality-gate-approved` | `HEAD` + staged-diff SHA-256 that passed review |
| `quality-gate-review-latest.md` | the last Codex review, plus its content fingerprint |

So nothing ever shows up in `git status`, nothing can be committed by accident,
and linked worktrees get independent state.

## Modes

| | `/qg:gate` (full) | `/qg:standard` | `/qg:quick` |
| --- | --- | --- | --- |
| Codex model | `gpt-6.3-astra` | `gpt-6.3-astra` | `gpt-6.3-astra` |
| Codex reasoning effort | `high` | `medium` | `low` |
| MCP servers / plugins | loaded | disabled | disabled |
| Max review passes | 3 | 3 | 2 |
| Review timeout (default) | 2400 s | 900 s | 300 s |
| Final review after staging | always fresh | reused when content is byte-identical | reused when content is byte-identical |

Standard and quick mode reduce review **depth only**. The independent reviewer,
your own evaluation of every finding, the tests, the exact-diff approval and the
verified commit are identical in all modes. Use full mode for auth, crypto,
payments, migrations, deletion paths, and large diffs.

The model per mode can be overridden with `QG_MODEL_FULL`, `QG_MODEL_STANDARD`
and `QG_MODEL_QUICK`. Setting one to the empty string leaves the model to
`~/.codex/config.toml`; the reasoning effort stays pinned per mode. Standard
and quick mode switch off plugins and every configured MCP server for the
review only; `config.toml` itself is still read and never modified. To go back
to the previous default, for example:

```zsh
export QG_MODEL_FULL=gpt-6.2-astra QG_MODEL_STANDARD=gpt-6.2-astra QG_MODEL_QUICK=gpt-6.2-astra
```

`gpt-6.3-astra` needs Codex CLI 0.177.1 or later: 0.177.0 and older reject it
as unsupported. The review script itself runs on 0.172.0 or later, so an older
CLI works once the overrides name a model it supports.

### Why `gpt-6.3-astra`

`gpt-6.3-astra` was compared with the previous default, `gpt-6.2-astra`, using
a benchmark that is kept outside this repository: 12 reviews with Codex CLI
0.177.4, one for each model, mode and fixture. The fixtures are throwaway
repositories with planted defects. The hard one hides subtle, mostly cross-file defects among correct
code (a signature check that accepts mismatched lengths, session expiry written
in ms but checked in s, a cache that skips the ownership check, a transaction
update sent through the pool).

| | `gpt-6.2-astra` | `gpt-6.3-astra` |
| --- | --- | --- |
| Planted defects found (easy set, 3 reviews) | 24/24 | 24/24 |
| Planted defects found (hard set, 3 reviews) | 24/24 | 24/24 |
| Rated "sessions never expire" P1 or higher | 3/3 | 3/3 |
| Rated "any user can delete any order" P0 | 1/3 | 3/3 |
| Time, easy set, quick / standard / full | 59 / 61 / 77 s | 59 / 63 / 76 s |
| Time, hard set, quick / standard / full | 62 / 64 / 92 s | 63 / 70 / 94 s |
| Input tokens, full, hard set | 56k | 55k |
| Findings on the correct `ORDER BY` decoy | 0 | 0 |

The two models are level on detection, time and tokens, and `gpt-6.3-astra`
rated the most severe defect more consistently. Both models found every planted
defect, so this benchmark shows that the newer model is not worse, not that it
is better. No review changed the working tree. A business-logic finding outside
the planted set (a refund on an unpaid order) appeared only at medium/high
effort, with both models.

Both models raised a P2 on the second decoy, `readJson`, in every hard review.
The point is valid (the size limit counts UTF-16 code units, and a multibyte
character split across chunks is corrupted), so that decoy does not measure
false positives.

Not yet measured: how much of the Codex usage limit a review consumes compared
with `gpt-6.1-sol`. An earlier frontier model (`gpt-6-astra`) used about five
times as much, so watch the weekly limit.

Four more fixtures were compared the same way afterwards (24 reviews):
Terraform for AWS, an OIDC login, defects that only show when Terraform and
Lambda code are read together, and a large working change with few defects.
They did not separate the models either. Both found every planted defect in
every mode and raised nothing on the correct decoy code; `gpt-6.2-astra`
reported more findings beyond the planted defects, and `gpt-6.3-astra` was
faster in standard mode.

#### Earlier comparison

`gpt-6.2-astra` had been chosen over the `sol` models in an earlier run of the
same benchmark (27 reviews; the raw results were not kept):

| | `gpt-6.1-sol` | `gpt-6.2-sol` | `gpt-6.2-astra` |
| --- | --- | --- | --- |
| Planted defects found (hard set, 6 reviews) | 47/48 | 48/48 | 48/48 |
| Rated "sessions never expire" P1 or higher | 1/6 | 0/6 | 6/6 |
| Median time, quick / standard / full | 65 / 64 / 143 s | 76 / 105 / 138 s | 69 / 67 / 88 s |
| Input tokens, full | 107k–145k | 98k–112k | 40k–46k |
| False positives on correct decoy code | 0 | 0 | 0 |

It found as much as the others, rated severity most accurately at every effort
level, and was the fastest in full mode. Raising the effort barely slowed it
down (high ≈ +30 % time over medium), while the `sol` models roughly doubled.

## Safety rules baked in

The gate never runs `git reset --hard`, `git checkout -- .`, `git restore .`,
`git clean -fd`, or `git stash`, never uses `git add .` / `git add -A`, never
pushes or opens PRs, and never enables itself. Empty, timed-out, or failed Codex
output is never treated as a pass.

## Tests

```bash
tests/verify.sh
```

Run it from a clone, or from the marketplace copy at
`~/.claude/plugins/marketplaces/quality-gate/`.

Runs ~240 checks in throwaway repositories and deletes them afterwards; it never
touches a real repository. Codex is stubbed for the invocation tests, so the
suite needs no network, no tokens, and finishes in seconds. It covers the
default-OFF contract, hook allow/deny decisions, marker invisibility to
`git status`, approval drift and HEAD drift refusal, the documentation-only
commit path, worktree independence, and the argument assembly of all three
review modes.

## Layout

```
qg/
├── .claude-plugin/
│   ├── plugin.json                         plugin manifest (name, version)
│   └── marketplace.json                    makes this repo the `quality-gate` marketplace
├── hooks/hooks.json                        PreToolUse registration
├── hooks-handlers/
│   └── block-unreviewed-commit.sh          self-contained; fails open
├── skills/{gate,standard,quick,enable,disable,status}/SKILL.md
└── scripts/
    ├── quality-gate-state.sh               state + shared library
    ├── codex-review.sh                     independent Codex review
    ├── approve-commit.sh                   freeze HEAD + staged diff hash
    ├── commit-reviewed.sh                  the only sanctioned commit path
    ├── clear-approval.sh                   invalidate a pending approval
    └── cmux-status.sh                      optional cmux feedback
```
