#!/usr/bin/env bash
# Records work done outside the run engine: a branch's commits become one task
# group of closed boxes in the story's tasks.md, each naming the files it
# changed and carrying its commit subject as `Commit:`.
#
#   record-commits.sh <NNN|story-dir> [--range <rev-range>] [--all] [--dry]
#
# Why a script. Work done inline in a worktree, then written into tasks.md by
# hand afterwards, was the most common route to an archive in a two-developer
# project, and a refine used to record committed work added open boxes for code
# that already existed. Every `[x]` the plugin writes comes from a script; this
# is the one that writes them from history instead of from a run.
#
# --range   commits to record; default `<merge-base with the default branch>..HEAD`
# --all     every non-merge commit in the range; by default only the subjects
#           carrying the story's `(NNN)` anchor, or every commit when none does
# --dry     write nothing; the JSON carries the markdown that would be written
#
# A commit whose subject is already some box's `Commit:` is skipped, so a second
# run records only what is new. With no tasks.md, one is created from story.md's
# frontmatter with the group and a Quality Gates section holding only "All task
# validations pass": the gates the engineering level owes are the caller's to
# add (references/refine-mode.md, Recording committed work). The file is
# written through a temporary file and a rename.
#
# Output: one JSON object {story, range, recorded, skipped_known, group, file,
# created, markdown?}. Exit 0 recorded (or nothing new), 1 refused, 2 usage.

set -euo pipefail

usage() { sed -n '6,6p' "${BASH_SOURCE[0]}" | sed 's/^# \{0,1\}//'; }
refuse() { jq -nc --arg r "$1" '{status: "refused", reason: $r}'; exit 1; }

TARGET="" RANGE="" ALL=0 DRY=0
while [ $# -gt 0 ]; do
  case "$1" in
    --range) RANGE="${2-}"; [ -n "$RANGE" ] || { usage >&2; exit 2; }; shift 2 ;;
    --all) ALL=1; shift ;;
    --dry) DRY=1; shift ;;
    -h | --help) usage; exit 0 ;;
    -*) echo "record-commits.sh: unknown argument: $1" >&2; usage >&2; exit 2 ;;
    *) [ -z "$TARGET" ] || { usage >&2; exit 2; }; TARGET=$1; shift ;;
  esac
done
[ -n "$TARGET" ] || { usage >&2; exit 2; }
command -v jq >/dev/null || { echo "record-commits.sh: jq is required" >&2; exit 2; }

if [ -d "$TARGET" ]; then
  STORY=$(cd "$TARGET" && pwd)
else
  case "$TARGET" in *[!0-9]* | '') echo "record-commits.sh: no such story: $TARGET" >&2; exit 2 ;; esac
  d=$PWD STORY=""
  while :; do
    for c in "$d"/.epico/stories/"$(printf '%03d' "$((10#$TARGET))")"-*/; do [ -d "$c" ] && STORY=${c%/} && break 2; done
    [ "$d" = / ] && break
    d=$(dirname "$d")
  done
  [ -n "$STORY" ] || { echo "record-commits.sh: no story $TARGET under any .epico/stories above $PWD" >&2; exit 2; }
fi
NNN=$(basename "$STORY" | grep -oE '^[0-9]{3}' || true)
[ -n "$NNN" ] || { echo "record-commits.sh: $STORY is not a NNN-slug story directory" >&2; exit 2; }
TASKS="$STORY/tasks.md"

git -C "$STORY" rev-parse --is-inside-work-tree >/dev/null 2>&1 || refuse "the story is not inside a git work tree"
if [ -z "$RANGE" ]; then
  base=""
  for cand in "$(git -C "$STORY" symbolic-ref -q --short refs/remotes/origin/HEAD 2>/dev/null || true)" main master; do
    [ -n "$cand" ] && git -C "$STORY" rev-parse -q --verify "$cand^{commit}" >/dev/null 2>&1 && { base=$(git -C "$STORY" merge-base HEAD "$cand" 2>/dev/null || true); break; }
  done
  [ -n "$base" ] || refuse "no default branch to start from — pass --range <base>..<head>"
  RANGE="$base..HEAD"
fi
LOG=$(git -C "$STORY" log --no-merges --reverse --format='%H%x1f%s' "$RANGE" 2>/dev/null) || refuse "git log cannot read the range $RANGE"

KNOWN=""
if [ -f "$TASKS" ]; then
  grep -q $'\r' "$TASKS" && refuse "tasks.md has CRLF line endings — record into it after converting, or pass --dry and paste"
  KNOWN=$(sed -nE 's/^[[:space:]]*-[[:space:]]+[Cc]ommit:[[:space:]]*"?([^"]*)"?[[:space:]]*$/\1/p' "$TASKS")
fi

ANCHORED=$(printf '%s\n' "$LOG" | awk -F '\037' -v a="($NNN)" 'index($2, a)' || true)
if [ "$ALL" = 0 ] && [ -n "$ANCHORED" ]; then PICK=$ANCHORED; else PICK=$LOG; fi

GROUP=1
if [ -f "$TASKS" ]; then
  # Sub-task numbers count too: a group may be written with no header line.
  last=$(grep -oE '^[[:space:]]*- \[[ x~]\] [0-9]+(\.[0-9]+)? ' "$TASKS" | sed -E 's/^[[:space:]]*- \[.\] ([0-9]+).*/\1/' | sort -n | tail -n 1 || true)
  [ -n "$last" ] && GROUP=$((last + 1))
fi

BODY="" n=0 skipped=0
while IFS=$'\x1f' read -r sha subj; do
  [ -n "$sha" ] || continue
  if [ -n "$KNOWN" ] && grep -qxF -- "$subj" <<< "$KNOWN"; then skipped=$((skipped + 1)); continue; fi
  n=$((n + 1))
  mapfile -t files < <(git -C "$STORY" show --no-renames --format= --name-only "$sha" 2>/dev/null | grep -vE '(^|/)\.epico/' | head -n 11 || true)
  flist=""
  for f in "${files[@]:0:10}"; do flist="${flist:+$flist, }\`$f\`"; done
  [ "${#files[@]}" -gt 10 ] && flist="$flist, and more"
  BODY+="  - [x] $GROUP.$n - ${subj//\`/\'}"$'\n'
  [ -n "$flist" ] && BODY+="    - Files: $flist"$'\n'
  BODY+="    - Tests: None — recorded from commit ${sha:0:7}; the gates prove it"$'\n'
  BODY+="    - Commit: \"$subj\""$'\n\n'
done <<< "$PICK"

if [ "$n" -eq 0 ]; then
  jq -nc --arg s "$(basename "$STORY")" --arg r "$RANGE" --argjson k "$skipped" \
    '{story: $s, range: $r, recorded: 0, skipped_known: $k, group: null, file: null, created: false}'
  exit 0
fi

plural=""; [ "$n" -eq 1 ] || plural=s
GROUP_MD="- [x] $GROUP - Recorded from $RANGE ($n commit$plural)"$'\n'
GROUP_MD+="  - _Complexity: Simple | Tests: None | Risks: None | Dependencies: None_"$'\n\n'"$BODY"

CREATED=false
if [ -f "$TASKS" ]; then
  NEWFILE=$(awk -v grp="$GROUP_MD" '
    /^## Quality Gates/ && !done { printf "%s", grp; done = 1 }
    { print }
    END { if (!done) printf "\n%s", grp }' "$TASKS")
else
  CREATED=true
  front() { sed -n '/^---$/,/^---$/p' "$STORY/story.md" 2>/dev/null | grep -E "^$1:" | head -n 1 || true; }
  title=$(grep -m1 -E '^# ' "$STORY/story.md" 2>/dev/null | sed -E 's/^# (Story - )?//' || true)
  NEWFILE="---"$'\n'
  for k in story type scale engineering; do v=$(front "$k"); [ -n "$v" ] && NEWFILE+="$v"$'\n'; done
  NEWFILE+="version: 1"$'\n'"created: $(date +%Y-%m-%d)"$'\n'"status: in-progress"$'\n'"---"$'\n\n'
  NEWFILE+="# Implementation Plan - ${title:-$(basename "$STORY")}"$'\n\n'"## Task List"$'\n\n'"$GROUP_MD"
  NEWFILE+="## Quality Gates"$'\n\n'"- [ ] All task validations pass"$'\n'
fi

if [ "$DRY" = 1 ]; then
  jq -nc --arg s "$(basename "$STORY")" --arg r "$RANGE" --argjson n "$n" --argjson k "$skipped" --argjson g "$GROUP" \
    --argjson c "$CREATED" --arg md "$GROUP_MD" \
    '{story: $s, range: $r, recorded: $n, skipped_known: $k, group: $g, file: null, created: $c, markdown: $md}'
  exit 0
fi

TMP=$(mktemp "$TASKS.XXXXXX")
printf '%s\n' "${NEWFILE%$'\n'}" > "$TMP"
mv -f "$TMP" "$TASKS"
jq -nc --arg s "$(basename "$STORY")" --arg r "$RANGE" --argjson n "$n" --argjson k "$skipped" --argjson g "$GROUP" \
  --argjson c "$CREATED" '{story: $s, range: $r, recorded: $n, skipped_known: $k, group: $g, file: "tasks.md", created: $c}'
