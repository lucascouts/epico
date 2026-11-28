#!/usr/bin/env bash
# Read-only token and wall-clock telemetry for a Claude Code session transcript.
#
# Prefer the native sources: OpenTelemetry (`claude_code.token.usage`, split by
# `query_source` main/subagent), `/usage`, or the `-p --output-format json`
# result (`modelUsage`, `total_cost_usd`). This script is the fallback for a
# session recorded without telemetry, and it reads the transcript, whose entry
# format is internal to Claude Code and can change on any release.
#
# Usage: story-telemetry.sh [--transcript <path>] [--since <ts>] [--until <ts>]
#                           [--project-dir <dir>] [--window <tokens>] [--help]
#   --transcript  a session transcript JSONL. Default: the most recently
#                 modified transcript for --project-dir under
#                 ${CLAUDE_CONFIG_DIR:-~/.claude}/projects/<slug>/. Sub-agent
#                 transcripts in <session>/subagents/ are read with it
#   --since       ISO-8601 instant; events strictly before it are excluded
#   --until       ISO-8601 instant; events strictly after it are excluded
#   --project-dir the project whose transcripts to search (default: cwd)
#   --window      override the context window in tokens. Normally not needed:
#                 the window is derived from the model the transcript records
#                 (Haiku 200k, every other family 1M; 200k for all when
#                 CLAUDE_CODE_DISABLE_1M_CONTEXT=1)
#
# Output: one JSON object on stdout —
#   {transcript, window: {since, until}, wall_clock_seconds,
#    events, unique_messages, models: [...],
#    main:     {messages, input, cache_creation, cache_read, output},
#    subagent: {messages, input, cache_creation, cache_read, output},
#    subagent_split_verified,
#    context:  {tokens, model, family, window, used_pct, band,
#               thresholds: {high, efficient}, at}}
#
# WHAT `context` MEASURES. How full the orchestrator's context window is right
# now: the prompt size of the LAST main-thread message — input + cache_creation
# + cache_read, the whole prompt that message was sent with. Sub-agents are
# excluded, since each has its own window. After a compaction the next message
# is small again, which is the point: this is the window's current fill, not
# the session's spend. Run mode reads `band` to decide whether validate or
# refine still fits in this session (references/run-mode.md, "End of Run").
#
# THE BANDS. Quality degrades with fill long before the window is full, and
# the knee sits at a different size per family. `high` = highly efficient,
# `efficient` = still efficient, `degraded` = move to a new session:
#   Haiku (200k window)             high <= 100k (50%)   efficient <= 150k (75%)
#   Sonnet, Opus, Fable (1M window) high <= 200k (20%)   efficient <= 400k (40%)
# With CLAUDE_CODE_DISABLE_1M_CONTEXT=1 in the environment every family runs on
# a 200k window and takes the Haiku bands.
# With --window, each threshold is the lower of its token figure and its
# percentage of that window. Never pass --window from a guess: the window is
# derived from the model the transcript records.
#
# Exit codes:
#   0  telemetry computed (including an empty window — zeros, not an error)
#   2  invalid input: unknown flag, transcript not found, no transcript for
#      the project, or jq missing. Nothing on stdout.
#
# WHY TOKENS AND NOT DOLLARS. The transcript carries `message.usage` and no
# price. Converting here would mean shipping a price table inside the plugin,
# and a stale table reports a wrong number wearing the clothes of a measured
# one. The reader knows the current prices; this script reports what was
# actually spent in tokens, which does not age.
#
# WHY DEDUPLICATION IS NOT OPTIONAL. The transcript writes one event per
# content block and REPEATS the same `message.usage` on each, so summing events
# instead of messages inflates every figure by the number of content blocks
# each message carries. So usage is summed per DISTINCT `message.id`, and both
# counts are emitted side by side so a consumer can see the deduplication happened rather than trust that it did.
#
# TWO STREAM SHAPES MARK A SUB-AGENT DIFFERENTLY, and both are read. An
# interactive session transcript carries `isSidechain` on every assistant event;
# a `claude -p` stream has no `isSidechain` at all and marks a child by a
# non-null `parent_tool_use_id` instead. Reading only the first would attribute
# every sub-agent token to the orchestrator, silently, on exactly the runs where
# delegation is what you are trying to measure.
#
# WHY `subagent_split_verified` EXISTS. It is `true` once this run actually saw
# a child event by either marker, and `false` when it did not — so a zeroed
# `subagent` block means "none seen", never "confirmed none".
#
# This script writes NO files, ever, and makes no network call.

set -euo pipefail

USAGE='Usage: story-telemetry.sh [--transcript <path>] [--since <ts>] [--until <ts>] [--project-dir <dir>] [--window <tokens>]'

die() { printf '%s\n' "$*" >&2; exit 2; }

TRANSCRIPT=""
SINCE=""
UNTIL=""
PROJECT_DIR=""
WINDOW=""

while [[ $# -gt 0 ]]; do
  case "$1" in
    --help|-h)
      cat <<'HELP'
Usage: story-telemetry.sh [--transcript <path>] [--since <ts>] [--until <ts>] [--project-dir <dir>] [--window <tokens>]

Read-only token and wall-clock telemetry for a Claude Code session transcript.
Reports tokens, never money: the transcript carries usage and no price, and a
price table shipped here would age into a confident wrong answer.

  --transcript <path>   session transcript JSONL (default: the most recently
                        modified one for the project)
  --since <ts>          ISO-8601 instant; drop events before it
  --until <ts>          ISO-8601 instant; drop events after it
  --project-dir <dir>   project whose transcripts to search (default: cwd)
  --window <tokens>     override the window derived from the model (200k Haiku, 1M others)

Output: one JSON object on stdout. Usage sums are deduplicated by message.id —
the transcript repeats the same usage on every content block of a message, and
`events` beside `unique_messages` is how you can see that happened.

Exit: 0 computed (an empty window is zeros, not an error) · 2 invalid input.
HELP
      exit 0
      ;;
    --transcript) [[ $# -ge 2 ]] || die "--transcript needs a value"; TRANSCRIPT="$2"; shift 2 ;;
    --since)      [[ $# -ge 2 ]] || die "--since needs a value";      SINCE="$2";      shift 2 ;;
    --until)      [[ $# -ge 2 ]] || die "--until needs a value";      UNTIL="$2";      shift 2 ;;
    --project-dir)[[ $# -ge 2 ]] || die "--project-dir needs a value";PROJECT_DIR="$2";shift 2 ;;
    --window)     [[ $# -ge 2 ]] || die "--window needs a value";     WINDOW="$2";     shift 2 ;;
    *) die "unknown argument: $1"$'\n'"$USAGE" ;;
  esac
done

command -v jq >/dev/null 2>&1 || die "jq is required and was not found on PATH"
[[ -z "$WINDOW" || "$WINDOW" =~ ^[1-9][0-9]*$ ]] || die "--window must be a positive integer of tokens: $WINDOW"

# --- Resolve the transcript -------------------------------------------------
# Claude Code stores a project's transcripts under a slug of its absolute path
# with every non-alphanumeric run collapsed to a single '-'. Derived here, not
# guessed: the caller can always override with --transcript.
if [[ -z "$TRANSCRIPT" ]]; then
  PROJECT_DIR="${PROJECT_DIR:-$PWD}"
  [[ -d "$PROJECT_DIR" ]] || die "not a directory: $PROJECT_DIR"
  abs=$(cd "$PROJECT_DIR" && pwd)
  # The slug is the directory the session STARTED in, which the shell may have
  # left: a run that `cd`s into a sub-repo found no transcript and the context
  # band went unmeasured in 29 of 78 ratatoskrr story sessions (2026-11-25
  # sweep, R4). So walk up from the directory given to the nearest ancestor
  # whose transcript directory holds a transcript — a directory can exist with
  # none, holding only another session's sub-agent folder.
  dir="$abs" root=""
  while :; do
    slug=$(printf '%s' "$dir" | sed 's/[^a-zA-Z0-9]/-/g')
    cand="${CLAUDE_CONFIG_DIR:-$HOME/.claude}/projects/$slug"
    if [[ -d "$cand" ]] && [[ -n "$(find "$cand" -maxdepth 1 -type f -name '*.jsonl' -print -quit 2>/dev/null)" ]]; then
      root="$cand"; break
    fi
    [[ "$dir" == / ]] && break
    dir=$(dirname "$dir")
  done
  [[ -n "$root" ]] || die "no transcript directory for $abs or any directory above it (looked under ${CLAUDE_CONFIG_DIR:-$HOME/.claude}/projects/)"
  # Most recently modified .jsonl, portable: no GNU find -printf, no ls parsing.
  newest=""
  while IFS= read -r -d '' f; do
    [[ -z "$newest" || "$f" -nt "$newest" ]] && newest="$f"
  done < <(find "$root" -maxdepth 1 -type f -name '*.jsonl' -print0 2>/dev/null)
  [[ -n "$newest" ]] || die "no .jsonl transcript found in $root"
  TRANSCRIPT="$newest"
fi

[[ -f "$TRANSCRIPT" ]] || die "transcript not found: $TRANSCRIPT"
[[ -r "$TRANSCRIPT" ]] || die "transcript not readable: $TRANSCRIPT"

# --- Compute ----------------------------------------------------------------
# One jq pass. `--slurp` is deliberate: the deduplication needs every event in
# hand at once, and a transcript is a session's worth of lines, not a stream.
# A malformed line is SKIPPED rather than fatal (`fromjson? // empty`) — a
# transcript can be truncated mid-write by a session that is still running, and
# refusing to report anything because the last line is half-written would make
# this unusable exactly while a session is live.
jq -R -s \
  --arg transcript "$TRANSCRIPT" \
  --arg since "$SINCE" \
  --arg until "$UNTIL" \
  --arg window "$WINDOW" \
  --arg no1m "${CLAUDE_CODE_DISABLE_1M_CONTEXT:-}" \
  '
  # `fromdateiso8601` refuses fractional seconds and a numeric offset, and a
  # transcript carries both (`2026-01-02T03:04:05.678Z`). Normalise before
  # parsing rather than after failing: a timestamp this script cannot read is a
  # wall clock it would silently report as 0.
  def ts2epoch:
    sub("\\.[0-9]+"; "") | sub("\\+00:?00$"; "Z") | fromdateiso8601;

  def within($ts):
    ($since == "" or ($ts != null and $ts >= $since)) and
    ($until == "" or ($ts != null and $ts <= $until));

  def sums:
    { messages: length,
      input:          (map(.input_tokens // 0)                | add // 0),
      cache_creation: (map(.cache_creation_input_tokens // 0) | add // 0),
      cache_read:     (map(.cache_read_input_tokens // 0)     | add // 0),
      output:         (map(.output_tokens // 0)               | add // 0) };

  [ split("\n")[] | select(length > 0) | (fromjson? // empty) ]
  | map(select(.type == "assistant" and (.message.usage != null) and within(.timestamp)))
  as $events
  |
  # One entry per distinct message.id — the usage is identical on every event
  # that repeats it, so the first is representative. An event with no id is
  # kept on its own (it cannot be a repeat of anything).
  ( $events
    | group_by(.message.id // .uuid)
    | map({ sidechain: (.[0].isSidechain == true or (.[0].parent_tool_use_id != null)),
            timestamp: .[0].timestamp,
            model:     .[0].message.model,
            usage:     .[0].message.usage }) ) as $messages
  |
  ( [ $events[] | .timestamp | select(. != null) ] | sort ) as $stamps
  |
  ( [ $messages[] | select(.sidechain | not) ] | sort_by(.timestamp // "") | last ) as $last
  |
  ( if $last == null then null
    else ($last.usage | (.input_tokens // 0) + (.cache_creation_input_tokens // 0)
                        + (.cache_read_input_tokens // 0)) end ) as $ctx
  |
  { transcript: $transcript,
    window: { since: (if $since == "" then null else $since end),
              until: (if $until == "" then null else $until end) },
    started: ($stamps | first),
    ended:   ($stamps | last),
    wall_clock_seconds:
      (if ($stamps | length) > 1
       then (($stamps | last | ts2epoch) - ($stamps | first | ts2epoch))
       else 0 end),
    events: ($events | length),
    unique_messages: ($messages | length),
    models: ([ $messages[] | .model | select(. != null) ] | unique),
    main:     ([ $messages[] | select(.sidechain | not) | .usage ] | sums),
    subagent: ([ $messages[] | select(.sidechain)       | .usage ] | sums),
    subagent_split_verified: ([ $messages[] | .sidechain ] | any),
    context: ( ($last.model // null) as $model
               | (if $model != null and ($model | test("haiku"; "i")) then "haiku"
                  elif $model == null then null else "other" end) as $family
               | ($no1m == "1" or ($no1m | ascii_downcase) == "true") as $capped
               | (if $family == "haiku" or $capped then {w: 200000, h: 100000, e: 150000, hp: 50, ep: 75}
                  else {w: 1000000, h: 200000, e: 400000, hp: 20, ep: 40} end) as $f
               | (if $window == "" then $f.w else ($window | tonumber) end) as $w
               | ([$f.h, ($w * $f.hp / 100 | floor)] | min) as $hi
               | ([$f.e, ($w * $f.ep / 100 | floor)] | min) as $ef
               | { tokens: $ctx,
                   model: $model,
                   family: $family,
                   window: (if $ctx == null then null else $w end),
                   window_source: (if $window != "" then "flag" elif $capped and $family != "haiku" then "disable-1m" else "model" end),
                   used_pct: (if $ctx == null then null else ($ctx * 100 / $w | floor) end),
                   band: (if $ctx == null then null
                          elif $ctx <= $hi then "high"
                          elif $ctx <= $ef then "efficient"
                          else "degraded" end),
                   thresholds: {high: $hi, efficient: $ef},
                   at: ($last.timestamp // null) } )
  }
  ' < <(cat "$TRANSCRIPT"; [[ -d "${TRANSCRIPT%.jsonl}" ]] && find "${TRANSCRIPT%.jsonl}" -path '*subagents*' -type f -name '*.jsonl' -exec cat {} + 2>/dev/null; true)

exit 0
