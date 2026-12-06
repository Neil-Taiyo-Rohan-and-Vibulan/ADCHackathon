# Agent workflow (Claude subagents and external Codex)

Shared rules: read `CLAUDE.md`. Spec sections are in `SPECIFICATION.md`. Status is in `docs/PROGRESS.md`.

| Agent | Model / effort | Use for | Writes |
|---|---|---|---|
| lead (main session) | Opus, medium (high for architecture, coordinate math, AR bugs) | integration, project file, decisions | everything; sole owner of `TerpFinder.xcodeproj` |
| `implementation` | Sonnet, medium | bounded SwiftUI, repository and editor features | only the paths named in its task contract |
| `utility` | Haiku | read-only exploration, log triage, docs, mechanical edits | docs or the named files |
| `specialist` | Opus, high | escalated AR, localization or math issues | named files only |
| `independent-review` | Sonnet, high | review of the diff vs. spec when Codex is unavailable | none (read-only) |

**Task contract** (send it to every agent):
- goal
- relevant files
- acceptance criteria
- allowed write paths
- test command

**Agents return:**
- changed files
- evidence (test output)
- blockers
- next step

No code dumps, nested delegation or whole-repo rescans.

**Concurrent writers:** each one gets a separate git worktree or exclusive paths. The lead inspects every diff before integrating.

**Codex (external, optional):**
- The user must install and authorize it. It is not installed as of Phase 0.
- Give it a committed branch or PR plus the relevant spec section. Never send secrets or raw mapping imagery.
- A Codex reviewer is read-only and returns prioritized findings with `file:line` and a repro.
- Allow one re-review for substantive fixes, then stop.
