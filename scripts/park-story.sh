#!/usr/bin/env bash
# Park a story — set it aside with a reason — or resume it.
#
# Usage: park-story.sh <NNN|story-dir> --reason "<why>" | --resume
#
# A parked story stays in .epico/stories/ with `status: parked`, plus
# `parked-reason:` and `parked-at:`, in every artifact that has frontmatter.
# The index renders it as `parked: <reason>`, the doctor's dormancy check skips
# it, and `epico-archive` takes it without --force — parking is the exit for a
# story nobody will finish (the 2026-11 sweep found 312 at 9/33, alan 017 and
# kpranois' 87–97 % stories sitting live for weeks, re-announced in every
# pending list). `--resume` drops the two keys and writes the status the boxes
# give: `done` when nothing is open or deferred, `in-progress` when a box is
# closed, `draft` otherwise — derived from tasks.md, never restored from memory.
#
# Refused: an archived story (it is no longer in stories/), and one reading
# `validated` or `superseded` — both are already finished; archive them.
# Parking a parked story replaces the reason.
#
# Output: one JSON line, {"story", "action", "status", "previous", "artifacts"}.
# Exit: 0 written; 2 bad usage or story not found; 3 refused (reason on stderr
# and in the JSON's "refused").

set -euo pipefail

usage() { sed -n '4p' "${BASH_SOURCE[0]}" | sed 's/^# \{0,1\}//'; }
command -v jq >/dev/null 2>&1 || { echo "park-story.sh: jq is required" >&2; exit 2; }

ARG="" ACTION="" REASON=""
while [ $# -gt 0 ]; do
  case "$1" in
    -h | --help) usage; exit 0 ;;
    --reason) ACTION=park; REASON="${2-}"; [ $# -ge 2 ] || { usage >&2; exit 2; }; shift 2 ;;
    --resume) ACTION=resume; shift ;;
    -*) usage >&2; exit 2 ;;
    *) [ -z "$ARG" ] || { usage >&2; exit 2; }; ARG=$1; shift ;;
  esac
done
[ -n "$ARG" ] && [ -n "$ACTION" ] || { usage >&2; exit 2; }
# One line, no frontmatter delimiter: the reason lands inside the block, and a
# newline or a `---` in it would end the block early.
REASON=$(printf '%s' "$REASON" | tr '\r\n' '  ' | sed -e 's/^[[:space:]]*//' -e 's/[[:space:]]*$//')
if [ "$ACTION" = park ] && [ -z "$REASON" ]; then
  echo "park-story.sh: --reason needs a non-empty reason" >&2
  exit 2
fi

STORY=""
if [ -d "$ARG" ]; then
  STORY=$(cd "$ARG" && pwd)
else
  for d in .epico/stories/"$ARG"-*/; do [ -d "$d" ] && STORY=$(cd "$d" && pwd) && break; done
fi
[ -n "$STORY" ] && [ -f "$STORY/tasks.md" ] || {
  echo "park-story.sh: story not found under .epico/stories/: $ARG" >&2
  exit 2
}
NAME=$(basename "$STORY")

FM_DELIM_RE=$'^---\r?$'
front_status() {
  local f=$1
  [ -f "$f" ] || return 0
  grep -Eq "$FM_DELIM_RE" < <(head -1 "$f") || return 0
  sed -En "2,/${FM_DELIM_RE}/p" "$f" | sed '$d' | grep -E '^status:' | head -1 |
    sed -E 's/^status:[[:space:]]*//; s/[[:space:]]+#.*$//; s/[[:space:]\r]+$//; s/^"(.*)"$/\1/' || true
}

refuse() {
  echo "park-story.sh: $1" >&2
  jq -cn --arg s "$NAME" --arg a "$ACTION" --arg r "$1" '{story: $s, action: $a, refused: $r}'
  exit 3
}

case "$STORY" in */.epico/archive/*) refuse "story $NAME is archived" ;; esac
PREV=$(front_status "$STORY/story.md")
[ -n "$PREV" ] || PREV=$(front_status "$STORY/tasks.md")

if [ "$ACTION" = park ]; then
  case "$PREV" in
    validated) refuse "story $NAME is validated — archive it with epico-archive" ;;
    superseded) refuse "story $NAME is superseded — archive it with epico-archive" ;;
    archived) refuse "story $NAME is archived" ;;
  esac
  NEW=parked
else
  [ "$PREV" = parked ] || refuse "story $NAME is not parked (status: ${PREV:-none})"
  # The status the boxes give, by the same reading as the run's transition
  # table: a deferred [~] keeps a story from `done`.
  OPEN=$(grep -cE '^[[:space:]]*- \[ \]' "$STORY/tasks.md" || true)
  CLOSED=$(grep -cE '^[[:space:]]*- \[(x|X|~)\]' "$STORY/tasks.md" || true)
  DEFERRED=$(grep -cE '^[[:space:]]*- \[~\].*deferred:' "$STORY/tasks.md" || true)
  if [ "$OPEN" -eq 0 ] && [ "$DEFERRED" -eq 0 ] && [ "$CLOSED" -gt 0 ]; then NEW="done"
  elif [ "$CLOSED" -gt 0 ]; then NEW=in-progress
  else NEW=draft; fi
fi

NOW=$(date -Iseconds 2>/dev/null || date -u +%Y-%m-%dT%H:%M:%SZ)
QREASON=$(printf '%s' "$REASON" | jq -Rr '@json')

# Rewrite one artifact's frontmatter: the status line replaced (appended when
# missing), the parked keys dropped and, when parking, re-emitted beside it.
rewrite() {
  local f=$1 tmp
  tmp=$(mktemp "$f.XXXXXX")
  awk -v st="$NEW" -v park="$ACTION" -v reason="$QREASON" -v at="$NOW" '
    function emit() {
      print "status: " st
      if (park == "park") { print "parked-reason: " reason; print "parked-at: " at }
      done = 1
    }
    NR == 1 { print; next }
    closed { print; next }
    /^---\r?$/ { if (!done) emit(); closed = 1; print; next }
    /^status:/ { emit(); next }
    /^parked-(reason|at):/ { next }
    { print }
  ' "$f" >"$tmp" || { rm -f "$tmp"; return 1; }
  mv -f "$tmp" "$f" || { rm -f "$tmp"; return 1; }
}

WROTE=()
for f in "$STORY"/*.md; do
  [ -f "$f" ] || continue
  grep -Eq "$FM_DELIM_RE" < <(head -1 "$f") || continue
  # An unclosed block would make the whole file frontmatter.
  [ "$(grep -cE "$FM_DELIM_RE" "$f")" -ge 2 ] || continue
  rewrite "$f" || { echo "park-story.sh: could not write $f" >&2; exit 2; }
  WROTE+=("$(basename "$f")")
done
[ "${#WROTE[@]}" -gt 0 ] || refuse "story $NAME has no artifact with frontmatter to carry the status"

printf '%s\n' "${WROTE[@]}" | jq -Rsc --arg s "$NAME" --arg a "$ACTION" --arg n "$NEW" --arg p "$PREV" \
  '{story: $s, action: $a, status: $n, previous: (if $p == "" then null else $p end), artifacts: (split("\n") | map(select(. != "")))}'
