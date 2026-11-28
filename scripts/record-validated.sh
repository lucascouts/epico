#!/usr/bin/env bash
# Record which commit a story is validated against.
#
# Usage: record-validated.sh <story-dir> [--tree <dir>]
#
# Writes <story-dir>/.draft/validated.yaml:
#   sha: <HEAD commit>
#   dirty: true|false     — uncommitted changes OUTSIDE .epico/
#   recorded_at: <ISO-8601>
#
# Validate runs it right before the Auditor's spawn, so the record names the
# tree the Auditor is about to check. It is a script, not the Auditor's report,
# because the Auditor is a model and writes its report only on a pass; this
# record exists on a fail too, and nothing a model writes can change it.
# Changes under .epico/ do not make the tree dirty: they are the story's own
# bookkeeping, and counting them would mark every validation dirty.
# Archive copies `sha` into the manifest entry as `validated_sha`.
#
# The commit is read from the tree the code is in, not from the story's
# directory: with the story in the main tree and the code in a worktree (an
# `.epico/` linked or shared into it), the story directory resolves to the main
# checkout and its HEAD is not what was validated. So the tree is --tree when
# given, else the git work tree the caller stands in when the story path runs
# through it, else the story's own.
#
# Output: one JSON line, {"sha", "dirty", "file"}.
# Exit: 0 recorded; 2 bad usage, story not found, or not a git repository —
# nothing is written then, and callers carry on without the record.

set -euo pipefail

usage() { sed -n '4p' "${BASH_SOURCE[0]}" | sed 's/^# \{0,1\}//'; }

case "${1-}" in -h | --help) usage; exit 0 ;; "") usage >&2; exit 2 ;; esac
STORY_DIR=$1; shift
TREE=""
while [ $# -gt 0 ]; do
  case "$1" in
    --tree) TREE="${2-}"; [ -n "$TREE" ] || { usage >&2; exit 2; }; shift 2 ;;
    *) usage >&2; exit 2 ;;
  esac
done
[ -d "$STORY_DIR" ] || { echo "record-validated.sh: story not found: $STORY_DIR" >&2; exit 2; }
STORY_DIR=$(cd "$STORY_DIR" && pwd)

if [ -z "$TREE" ]; then
  # The caller's work tree only when the story was reached through it — the
  # linked `.epico/` case; a caller standing in some other repository must not
  # lend it its HEAD.
  CALLER_TOP=$(git rev-parse --show-toplevel 2>/dev/null || true)
  if [ -n "$CALLER_TOP" ] && [[ "$STORY_DIR/" == "$CALLER_TOP/"* ]]; then TREE=$CALLER_TOP; else TREE=$STORY_DIR; fi
fi
[ -d "$TREE" ] || { echo "record-validated.sh: tree not found: $TREE" >&2; exit 2; }
SHA=$(git -C "$TREE" rev-parse --verify -q HEAD 2>/dev/null) || {
  echo "record-validated.sh: not a git repository with a commit: $TREE" >&2
  exit 2
}
TOP=$(git -C "$TREE" rev-parse --show-toplevel)
if [ -n "$(git -C "$TOP" status --porcelain --untracked-files=normal -- . ':(exclude).epico' 2>/dev/null)" ]; then
  DIRTY=true
else
  DIRTY=false
fi
NOW=$(date -Iseconds 2>/dev/null || date -u +%Y-%m-%dT%H:%M:%SZ)

mkdir -p "$STORY_DIR/.draft"
OUT="$STORY_DIR/.draft/validated.yaml"
TMP=$(mktemp "$OUT.XXXXXX")
printf 'sha: %s\ndirty: %s\ntree: %s\nrecorded_at: %s\n' "$SHA" "$DIRTY" "$TOP" "$NOW" > "$TMP"
mv -f "$TMP" "$OUT"

printf '{"sha":"%s","dirty":%s,"file":".draft/validated.yaml"}\n' "$SHA" "$DIRTY"
