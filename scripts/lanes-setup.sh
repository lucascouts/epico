#!/usr/bin/env bash
# Set up the lanes of an approved plan: one worktree, branch and port per lane.
#
# Usage: lanes-setup.sh <plan.json> [--dry]
#
# The plan is written by the lanes route (references/lanes-mode.md) after the
# owner confirmed its table once, at .epico/lanes/<name>.json:
#
#   {"name": "wave-5", "base": "main", "port_base": 3000,
#    "lanes": [{"id": 1, "story": "031-search", "depends_on": []},
#              {"id": 2, "story": "032-export", "depends_on": [1]}]}
#
# Per lane, in dependency order:
#   branch    lane/<name>/<id>-<slug>, cut from `base` — or from its one
#             dependency's branch, so a lane that needs another starts at once
#             (stacked). Two or more dependencies: cut from `base`, and the lane
#             waits for them to merge (`wait_for`).
#   worktree  <repo-parent>/<repo>-lanes/<name>-<id>
#   .epico    under local-only, a symlink to the main tree's .epico/ — the one
#             the modes read; under tracked-md the stories are committed first
#             (`docs(lanes): plan <name>`), so every branch carries them.
#   port      port_base + 10·id, checked free on 127.0.0.1, written to the
#             worktree's .env.local as PORT and EPICO_LANE_PORT — only when git
#             ignores .env.local there; otherwise reported, never written.
#
# Why one session per lane and not an orchestrator: the owner rebuilt exactly
# this by hand in nilmara, zeo and bentoo (2026-11 sweep, T6), and background
# sub-agents died mid-run (bentoo, 45 min lost). Each lane's own session keeps
# its own context. Merging stays the owner's: one PR per lane, in `merge_order`.
#
# Re-running is safe: an existing worktree on the lane's branch is reused.
# --dry validates and prints the result without touching git or the disk.
#
# Output: one JSON object — {plan, policy, committed, lanes: [{id, story,
# branch, base, worktree, port, port_written, wait_for, command}], merge_order}.
# Exit: 0 done; 2 bad usage or an invalid plan; 3 refused (reason on stderr).

set -euo pipefail

usage() { sed -n '4p' "${BASH_SOURCE[0]}" | sed 's/^# \{0,1\}//'; }
die() { echo "lanes-setup.sh: $1" >&2; exit "${2:-2}"; }
command -v jq >/dev/null 2>&1 || die "jq is required"

PLAN="" DRY=false
while [ $# -gt 0 ]; do
  case "$1" in
    -h | --help) usage; exit 0 ;;
    --dry) DRY=true; shift ;;
    -*) usage >&2; exit 2 ;;
    *) [ -z "$PLAN" ] || { usage >&2; exit 2; }; PLAN=$1; shift ;;
  esac
done
[ -n "$PLAN" ] && [ -f "$PLAN" ] || { usage >&2; exit 2; }
jq -e . "$PLAN" >/dev/null 2>&1 || die "plan is not valid JSON: $PLAN"

ROOT=$(git rev-parse --show-toplevel 2>/dev/null) || die "not inside a git repository" 3
[ -d "$ROOT/.epico/stories" ] || die "no .epico/stories/ in $ROOT" 3
SCRIPT_DIR=$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)

NAME=$(jq -r '.name // empty' "$PLAN")
BASE=$(jq -r '.base // empty' "$PLAN")
PORT_BASE=$(jq -r '.port_base // 3000' "$PLAN")
[[ "$NAME" =~ ^[a-z0-9][a-z0-9-]{0,39}$ ]] || die "plan name must be lower-case letters, digits and dashes: '$NAME'"
[[ "$PORT_BASE" =~ ^[0-9]+$ ]] && [ "$PORT_BASE" -ge 1024 ] && [ "$PORT_BASE" -le 64000 ] ||
  die "port_base must be a number between 1024 and 64000"
[ -n "$BASE" ] || BASE=$(git -C "$ROOT" symbolic-ref --short HEAD 2>/dev/null) || die "no base branch"
git -C "$ROOT" rev-parse --verify -q "$BASE^{commit}" >/dev/null || die "base '$BASE' is not a commit"

# --- Validate the lanes: ids, stories, dependencies, no cycle ---------------
N=$(jq '.lanes | length' "$PLAN")
[ "$N" -ge 1 ] || die "plan has no lanes"
jq -e '[.lanes[].id] | (map(type == "number" and . >= 1 and . == floor) | all) and (length == (unique | length))' "$PLAN" >/dev/null ||
  die "lane ids must be distinct positive integers"
jq -e '[.lanes[].id] as $ids | [.lanes[] | .depends_on // [] | .[] | IN($ids[])] | all' "$PLAN" >/dev/null ||
  die "a depends_on names a lane id the plan does not have"

declare -A STORY SLUG DEPS
for i in $(jq -r '.lanes[].id' "$PLAN"); do
  s=$(jq -r --argjson i "$i" '.lanes[] | select(.id == $i) | .story // ""' "$PLAN")
  [[ "$s" =~ ^[0-9]{3}-[a-z0-9-]+$ ]] || die "lane $i: story must be a story directory name (NNN-slug): '$s'"
  [ -f "$ROOT/.epico/stories/$s/tasks.md" ] || die "lane $i: story not found or not planned: .epico/stories/$s"
  STORY[$i]=$s SLUG[$i]=${s#*-}
  DEPS[$i]=$(jq -r --argjson i "$i" '.lanes[] | select(.id == $i) | (.depends_on // []) | map(tostring) | join(" ")' "$PLAN")
done
[ "$(printf '%s\n' "${STORY[@]}" | sort | uniq -d | head -1)" = "" ] || die "two lanes name the same story"

# Topological order (Kahn) — also the merge order; a cycle leaves lanes behind.
ORDER=()
declare -A DONE_
while [ "${#ORDER[@]}" -lt "$N" ]; do
  progressed=false
  for i in $(printf '%s\n' "${!STORY[@]}" | sort -n); do
    [ -z "${DONE_[$i]-}" ] || continue
    ready=true
    for d in ${DEPS[$i]}; do [ -n "${DONE_[$d]-}" ] || ready=false; done
    $ready || continue
    ORDER+=("$i"); DONE_[$i]=1; progressed=true
  done
  $progressed || die "the dependencies form a cycle"
done

POLICY=$(cd "$ROOT" && bash "$SCRIPT_DIR/epico-gitpolicy.sh" 2>/dev/null | jq -r '.effective // "local-only"') || POLICY=local-only

port_busy() { (exec 3<>"/dev/tcp/127.0.0.1/$1") 2>/dev/null; }

PARENT=$(dirname "$ROOT")
WT_ROOT="$PARENT/$(basename "$ROOT")-lanes"
COMMITTED=null

# Under tracked-md the branches must carry the stories: commit them once, here.
if [ "$POLICY" = tracked-md ] && ! $DRY; then
  paths=()
  for i in "${ORDER[@]}"; do paths+=(".epico/stories/${STORY[$i]}"); done
  if [ -n "$(git -C "$ROOT" status --porcelain -- "${paths[@]}" 2>/dev/null)" ]; then
    [ "$(git -C "$ROOT" symbolic-ref --short HEAD 2>/dev/null)" = "$BASE" ] ||
      die "the lane stories are uncommitted and HEAD is not '$BASE' — commit them on '$BASE' first" 3
    [ -n "$(git -C "$ROOT" diff --cached --name-only)" ] && die "other changes are staged — commit or unstage them first" 3
    git -C "$ROOT" config user.email >/dev/null || die "no git identity — set user.email, then re-run" 3
    # The stories' markdown, listed file by file: an `:(exclude)` pathspec for
    # .draft/ added nothing at all under git 2.53 (the runner's), exit 0.
    mds=()
    while IFS= read -r f; do mds+=("$f"); done < <(cd "$ROOT" && find "${paths[@]}" -type f -name '*.md' -not -path '*/.draft/*' | sort)
    [ "${#mds[@]}" -gt 0 ] || die "the lane stories have no markdown to commit" 3
    git -C "$ROOT" add -- "${mds[@]}" || die "git add of the lane stories failed" 3
    git -C "$ROOT" commit -q -m "docs(lanes): plan $NAME" -- "${mds[@]}" || die "commit of the lane stories failed" 3
    COMMITTED=$(git -C "$ROOT" rev-parse --short HEAD | jq -R .)
  fi
fi

OUT_LANES='[]'
for i in "${ORDER[@]}"; do
  s=${STORY[$i]} branch="lane/$NAME/$i-${SLUG[$i]}" wt="$WT_ROOT/$NAME-$i"
  read -r -a deps <<<"${DEPS[$i]}"
  wait_for='[]' from=$BASE
  if [ "${#deps[@]}" -eq 1 ]; then from="lane/$NAME/${deps[0]}-${SLUG[${deps[0]}]}"
  elif [ "${#deps[@]}" -gt 1 ]; then wait_for=$(printf '%s\n' "${deps[@]}" | jq -R 'tonumber' | jq -s .); fi
  port=$((PORT_BASE + 10 * i)) port_written=false

  if ! $DRY; then
    if grep -qx "worktree $wt" < <(git -C "$ROOT" worktree list --porcelain); then
      : # reused
    else
      [ ! -e "$wt" ] || die "lane $i: $wt exists and is not a worktree of this repository" 3
      mkdir -p "$WT_ROOT"
      if git -C "$ROOT" show-ref --verify -q "refs/heads/$branch"; then
        git -C "$ROOT" worktree add -q "$wt" "$branch" >/dev/null 2>&1 || die "lane $i: git worktree add failed" 3
      else
        git -C "$ROOT" worktree add -q -b "$branch" "$wt" "$from" >/dev/null 2>&1 || die "lane $i: git worktree add failed (from $from)" 3
      fi
    fi
    if [ "$POLICY" != tracked-md ] && [ ! -e "$wt/.epico" ]; then ln -s "$ROOT/.epico" "$wt/.epico"; fi
    if port_busy "$port"; then
      echo "lanes-setup.sh: lane $i: port $port is in use — not written" >&2
    elif git -C "$wt" check-ignore -q .env.local 2>/dev/null; then
      touch "$wt/.env.local"
      sed -i.bak -e '/^PORT=/d' -e '/^EPICO_LANE_PORT=/d' "$wt/.env.local" && rm -f "$wt/.env.local.bak"
      printf 'PORT=%s\nEPICO_LANE_PORT=%s\n' "$port" "$port" >>"$wt/.env.local"
      port_written=true
    else
      echo "lanes-setup.sh: lane $i: .env.local is not git-ignored in $wt — port $port not written" >&2
    fi
  fi

  cmd="cd $(printf '%q' "$wt") && claude \"/epico:epico stories run ${s%%-*}\""
  OUT_LANES=$(jq -c --argjson i "$i" --arg s "$s" --arg b "$branch" --arg f "$from" --arg w "$wt" \
    --argjson p "$port" --argjson pw "$port_written" --argjson wf "$wait_for" --arg c "$cmd" \
    '. + [{id: $i, story: $s, branch: $b, base: $f, worktree: $w, port: $p, port_written: $pw, wait_for: $wf, command: $c}]' <<<"$OUT_LANES")
done

jq -n --arg plan "$NAME" --arg pol "$POLICY" --argjson c "$COMMITTED" --argjson l "$OUT_LANES" --argjson dry "$DRY" \
  --argjson o "$(printf '%s\n' "${ORDER[@]}" | jq -R 'tonumber' | jq -s .)" \
  '{plan: $plan, policy: $pol, dry: $dry, committed: $c, lanes: $l, merge_order: $o}'
