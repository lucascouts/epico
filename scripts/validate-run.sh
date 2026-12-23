#!/usr/bin/env bash
# Runs a story's Validation commands and generated-gate commands, and writes the
# Auditor's Part 1 report — so the deterministic half of validation costs seconds
# instead of a sub-agent's turns.
#
#   validate-run.sh --story <dir> [--only <id,id,...> | --since-last | --dry] [--timeout <s>]
#                   [--baseline [--base-ref <ref>]]
#
# Reads tasks.md. Every [x] sub-task's `Validation:` field is run from its first
# backtick span — and a field with more than one span is JUDGE once that first
# command passes, since the script cannot know what "with the server running"
# asks of the second; its `Tests:` path must exist; its group's `Commit:` message must
# be in git log. A [~] sub-task is SKIP with its qualifier. Every Quality Gate
# whose text carries a backtick command is run the same way. What cannot be run
# — a prose check, a span that is a file name, a span holding a `<placeholder>`,
# a gate with no command — is JUDGE:
# the Auditor settles those, and only those. Entries sharing a command run it
# once per invocation and share its result: they check the same tree.
#
# Every run records its fixed point: `head` (the commit) and `tree` (the work
# tree outside .epico/, ignored files left out, as a git tree id written from a
# throwaway index — the user's index is never touched), and each entry's
# `source` line from tasks.md.
#
# --since-last revalidates from that fixed point. It diffs the recorded tree
# against the current one and re-runs the failed entries, the entries whose
# source changed or are new, and what the changed paths can reach:
#   unchanged      nothing outside .epico/ changed — nothing more
#   same-versions  only lockfiles changed, every resolved name@version the same
#                  (lib-lock-versions.sh) — every gate as well
#   code           anything else, or a lockfile that moved or cannot be read —
#                  everything
#   full           no fixed point to trust: no previous run, none recorded, the
#                  recorded tree gone, history rewritten, no git — everything
# Every other entry keeps its result, marked `kept`. The rule, its reason and
# each changed path with its class are written under `scope`: the proof that
# what was not re-run could not have changed.
#
# --only re-runs the named entries (sub-task ids, gate:<text prefix>, or a bare
# gate id such as Q13) and keeps every other entry of the previous run, with no
# proof — for a targeted check. A gate prefix ending in a digit stops at a token
# boundary (Q1 is not Q13), and an id that matches no entry is bad usage, listing the valid ones:
# a silent no-match only repeated the old FAIL (links.avfarma 016, 2026-11-25 sweep).
#
# --timeout caps each command, default 1800 s. The old 300 s cut real suites
# (`make check` ~11 min, `ci-local` ~26 min) in 39 transcripts of the 2026-11
# sweep, each relaunched by hand; a cut command is FAIL with qualifier
# `timeout`, so it reads apart from a red one. A failed command's output is kept
# at .draft/validation-logs/<entry>.log and named in its detail, so nobody
# re-runs a 30-min gate only to read why it failed. Each entry records its
# `duration_s`; with no --timeout given, an entry's cap is the larger of 1800 s
# and three times its last duration, so a 40-min suite is never cut twice.
#
# The host is part of the evidence: `host` records the 1-minute load and the
# core count, a FAIL run while the load exceeded the cores says so in its
# detail — host load from another
# project failed gates that were green alone (2026-11-25 sweep, O2/A6/R11).
# Nothing goes to stderr for it: a caller that merges the streams would read the
# warning as the start of the JSON, as three CI cases did on a loaded runner.
# .draft/validation-run.progress holds one line per entry as it starts (index,
# total, estimate from its last duration) and a last line when the run ends:
# the orchestrator answers "what is the status?" from it, not from a guess.
#
# --dry runs nothing and writes nothing: it checks that every command the plan
# would run can run — its first word resolves, a `pnpm|npm|yarn|bun <script>`
# names a script in package.json, a `make <target>` names a target in a
# Makefile — and prints {story, ok, checked, problems[]}, exit 1 on a problem.
# Phase 3 runs it so a wrong Validation line is fixed in the plan, not found by
# the first validation (4 of 5 stories in pugacode/distrohub, 2026-11-25 D8).
#
# --baseline re-runs each gate that FAILed on the base the story started from
# (the merge-base with the default branch, or --base-ref), in a throwaway
# worktree that reuses the project's installed dependencies (node_modules,
# .venv, venv, vendor, linked, never copied or installed). Red there too, with a
# real failure — not 126/127 (no such command) and not a timeout, which say the
# base could not run it — the gate is SKIP with qualifier `red-on-base <sha>`:
# not the story's defect, and named in the closing's Not verified line instead
# of argued again by every story. Green on base, it stays FAIL and says the
# story broke it. The worktree is removed on exit.
#
# Writes .draft/validation-run.json (the machine form) and
# .draft/validation-report.yaml (the schema validate-mode.md defines, with
# verdict pass | fail | pending — pending while a JUDGE entry is open), each
# through a temporary file and a rename.
# Output: one JSON line {verdict, pass, fail, skip, judge, report}, plus
# {scope, rerun, kept} under --since-last.
# Exit 0 on pass or pending, 1 on fail, 2 on bad usage.

set -euo pipefail

usage() { sed -n '5,5p' "${BASH_SOURCE[0]}" | sed 's/^# \{0,1\}//'; }

STORY="" ONLY="" SINCE=0 DRY=0 BASELINE=0 BASE_REF="" TIMEOUT=1800 TIMEOUT_GIVEN=0
while [ $# -gt 0 ]; do
  case "$1" in
    --story) STORY="${2-}"; shift 2 ;;
    --only) ONLY="${2-}"; shift 2 ;;
    --since-last) SINCE=1; shift ;;
    --dry) DRY=1; shift ;;
    --baseline) BASELINE=1; shift ;;
    --base-ref) BASE_REF="${2-}"; BASELINE=1; shift 2 ;;
    --timeout) TIMEOUT="${2-}"; TIMEOUT_GIVEN=1; shift 2 ;;
    -h | --help) usage; exit 0 ;;
    *) echo "validate-run.sh: unknown argument: $1" >&2; usage >&2; exit 2 ;;
  esac
done
if [ -z "$STORY" ] || [ ! -f "$STORY/tasks.md" ]; then
  echo "validate-run.sh: --story <dir> is required and must hold tasks.md" >&2; exit 2
fi
if [ -n "$ONLY" ] && [ "$SINCE" = 1 ]; then
  echo "validate-run.sh: --only and --since-last cannot be combined — one names the entries, the other proves them" >&2; exit 2
fi
case "$TIMEOUT" in '' | *[!0-9]*) echo "validate-run.sh: --timeout takes whole seconds" >&2; exit 2 ;; esac
command -v jq >/dev/null || { echo "validate-run.sh: jq is required" >&2; exit 2; }
# shellcheck source=scripts/lib-lock-versions.sh
. "$(dirname "${BASH_SOURCE[0]}")/lib-lock-versions.sh"

STORY="$(cd "$STORY" && pwd)"
# The project root holds .epico/: stories live at .epico/stories/<dir> or
# .epico/archive/<dir>, so it is three levels up.
ROOT="$(cd "$STORY/../../.." && pwd)"
DRAFT="$STORY/.draft"
JSON="$DRAFT/validation-run.json" YAML="$DRAFT/validation-report.yaml"
[ "$DRY" = 1 ] || mkdir -p "$DRAFT"

# One row per entry, fields split by \x1f: kind, id, box, command-or-text,
# tests-path, commit-msg, and the whole text when it holds more than one span. Not TAB: `read` folds runs of whitespace separators,
# which shifts every field after an empty one.
# Sub-task fields are collected until the next box; a group's Commit applies to
# the sub-task it is written under (the last one of the group, by convention).
entries() {
  awk '
    function flush() {
      if (id != "") printf "sub\037%s\037%s\037%s\037%s\037%s\037%s\n", id, box, val, tst, cmt, more
      id = ""; val = ""; tst = ""; cmt = ""; more = ""
    }
    function span(s,   a) { if (match(s, /`[^`]+`/)) return substr(s, RSTART + 1, RLENGTH - 2); return "" }
    function spans(s,   c) { c = s; return gsub(/`[^`]+`/, "", c) }
    /^## Quality Gates/ { flush(); gates = 1; next }
    /^## / { flush(); gates = 0; next }
    gates && /^- \[[ x~]\] / {
      b = substr($0, 4, 1); t = substr($0, 7)
      printf "gate\037%s\037%s\037%s\037\037\037%s\n", t, b, span(t), (spans(t) > 1 ? t : ""); next
    }
    /^[[:space:]]*- \[[ x~]\] [0-9]+\.[0-9]+/ {
      flush(); box = substr($0, index($0, "[") + 1, 1)
      s = $0; sub(/^[[:space:]]*- \[[ x~]\] /, "", s); split(s, w, /[ :—-]/); id = w[1]
      if (box == "~") { q = $0; sub(/.*\(/, "", q); sub(/[:)].*/, "", q); val = q }
      next
    }
    /^- \[[ x~]\] / { flush(); next }
    id != "" && /^[[:space:]]+- Validation:/ && box != "~" {
      val = span($0); if (val == "") val = "!" substr($0, index($0, ":") + 2)
      if (spans($0) > 1) more = substr($0, index($0, ":") + 2)
    }
    # The path is the last span before the scenarios: `Type · \`path\` — …`, and an
    # E2E line carries the tool first, `E2E · \`tool\` · \`path\` — …` (tasks.md, Tests Field).
    id != "" && /^[[:space:]]+- Tests:/ { t = $0; if (index(t, "·")) { t = substr(t, index(t, "·")); if (index(t, " — ")) t = substr(t, 1, index(t, " — ")); tst = ""; while (match(t, /`[^`]+`/)) { tst = substr(t, RSTART + 1, RLENGTH - 2); t = substr(t, RSTART + RLENGTH) } } }
    id != "" && /^[[:space:]]+- Commit:/ { c = $0; sub(/^[^"]*"/, "", c); sub(/".*$/, "", c); cmt = c }
    END { flush() }' "$STORY/tasks.md"
}

runnable() {  # <command> — is its first word something the shell can run?
  local first
  # A `<job>`-style placeholder means the span describes a command rather than
  # being one: run, it fails on the placeholder and reads as the check failing.
  # A redirection (`cmd <in >out`) has a space or no closing `>` and passes.
  if grep -qE '<[A-Za-z][A-Za-z0-9_-]*>' <<< "$1"; then return 1; fi
  first="$(printf '%s' "$1" | sed -E 's/^([A-Za-z_][A-Za-z0-9_]*=[^ ]* +)*//' | awk '{print $1}')"
  [ -n "$first" ] || return 1
  case "$first" in
    */*) [ -x "$ROOT/$first" ] || [ -x "$first" ] ;;
    *) command -v "$first" >/dev/null 2>&1 ;;
  esac
}

# Output goes to a file, not a pipe, and the command runs in its own session:
# a `cargo run &` inside a gate kept a captured pipe open until the timeout
# (300 s lost in a rust run). The session is killed once the command returns,
# so a server it started never outlives its check.
run_cmd() {  # <command> <entry id> <timeout s> [<dir>] — prints "<exit>\t<evidence line>\t<kept log, relative to the story>"
  local log sidf code evidence kept="" name
  log="$(mktemp)" sidf="$(mktemp)"
  set +e
  # --fork makes setsid succeed even where this shell's job is a group leader;
  # the new session's leader writes its own pid, which names the group to kill.
  # shellcheck disable=SC2016  # $$ and $0 belong to the inner bash
  (cd "${4:-$ROOT}" && setsid --fork --wait bash -c 'echo "$$" > "$0"; exec timeout "$1" bash -c "$2"' "$sidf" "$3" "$1") </dev/null >"$log" 2>&1
  code=$?
  set -e
  if [ -s "$sidf" ]; then kill -TERM -- "-$(cat "$sidf")" 2>/dev/null || true; fi
  if [ "$code" -eq 124 ]; then
    evidence="timed out after ${3}s"
  else
    evidence="$(tr -d '\r' < "$log" | sed -E 's/\x1b\[[0-9;]*[A-Za-z]//g' | runner_totals)"
  fi
  name="$(printf '%s' "$2" | tr -c 'A-Za-z0-9._-' '_' | cut -c1-60)"
  if [ "$code" -ne 0 ] && [ -s "$log" ]; then
    mkdir -p "$DRAFT/validation-logs"; mv -f "$log" "$DRAFT/validation-logs/$name.log"; kept=".draft/validation-logs/$name.log"
  else
    rm -f "$log" "$DRAFT/validation-logs/$name.log"
  fi
  rm -f "$sidf"
  printf '%s\t%s\t%s\n' "$code" "$(printf '%s' "$evidence" | tr '\t' ' ' | cut -c1-200)" "$kept"
}

# cargo prints one "test result:" per test binary and ends on the doc-test one,
# often "0 passed" — so the last line alone reads as if nothing ran. With more
# than one summary, they are added up; any other output keeps its last line.
runner_totals() {
  local out
  out="$(cat)"
  printf '%s' "$out" | grep -oE 'test result: [a-z]+\. [0-9]+ passed; [0-9]+ failed' |
    awk '{ p += $4; f += $6; n++ } END { if (n > 1) printf "cargo test: %d passed, %d failed in %d binaries", p, f, n }' |
    grep . || printf '%s' "$out" | awk 'NF' | tail -1
}


# The work tree as it is now, as a git tree id: tracked and untracked files,
# ignored ones and every .epico/ left out — the story's own bookkeeping is not
# code, and counting it would make every revalidation a full one. Built in a
# throwaway copy of the index (the copy keeps git's stat cache, so unchanged
# files are not hashed again); the user's index is never touched.
fingerprint() {
  local idx tmp tree=""
  tmp="$(mktemp)" || return 0
  idx="$(git -C "$TOP" rev-parse --git-path index)"
  case "$idx" in /*) ;; *) idx="$TOP/$idx" ;; esac
  # -p keeps the index's mtime, which git's racy-git check reads
  # (Documentation/technical/racy-git.txt): an entry whose mtime is not older
  # than the index's is re-read. A fresh mtime on the copy made a same-size
  # edit in that second look clean wherever git compares whole seconds.
  if [ -f "$idx" ]; then cp -p "$idx" "$tmp"; else rm -f "$tmp"; fi
  if GIT_INDEX_FILE="$tmp" git -C "$TOP" add -A -- . ':(exclude,glob)**/.epico/**' >/dev/null 2>&1 &&
    GIT_INDEX_FILE="$tmp" git -C "$TOP" rm -r -q --cached --ignore-unmatch -- ':(glob)**/.epico/**' >/dev/null 2>&1; then
    tree="$(GIT_INDEX_FILE="$tmp" git -C "$TOP" write-tree 2>/dev/null || true)"
  fi
  rm -f "$tmp" "$tmp.lock"
  printf '%s' "$tree"
}

lock_same() {  # <path> — do the recorded tree and the current one resolve the same name@version set?
  local a b
  a="$(git -C "$TOP" cat-file -p "$PREV_TREE:$1" 2>/dev/null | lock_versions "${1##*/}")" || return 1
  b="$(git -C "$TOP" cat-file -p "$TREE:$1" 2>/dev/null | lock_versions "${1##*/}")" || return 1
  [ "$a" = "$b" ]
}

# Sets RULE, REASON and CHANGED (a JSON array of {path, class}) for
# --since-last. Anything it cannot prove falls back to `full`, with the reason:
# when a proof is missing, the slower correct path.
scope_rule() {
  local path class moved="" since="${PREV_HEAD:0:7}" rows=()
  if [ "$PREV_OK" != 1 ]; then RULE=full REASON="no previous run"; return; fi
  if [ -z "$TOP" ]; then RULE=full REASON="not a git repository"; return; fi
  if [ -z "$PREV_TREE" ] || [ -z "$TREE" ]; then RULE=full REASON="the previous run recorded no fixed point"; return; fi
  if ! git -C "$TOP" cat-file -e "$PREV_TREE^{tree}" 2>/dev/null; then
    RULE=full REASON="the recorded tree ${PREV_TREE:0:7} is gone from the repository"; return
  fi
  if [ -n "$PREV_HEAD" ] && ! git -C "$TOP" merge-base --is-ancestor "$PREV_HEAD" HEAD 2>/dev/null; then
    RULE=full REASON="history rewritten since $since: the recorded commit is not an ancestor of HEAD"; return
  fi
  while IFS= read -r path; do
    [ -n "$path" ] || continue
    case "${path##*/}" in
      package-lock.json | npm-shrinkwrap.json | go.sum | Cargo.lock | uv.lock | poetry.lock | composer.lock | Gemfile.lock)
        class=lock
        lock_same "$path" || moved="${moved:+$moved, }$path" ;;
      *) class=code ;;
    esac
    rows+=("$path"$'\x1f'"$class")
  done < <(git -C "$TOP" diff-tree -r --name-only --no-renames "$PREV_TREE" "$TREE")
  CHANGED="$(printf '%s\n' "${rows[@]+"${rows[@]}"}" |
    jq -Rc 'select(length > 0) | split("\u001f") | {path: .[0], class: .[1]}' | jq -sc '.')"
  if [ "${#rows[@]}" -eq 0 ]; then
    RULE=unchanged REASON="nothing outside .epico/ changed since $since"
  # Not `printf | grep -q`: grep leaves at the first match, and under pipefail
  # the writer's SIGPIPE read as "no code changed": often at 500 paths, always at 1,000.
  # 2>/dev/null: with SIGPIPE ignored, as on a CI runner, the writer reports it instead.
  elif grep -q $'\x1fcode$' < <(printf '%s\n' "${rows[@]}" 2>/dev/null); then
    RULE=code REASON="code changed since $since"
  elif [ -n "$moved" ]; then
    RULE=code REASON="a resolved version moved, or the lockfile cannot be read: $moved"
  else
    RULE=same-versions REASON="only lockfiles changed since $since, every resolved version the same"
  fi
}

prev_entry() {  # <kind> <id> — the previous run's entry, or nothing
  printf '%s' "$PREV" | jq -c --arg k "$1" --arg i "$2" 'first(.[] | select(.kind == $k and .id == $i)) // empty'
}

only_match() {  # <kind> <id> <want> — does one --only id name this entry?
  local p
  if [ "$1" = sub ]; then [ "$3" = "$2" ]; return; fi
  case "$3" in
    gate:*) p="${3#gate:}" ;;
    [0-9]*.[0-9]*) return 1 ;;  # a sub-task id never names a gate
    *) p="$3" ;;
  esac
  p="${p%"${p##*[![:space:]]}"}"
  [ -n "$p" ] || return 1
  [ "$2" = "$p" ] && return 0
  # A prefix ending in a digit ends at a token boundary: Q1 names "Q1 — …",
  # never "Q13 — …"; a word prefix still matches part of a word.
  [ "${2#"$p"}" != "$2" ] || return 1
  [[ "$p" == *[0-9] && "${2:${#p}:1}" == [[:alnum:]] ]] && return 1
  return 0
}

selected() {  # <kind> <id> <source json> — is this entry run (again)?
  if [ -n "$ONLY" ]; then
    local want IFS=','
    for want in $ONLY; do
      if only_match "$1" "$2" "$want"; then return 0; fi
    done
    return 1
  fi
  [ "$SINCE" = 1 ] || return 0
  case "$RULE" in full | code) return 0 ;; esac
  if [ "$RULE" = same-versions ] && [ "$1" = gate ]; then return 0; fi
  local prev
  prev="$(prev_entry "$1" "$2")"
  [ -n "$prev" ] || return 0
  [ "$(jq -r '.result' <<< "$prev")" != FAIL ] || return 0
  # Closing a gate's box after it passed is not a change to the check: compare
  # the source with the box folded to deferred-or-not, or the run's own gate
  # closes would make the next validation re-run every gate it just passed.
  local norm='if . == null then null else (del(.box) + {deferred: (.box == "~")}) end'
  [ "$(jq -c ".source // null | $norm" <<< "$prev")" = "$(jq -c "$norm" <<< "$3")" ] || return 0
  return 1
}

# Entries sharing a command check the same tree in the same invocation: the
# command runs once and every entry naming it takes the result. A command that
# changes the tree for the next one is the story's defect, not a reason to run
# the same check twice.
declare -A RAN=()

CORES="$(nproc 2>/dev/null || echo 1)"
load1() { cut -d' ' -f1 /proc/loadavg 2>/dev/null || echo 0; }
overloaded() { awk -v l="$(load1)" -v c="$CORES" 'BEGIN { exit !(l + 0 > c + 0) }'; }
PROGRESS="$DRAFT/validation-run.progress"
progress() {  # <entry id> <last duration or ""> — one line as the entry starts
  jq -nc --arg e "$1" --arg at "$(date -u +%Y-%m-%dT%H:%M:%SZ)" --arg est "$2" --argjson i "${IDX:-0}" --argjson n "${TOTAL:-0}" \
    '{entry: $e, index: $i, total: $n, started_at: $at, estimate_s: (if $est == "" then null else ($est | tonumber) end)}' >> "$PROGRESS" 2>/dev/null || true
}

check() {  # <kind> <id> <box> <value> <tests> <commit> <whole text if compound> <source json> — prints one JSON entry
  local kind=$1 id=$2 box=$3 val=$4 tst=$5 cmt=$6 more=$7 src=$8 result detail qualifier="" res code last first kept="" shared="" dur=""
  if [ "$box" = "~" ]; then
    result=SKIP qualifier="$val" detail="closed without the work"
  elif [ "$box" = " " ] && [ "$kind" = sub ]; then
    return 0  # not done yet; an open gate is exactly what validation settles
  elif [ -z "$val" ] || [ "${val#!}" != "$val" ] || ! runnable "$val"; then
    result=JUDGE detail="${val#!}"; [ -z "$detail" ] && detail="no command in the text"
  else
    if [ -n "${RAN[$val]+x}" ]; then
      IFS=$'\x1f' read -r code last first kept <<< "${RAN[$val]}"
      shared=" (run once, for $first)"
    else
      local cap="$TIMEOUT" pd t0
      pd="$(prev_entry "$kind" "$id" | jq -r '.duration_s // empty' 2>/dev/null || true)"
      if [ "$TIMEOUT_GIVEN" = 0 ] && [[ "$pd" =~ ^[0-9]+$ ]] && [ $((pd * 3)) -gt "$cap" ]; then cap=$((pd * 3)); fi
      progress "$id" "$pd"
      t0=$(date +%s)
      res="$(run_cmd "$val" "$id" "$cap")"; IFS=$'\t' read -r code last kept <<< "$res"
      dur=$(( $(date +%s) - t0 ))
      RAN[$val]="$code"$'\x1f'"$last"$'\x1f'"$id"$'\x1f'"$kept"
    fi
    if [ "$code" -eq 0 ]; then result=PASS; else result=FAIL; fi
    [ "$code" -eq 124 ] && qualifier="timeout"
    if [ "$result" = FAIL ] && overloaded; then shared="$shared (host load $(load1) on $CORES cores while it ran)"; fi
    detail="\`$val\` exit $code${last:+ — $last}${kept:+ — log: $kept}$shared"
    if [ "$result" = PASS ] && [ -n "$more" ]; then result=JUDGE detail="$detail; the rest is not run: $more"; fi
  fi
  if [ "$kind" = sub ] && { [ "$result" = PASS ] || [ "$result" = JUDGE ]; }; then
    if [ -n "$tst" ] && [ ! -e "$ROOT/$tst" ]; then result=FAIL detail="test file missing: $tst"; fi
    if [ -n "$cmt" ] && ! grep -q . < <(git -C "$ROOT" log --fixed-strings --grep="$cmt" -1 --format=%h 2>/dev/null); then
      result=FAIL detail="commit not found: \"$cmt\""
    fi
  fi
  jq -nc --arg kind "$kind" --arg id "$id" --arg result "$result" --arg detail "$detail" --arg q "$qualifier" --argjson source "$src" --arg dur "$dur" \
    '{kind: $kind, id: $id, result: $result, qualifier: (if $q == "" then null else $q end), detail: $detail, source: $source,
      duration_s: (if $dur == "" then null else ($dur | tonumber) end)}'
}

write_atomic() {  # <file> — stdin to <file> through a temporary file and a rename
  local tmp
  tmp="$(mktemp "$1.XXXXXX")"
  cat > "$tmp"
  mv -f "$tmp" "$1"
}

# The fixed point of this run, and the previous run's.
TOP="$(git -C "$ROOT" rev-parse --show-toplevel 2>/dev/null || true)"
HEAD_SHA="" TREE=""
# --dry records no fixed point: the fingerprint writes tree objects into the
# repository, and a check that promises to write nothing must not.
if [ -n "$TOP" ] && [ "$DRY" = 0 ]; then
  HEAD_SHA="$(git -C "$TOP" rev-parse --verify -q HEAD 2>/dev/null || true)"
  TREE="$(fingerprint)"
fi
PREV='[]' PREV_HEAD="" PREV_TREE="" PREV_OK=0
if [ -f "$JSON" ] && jq -e 'type == "object"' "$JSON" >/dev/null 2>&1; then
  PREV="$(jq -c '.entries // []' "$JSON")"
  PREV_HEAD="$(jq -r '.head // empty' "$JSON")"
  PREV_TREE="$(jq -r '.tree // empty' "$JSON")"
  PREV_OK=1
fi
RULE="" REASON="" CHANGED='[]'
[ "$SINCE" = 1 ] && scope_rule
KEPT_NOTE="unchanged since ${PREV_HEAD:0:7}"

ENTRIES="$(entries)"
if [ -n "$ONLY" ]; then
  IFS=',' read -ra WANTS <<< "$ONLY"
  for want in "${WANTS[@]}"; do
    hit=0
    while IFS=$'\x1f' read -r kind id _; do
      if only_match "$kind" "$id" "$want"; then hit=1; break; fi
    done <<< "$ENTRIES"
    if [ "$hit" = 0 ]; then
      echo "validate-run.sh: --only '$want' names no entry of $(basename "$STORY"). Valid ids:" >&2
      while IFS=$'\x1f' read -r kind id _; do
        [ -n "$id" ] || continue
        if [ "$kind" = gate ]; then printf '  gate:%s\n' "$id" | cut -c1-80; else printf '  %s\n' "$id"; fi
      done <<< "$ENTRIES" >&2
      exit 2
    fi
  done
fi

# plan_problem <command> — prints why the command cannot run as written, or nothing.
# What cannot be resolved without running is left to the run, never reported:
# a `<placeholder>` describes a command rather than being one, `$` / `(` / a
# backtick expand only at run time, and a span with no path, flag or operator
# is prose in backticks. A path the story's own tasks name elsewhere is one a
# sub-task creates. Each of these was a false report on real plans.
plan_problem() {
  local w first rest t mk
  case "$1" in *'<'[A-Za-z]*'>'* | *'$'* | *'('* | *'`'*) return 0 ;; esac
  read -ra w <<< "$(printf '%s' "$1" | sed -E 's/^([A-Za-z_][A-Za-z0-9_]*=[^ ]* +)*//; s/[;&|]+( |$)/ /g')"
  first="${w[0]-}"
  [ "${#w[@]}" -ge 2 ] || return 0  # one word is a name, not a command line: JUDGE territory
  if ! runnable "$1"; then
    if [[ "$first" != */* ]] && ! grep -qE '(^| )--?[A-Za-z]|[|;&]' <<< "$1"; then return 0; fi
    if [[ "$first" == */* ]] && [ "$(grep -cF -- "$first" "$STORY/tasks.md")" -gt 1 ]; then return 0; fi
    echo "'$first' is not a command here"; return 0
  fi
  case "$first" in
    pnpm | npm | yarn | bun)
      rest="${w[1]}"; [ "$rest" = run ] && rest="${w[2]-}"
      case "$rest" in '' | -* | install | i | add | remove | exec | dlx | x | ci | audit | outdated | why | ls | list | update | up | create | init) return 0 ;; esac
      [ -f "$ROOT/package.json" ] || return 0
      jq -e --arg s "$rest" '.scripts[$s] != null' "$ROOT/package.json" >/dev/null 2>&1 ||
        echo "package.json has no script '$rest'" ;;
    make)
      t=""; for rest in "${w[@]:1}"; do case "$rest" in -* | *=*) ;; *) t="$rest"; break ;; esac; done
      [ -n "$t" ] || return 0
      mk="$(find "$ROOT" -maxdepth 2 \( -name Makefile -o -name makefile -o -name GNUmakefile -o -name '*.mk' \) -not -path '*/node_modules/*' 2>/dev/null)"
      if [ -z "$mk" ]; then echo "no Makefile for target '$t'"; return 0; fi
      # shellcheck disable=SC2086  # one path per line, none with spaces at depth 2
      grep -qE "^([^#:=]*[[:space:]])?$(printf '%s' "$t" | sed 's/[][\.*^$/]/\\&/g')([[:space:]][^#:=]*)?[[:space:]]*::?([^=]|$)" $mk 2>/dev/null ||
        echo "no Makefile target '$t'" ;;
  esac
}

if [ "$DRY" = 1 ]; then
  [ -z "$ONLY" ] && [ "$SINCE" = 0 ] || { echo "validate-run.sh: --dry takes no --only or --since-last" >&2; exit 2; }
  DRY_OUT="$(printf '%s\n' "$ENTRIES" | while IFS=$'\x1f' read -r kind id box val _; do
    [ -n "$kind" ] && [ -n "$val" ] && [ "${val#!}" = "$val" ] && [ "$box" != "~" ] || continue
    why="$(plan_problem "$val")"
    jq -nc --arg id "$id" --arg c "$val" --arg p "$why" '{id: $id, command: $c, problem: (if $p == "" then null else $p end)}'
  done | jq -sc --arg story "$(basename "$STORY")" '{story: $story, ok: (all(.[]; .problem == null)), checked: length, problems: [.[] | select(.problem)]}')"
  printf '%s\n' "$DRY_OUT"
  if jq -e '.ok' <<< "$DRY_OUT" >/dev/null; then exit 0; else exit 1; fi
fi

TOTAL="$(printf '%s\n' "$ENTRIES" | grep -c . || true)"
: > "$PROGRESS"
HOST="$(jq -nc --arg l "$(load1)" --argjson c "$CORES" '{load1: ($l | tonumber? // null), cores: $c}')"
IDX=0
NEW="$(printf '%s\n' "$ENTRIES" | while IFS=$'\x1f' read -r kind id box val tst cmt more; do
  [ -n "$kind" ] || continue
  IDX=$((IDX + 1))
  src="$(jq -nc --arg box "$box" --arg command "$val" --arg tests "$tst" --arg commit "$cmt" --arg more "$more" \
    '{box: $box, command: $command, tests: $tests, commit: $commit, more: $more}')"
  if selected "$kind" "$id" "$src"; then check "$kind" "$id" "$box" "$val" "$tst" "$cmt" "$more" "$src"
  elif [ "$SINCE" = 1 ]; then prev_entry "$kind" "$id" | jq -c --arg k "$KEPT_NOTE" '. + {kept: $k}'
  else prev_entry "$kind" "$id"; fi
done | jq -sc '.')"

# "All task validations pass" is the sub-task results themselves: derived on
# every run — a revalidation included — so the Auditor never re-judges
# what the runs just proved, and a stale FAIL never outlives its fix.
NEW="$(printf '%s' "$NEW" | jq -c '
  ([.[] | select(.kind == "sub")]) as $subs
  | map(if .kind == "gate" and (.id | startswith("All task validations pass")) then
      (if any($subs[]; .result == "FAIL") then .result = "FAIL" | .detail = "a sub-task validation failed"
      elif any($subs[]; .result == "JUDGE") then .result = "JUDGE" | .detail = "waits on the JUDGE sub-tasks"
      else .result = "PASS" | .detail = "no FAIL in results[]" end) | del(.kept)
    else . end)')"
# --- Baseline: is a failing gate the story's, or the base's? -----------------
if [ "$BASELINE" = 1 ] && printf '%s' "$NEW" | jq -e 'any(.[]; .kind == "gate" and .result == "FAIL" and .qualifier != "timeout" and .source.command != "")' >/dev/null; then
  [ -n "$TOP" ] || { echo "validate-run.sh: --baseline needs a git work tree" >&2; exit 2; }
  if [ -z "$BASE_REF" ]; then
    for cand in "$(git -C "$TOP" symbolic-ref -q --short refs/remotes/origin/HEAD 2>/dev/null || true)" main master; do
      [ -n "$cand" ] && git -C "$TOP" rev-parse -q --verify "$cand^{commit}" >/dev/null 2>&1 && { BASE_REF="$cand"; break; }
    done
  fi
  BASE_SHA="$(git -C "$TOP" merge-base HEAD "${BASE_REF:-HEAD}" 2>/dev/null || true)"
  [ -n "$BASE_SHA" ] || { echo "validate-run.sh: --baseline found no base commit (pass --base-ref <ref>)" >&2; exit 2; }
  BWT="$(mktemp -d)/base"
  trap 'git -C "$TOP" worktree remove --force "$BWT" >/dev/null 2>&1 || true; rm -rf "$(dirname "$BWT")"' EXIT
  git -C "$TOP" worktree add -q --detach "$BWT" "$BASE_SHA" >/dev/null 2>&1 ||
    { echo "validate-run.sh: --baseline could not check out $BASE_SHA in a worktree" >&2; exit 2; }
  REL="${ROOT#"$TOP"}"; BROOT="$BWT$REL"
  for dep in node_modules .venv venv vendor; do
    if [ -e "$ROOT/$dep" ] && [ ! -e "$BROOT/$dep" ]; then ln -s "$ROOT/$dep" "$BROOT/$dep"; fi
  done
  SHORT="${BASE_SHA:0:7}"
  NEW="$(printf '%s' "$NEW" | jq -c '.[]' | while IFS= read -r e; do
    if jq -e '.kind == "gate" and .result == "FAIL" and .qualifier != "timeout" and .source.command != ""' <<< "$e" >/dev/null; then
      cmd="$(jq -r '.source.command' <<< "$e")"; gid="$(jq -r '.id' <<< "$e")"
      IFS=$'\t' read -r bcode blast _ <<< "$(run_cmd "$cmd" "$gid.base" "$TIMEOUT" "$BROOT")"
      if [ "$bcode" -ne 0 ] && [ "$bcode" -ne 124 ] && [ "$bcode" -ne 126 ] && [ "$bcode" -ne 127 ]; then
        jq -c --arg q "red-on-base $SHORT" --arg d "also red on base $SHORT (exit $bcode${blast:+ — $blast}): not the story's defect" \
          '.result = "SKIP" | .qualifier = $q | .detail = (.detail + "; " + $d)' <<< "$e"
      elif [ "$bcode" -eq 0 ]; then
        jq -c --arg d "green on base $SHORT: the story broke it" '.detail = (.detail + "; " + $d)' <<< "$e"
      else
        jq -c --arg d "base $SHORT could not run it (exit $bcode): no verdict on the base" '.detail = (.detail + "; " + $d)' <<< "$e"
      fi
    else printf '%s\n' "$e"; fi
  done | jq -sc '.')"
fi

verdict="$(printf '%s' "$NEW" | jq -r 'if any(.[]; .result == "FAIL") then "fail" elif any(.[]; .result == "JUDGE") then "pending" else "pass" end')"
SCOPE=null
if [ "$SINCE" = 1 ]; then
  SCOPE="$(jq -nc --arg since "$PREV_HEAD" --arg rule "$RULE" --arg reason "$REASON" --argjson changed "$CHANGED" --argjson entries "$NEW" '
    {since: (if $since == "" then null else $since end), rule: $rule, reason: $reason, changed: $changed,
     rerun: [$entries[] | select(.kept == null) | .id], kept: [$entries[] | select(.kept != null) | .id]}')"
fi
NOW="$(date -u +%Y-%m-%dT%H:%M:%SZ)"
jq -n --arg story "$(basename "$STORY")" --arg at "$NOW" --arg verdict "$verdict" --argjson entries "$NEW" \
  --arg head "$HEAD_SHA" --arg tree "$TREE" --argjson scope "$SCOPE" --argjson host "$HOST" \
  '{story: $story, generated_at: $at, generated_by: "epico-validate-run",
    head: (if $head == "" then null else $head end), tree: (if $tree == "" then null else $tree end),
    host: $host, verdict: $verdict, scope: $scope, entries: $entries}' | write_atomic "$JSON"
jq -nc --arg v "$verdict" --arg at "$(date -u +%Y-%m-%dT%H:%M:%SZ)" '{done: true, verdict: $v, finished_at: $at}' >> "$PROGRESS" 2>/dev/null || true

# JSON strings are valid YAML double-quoted scalars, so every value goes out
# through tojson and needs no escaping of its own.
jq -r '
  "story: \(.story | tojson)",
  "generated_at: \(.generated_at | tojson)",
  "generated_by: epico-validate-run",
  "head: \(.head | tojson)",
  "verdict: \(.verdict)",
  (if .scope then "scope: \(.scope.rule | tojson)", "scope_reason: \(.scope.reason | tojson)" else empty end),
  "results:",
  (.entries[] | select(.kind == "sub") |
    "  - task: \(.id | tojson)", "    result: \(.result)", "    qualifier: \(.qualifier // null | tojson)", "    detail: \(.detail | tojson)"),
  "gates:",
  (.entries[] | select(.kind == "gate") |
    "  - gate: \(.id | tojson)", "    result: \(.result)", "    evidence: \(.detail | tojson)")
' "$JSON" | write_atomic "$YAML"

jq -c --arg report "$YAML" '{verdict, pass: ([.entries[] | select(.result == "PASS")] | length),
  fail: ([.entries[] | select(.result == "FAIL")] | length), skip: ([.entries[] | select(.result == "SKIP")] | length),
  judge: ([.entries[] | select(.result == "JUDGE")] | length), report: $report}
  + (if .scope then {scope: .scope.rule, rerun: (.scope.rerun | length), kept: (.scope.kept | length)} else {} end)' "$JSON"
[ "$verdict" = fail ] && exit 1
exit 0
