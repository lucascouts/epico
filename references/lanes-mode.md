# Lanes — a written plan, one session per lane

Loaded by `/epico:epico lanes <plan>`, or when the user hands over a written plan and asks to run its parts in parallel. The route the owner rebuilt by hand in nilmara, zeo and bentoo (2026-11 sweep, T6): one atomic story per lane, each in its own worktree, branch and port, each run in its own session. Decided 2026-11-25 and 2026-12-02.

## Why sessions, not an orchestrator

Each lane runs in a session of its own, started by the user from the command this mode prints. An orchestrator spawning background sub-agents loses them silently (bentoo, 45 min), and its context fills with every lane's hand-backs. A session per lane keeps one story per context, and the user sees each one.

## Procedure

1. **Read the plan** — the file named, whole. Nothing is run yet.
2. **Propose the lanes.** Group the plan's work into lanes by the files each part touches and what it needs first: parts that write the same files, or where one consumes what another builds, belong in one lane or in a dependency between lanes. Each lane is **one atomic story** ([atomic-stories.md](atomic-stories.md)), Standard by default. Show one table — lane, story title, files it owns, depends on, port (`port_base + 10·lane`, `port_base` from the project's `.env.local` `PORT` or 3000) — and ask **once** with `AskUserQuestion`: *Create the lanes (Recommended)* / *Change the split*. A lane with two or more dependencies is marked *waits for N, M*: it starts after they merge.
3. **Create the stories** through [batch-create.md](batch-create.md) from §3 on, with the approved table as the derivation — one interview, numbers from `epico-next-number`, `phase_3: at-run` for every lane but the first of each chain. A `developer` requester runs through ([run-mode.md](run-mode.md)): no group gates.
4. **Write the plan file** `.epico/lanes/<name>.json` — `{"name", "base", "port_base", "lanes": [{"id", "story", "depends_on"}]}`, `name` in lower-case with dashes, `base` the branch the work starts from.
5. **Run `epico-lanes .epico/lanes/<name>.json --dry`**, then without `--dry`. It creates, per lane, the worktree `<repo>-lanes/<name>-<id>` beside the repository, the branch `lane/<name>/<id>-<slug>` (stacked on its one dependency's branch, else on `base`), the `.epico` link (local-only) or a `docs(lanes): plan <name>` commit of the stories (tracked-md), and the port in the worktree's `.env.local` when git ignores it. A refusal names its reason; nothing is half-created before the plan validates.
6. **Close with the commands.** One line per lane, from the JSON's `command`, in `merge_order`, each with its port and — when `wait_for` is not empty — *start after lanes N, M are merged*. A port reported busy or not written is said once with its lane.

## After the lanes run

Each lane's session runs, validates and archives its story as usual, and opens **its own PR**, asked as every publication is. Merging is the user's, in `merge_order`: a stacked lane's PR targets its dependency's branch until that one merges. Epico never merges a lane.

## What this mode does not do

- Start any session, merge any branch or push anything.
- Split a story across lanes: one lane, one story.
- Reuse a port in use: it reports it and leaves `.env.local` alone.
