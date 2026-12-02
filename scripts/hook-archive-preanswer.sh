#!/usr/bin/env bash
# PostToolUse hook on AskUserQuestion: records that the user accepted the
# end-of-run step *Validate, and archive on a pass*, so the validation's pass
# point archives without asking a second time.
#
# Why a hook: the pre-answer used to live only in the conversation, and the
# model had to remember it when the validation passed. In links.avfarma story
# 020 (2026-11-30, plugin 0.29.0) it did not — the label lost "and archive on a
# pass" and the archive was asked again. A file written from the user's actual
# answer does not depend on that memory.
#
# What counts as accepting it: the chosen option's description BEGINS with the
# validate command — `/epico:epico stories validate NNN` or
# `/epico:epico stories NNN validate` — the shape references/run-end.md gives
# the step option. Matching the start, not anywhere, keeps a "Stop here" option
# that merely mentions the command from reading as a yes. Matching the command,
# not the label, keeps it independent of the conversation's language.
#
# Writes <story>/.draft/archive-on-pass (answered_at, label). record-validated.sh
# consumes it when the validation starts. A miss only costs the old second
# question; it can never archive anything by itself.
#
# Silent, exit 0, always: a hook that fails must not block the conversation.

set -euo pipefail

command -v jq >/dev/null 2>&1 || exit 0
INPUT=$(cat)
[ "$(printf '%s' "$INPUT" | jq -r '.tool_name // empty' 2>/dev/null)" = AskUserQuestion ] || exit 0

IDS=$(printf '%s' "$INPUT" | jq -r '
  (.tool_response | if type == "object" then (.answers // {}) else {} end) as $a
  | (.tool_input.questions // [])[]
  | . as $q
  | ($a[$q.question] // empty) as $label
  | ($q.options // [])[]
  | select(.label == $label)
  | (.description // "")
  | capture("^[\\s`]*/epico(?::epico)?\\s+stories\\s+(?:validate\\s+(?<a>[0-9]{3})|(?<b>[0-9]{3})\\s+validate)(?![0-9])")?
  | (.a // .b)
  | select(. != null)
  | "\(.)\t\($label)"' 2>/dev/null) || exit 0
[ -n "$IDS" ] || exit 0

CWD=$(printf '%s' "$INPUT" | jq -r '.cwd // empty' 2>/dev/null)
[ -n "$CWD" ] && [ -d "$CWD" ] || CWD=$PWD

# The story lives under the nearest .epico/stories/ at or above the session's
# directory — a session started in a sub-directory still reaches it.
find_story() {
  local dir=$1 nnn=$2 d
  while :; do
    for d in "$dir"/.epico/stories/"$nnn"-*/; do
      [ -d "$d" ] && { printf '%s' "${d%/}"; return 0; }
    done
    [ "$dir" = / ] && return 1
    dir=$(dirname "$dir")
  done
}

NOW=$(date -Iseconds 2>/dev/null || date -u +%Y-%m-%dT%H:%M:%SZ)
while IFS=$'\t' read -r nnn label; do
  story=$(find_story "$CWD" "$nnn") || continue
  mkdir -p "$story/.draft" 2>/dev/null || continue
  out="$story/.draft/archive-on-pass"
  tmp=$(mktemp "$out.XXXXXX" 2>/dev/null) || continue
  printf 'answered_at: %s\nlabel: %s\n' "$NOW" "$(printf '%s' "$label" | jq -Rr '@json')" >"$tmp"
  mv -f "$tmp" "$out" || rm -f "$tmp"
done <<<"$IDS"
exit 0
