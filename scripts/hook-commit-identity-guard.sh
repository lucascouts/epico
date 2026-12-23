#!/usr/bin/env bash
# PreToolUse hook: a commit is authored by the identity git already has, never
# by one the session supplies. It denies, for every agent and the orchestrator:
#   - a commit that forces its author: `git -c user.name=…`/`-c user.email=…`,
#     `--author`, or GIT_AUTHOR_*/GIT_COMMITTER_* set on the command line;
#   - writing an identity: `git config [scope] user.name|user.email <value>`.
# Reading an identity (`git config user.email`, `--get`, with any redirection) passes.
#
# Why a hook and not only a rule: a headless run on a repository with no
# identity committed as the account's name and e-mail, passed inline — the
# plugin put someone's name on a commit nobody asked them to sign.
#
# No `if` filter in hooks.json: `Bash(git commit *)` does not match
# `cd x; git -c user.email=… commit`, the exact shape that run used. The match
# below exits in milliseconds on every command that is not git.

set -euo pipefail

INPUT=$(cat)
[ "$(printf '%s' "$INPUT" | jq -r '.tool_name // empty')" = "Bash" ] || exit 0
CMD=$(printf '%s' "$INPUT" | jq -r '.tool_input.command // empty')
[[ "$CMD" == *git* ]] || exit 0

# grep's own status decides below. In `printf | grep -q` under pipefail, a
# command longer than a pipe holds (64 KiB) ended in SIGPIPE, read as "no
# match", and the commit passed. No here-string either: a long one needs a
# temporary file, and without a writable TMPDIR the guard would pass again.
# Where SIGPIPE is ignored, as on a CI runner, the writer reports a broken pipe
# instead; 2>/dev/null keeps that line away from the decision.
REASON=""
if grep -Eq '(^|[;&|(`[:space:]])git[[:space:]].*commit' < <(printf '%s' "$CMD" 2>/dev/null) &&
   grep -Eq -- '-c[[:space:]]+user\.(name|email)=|--author([=[:space:]])|GIT_(AUTHOR|COMMITTER)_(NAME|EMAIL)=' < <(printf '%s' "$CMD" 2>/dev/null); then
  REASON="Commits use the identity git already has. Do not pass one on the command line."
# Redirections are dropped before the write check: `git config user.email
# >/dev/null` is a read, yet its `>/dev/null` sat where a written value goes and
# was denied in 10 of 27 links.avfarma sessions (2026-11-25 sweep, A4).
elif grep -Eq '(^|[;&|(`[:space:]])git[[:space:]]+config([[:space:]]+--(global|local|system|worktree|replace-all|add))*[[:space:]]+user\.(name|email)[[:space:]]+[^;&|[:space:]]' \
  < <({ printf '%s' "$CMD" | sed -E 's/[0-9]*(>>?|<)&?[[:space:]]*[^[:space:];&|]+//g'; } 2>/dev/null); then
  REASON="Never write a git identity on the user's behalf."
fi

[ -n "$REASON" ] || exit 0
REASON="$REASON When \`git config user.email\` is empty, do not commit: leave the changes uncommitted, and tell the user the two \`git config\` commands that set their identity, then the pending commit message to run."
jq -n --arg r "$REASON" '{hookSpecificOutput: {hookEventName: "PreToolUse", permissionDecision: "deny", permissionDecisionReason: $r}}'
exit 0
