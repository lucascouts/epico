#!/usr/bin/env bats
# scripts/story-telemetry.sh — token and wall-clock telemetry from a session
# transcript.
#
# The contract these cases pin, and why each one exists:
#
#   T1  --help prints usage on stdout and exits 0 (the one documented stdout
#       exception, same as archive-story.sh)
#   T2  invalid input exits 2 with NOTHING on stdout — a consumer piping into
#       jq must never receive half a document
#   T3  usage is summed per DISTINCT message.id. This is the whole reason the
#       script exists as a script instead of a one-line jq: the transcript
#       repeats the same usage on every content block
#   T4  `events` and `unique_messages` are BOTH emitted, so the deduplication
#       is visible rather than promised
#   T5  isSidechain splits orchestrator from sub-agent
#   T6  subagent_split_verified is false when no sidechain event was seen, so a
#       zeroed subagent block never reads as "confirmed none"
#   T7  --since / --until bound the window, inclusively
#   T8  an empty window is zeros at exit 0, not an error
#   T9  a malformed line is skipped, not fatal — a live session's transcript
#       can be truncated mid-write
#   T10 fractional-second timestamps produce a real wall clock (fromdateiso8601
#       refuses them raw; a normalisation bug would silently report 0)
#   T11 events that are not assistant, or carry no usage, are ignored
#   T12 `context` is the prompt size of the LAST main-thread message by time —
#       not the sum, not a sub-agent's. Run mode gates validate/refine on it
#   T13-T15 the window and the bands come from the model family, never from a
#       guess: a 200k guess on a 1M model once reported 107%
#   T16 an empty window is null context; a malformed --window exits 2
#
# Fixtures are written per case: a transcript is just JSONL, so a case that
# builds its own is readable without a fixtures directory to cross-reference.

bats_require_minimum_version 1.5.0

SCRIPT="$BATS_TEST_DIRNAME/../scripts/story-telemetry.sh"

setup() {
  TMP="$(mktemp -d "${BATS_TMPDIR:-/tmp}/telemetry.XXXXXX")"
  T="$TMP/transcript.jsonl"
}

teardown() {
  [[ -n "${TMP:-}" && -d "$TMP" ]] && rm -rf "$TMP"
  return 0
}

# msg <id> <sidechain> <timestamp> <input> <cache_creation> <cache_read> <output>
msg() {
  printf '{"type":"assistant","uuid":"u-%s-%s","isSidechain":%s,"timestamp":"%s","message":{"id":"%s","model":"claude-opus-5","usage":{"input_tokens":%s,"cache_creation_input_tokens":%s,"cache_read_input_tokens":%s,"output_tokens":%s}}}\n' \
    "$1" "$RANDOM" "$2" "$3" "$1" "$4" "$5" "$6" "$7" >> "$T"
}

@test "T1: --help prints usage on stdout and exits 0" {
  run --separate-stderr bash "$SCRIPT" --help
  [ "$status" -eq 0 ]
  [[ "$output" == Usage:* ]]
}

@test "T2: an unknown flag exits 2 with nothing on stdout" {
  run --separate-stderr bash "$SCRIPT" --frobnicate
  [ "$status" -eq 2 ]
  [ -z "$output" ]
  [[ "$stderr" == *"unknown argument"* ]]
}

@test "T2: a missing transcript exits 2 with nothing on stdout" {
  run --separate-stderr bash "$SCRIPT" --transcript "$TMP/absent.jsonl"
  [ "$status" -eq 2 ]
  [ -z "$output" ]
}

@test "T3: usage is summed once per message.id, however many events repeat it" {
  # Three events, one message: the shape the real transcript emits.
  msg m1 false 2026-09-16T10:00:00.100Z 10 20 30 40
  msg m1 false 2026-09-16T10:00:00.200Z 10 20 30 40
  msg m1 false 2026-09-16T10:00:00.300Z 10 20 30 40
  run --separate-stderr bash "$SCRIPT" --transcript "$T"
  [ "$status" -eq 0 ]
  echo "$output" | jq -e '.unique_messages == 1' > /dev/null
  echo "$output" | jq -e '.main.output == 40' > /dev/null
  echo "$output" | jq -e '.main.cache_read == 30' > /dev/null
}

@test "T4: events and unique_messages are both emitted, so the dedup is visible" {
  msg m1 false 2026-09-16T10:00:00.000Z 1 1 1 1
  msg m1 false 2026-09-16T10:00:01.000Z 1 1 1 1
  msg m2 false 2026-09-16T10:00:02.000Z 1 1 1 1
  run --separate-stderr bash "$SCRIPT" --transcript "$T"
  echo "$output" | jq -e '.events == 3' > /dev/null
  echo "$output" | jq -e '.unique_messages == 2' > /dev/null
}

@test "T5: isSidechain splits the orchestrator from the sub-agent" {
  msg m1 false 2026-09-16T10:00:00.000Z 0 0 0 100
  msg m2 true  2026-09-16T10:00:01.000Z 0 0 0 7
  run --separate-stderr bash "$SCRIPT" --transcript "$T"
  echo "$output" | jq -e '.main.output == 100' > /dev/null
  echo "$output" | jq -e '.subagent.output == 7' > /dev/null
  echo "$output" | jq -e '.main.messages == 1 and .subagent.messages == 1' > /dev/null
  echo "$output" | jq -e '.subagent_split_verified == true' > /dev/null
}

@test "T5: a claude -p stream marks a sub-agent by parent_tool_use_id, not isSidechain" {
  # The two stream shapes differ, and reading only isSidechain would attribute
  # every sub-agent token to the orchestrator on exactly the runs where
  # delegation is what you are measuring. A `-p` stream carries no
  # isSidechain field at all, and marks a child with a non-null parent.
  printf '{"type":"assistant","uuid":"p1","timestamp":"2026-09-16T10:00:00.000Z","message":{"id":"mp","model":"claude-opus-5","usage":{"input_tokens":0,"cache_creation_input_tokens":0,"cache_read_input_tokens":0,"output_tokens":50}}}\n' >> "$T"
  printf '{"type":"assistant","uuid":"c1","parent_tool_use_id":"toolu_abc","timestamp":"2026-09-16T10:00:01.000Z","message":{"id":"mc","model":"claude-haiku-4-5","usage":{"input_tokens":0,"cache_creation_input_tokens":0,"cache_read_input_tokens":0,"output_tokens":3}}}\n' >> "$T"
  run --separate-stderr bash "$SCRIPT" --transcript "$T"
  [ "$status" -eq 0 ]
  echo "$output" | jq -e '.main.output == 50' > /dev/null
  echo "$output" | jq -e '.subagent.output == 3' > /dev/null
  echo "$output" | jq -e '.subagent_split_verified == true' > /dev/null
}

@test "T6: with no sidechain event, the split is reported unverified" {
  msg m1 false 2026-09-16T10:00:00.000Z 1 1 1 1
  run --separate-stderr bash "$SCRIPT" --transcript "$T"
  echo "$output" | jq -e '.subagent_split_verified == false' > /dev/null
  echo "$output" | jq -e '.subagent.messages == 0' > /dev/null
}

@test "T7: --since and --until bound the window inclusively" {
  msg m1 false 2026-09-16T10:00:00.000Z 0 0 0 1
  msg m2 false 2026-09-16T11:00:00.000Z 0 0 0 2
  msg m3 false 2026-09-16T12:00:00.000Z 0 0 0 4
  run --separate-stderr bash "$SCRIPT" --transcript "$T" --since 2026-09-16T11:00:00.000Z
  echo "$output" | jq -e '.main.output == 6' > /dev/null
  run --separate-stderr bash "$SCRIPT" --transcript "$T" --until 2026-09-16T11:00:00.000Z
  echo "$output" | jq -e '.main.output == 3' > /dev/null
  run --separate-stderr bash "$SCRIPT" --transcript "$T" --since 2026-09-16T11:00:00.000Z --until 2026-09-16T11:00:00.000Z
  echo "$output" | jq -e '.main.output == 2' > /dev/null
  echo "$output" | jq -e '.window.since == "2026-09-16T11:00:00.000Z"' > /dev/null
}

@test "T8: an empty window reports zeros at exit 0, never an error" {
  msg m1 false 2026-09-16T10:00:00.000Z 5 5 5 5
  run --separate-stderr bash "$SCRIPT" --transcript "$T" --since 2030-01-01T00:00:00Z
  [ "$status" -eq 0 ]
  echo "$output" | jq -e '.events == 0 and .unique_messages == 0' > /dev/null
  echo "$output" | jq -e '.main.output == 0 and .wall_clock_seconds == 0' > /dev/null
  echo "$output" | jq -e '.models == []' > /dev/null
}

@test "T9: a malformed line is skipped, not fatal — a live transcript is written as you read it" {
  msg m1 false 2026-09-16T10:00:00.000Z 0 0 0 11
  printf '{"type":"assistant","message":{"id":"half-w\n' >> "$T"
  msg m2 false 2026-09-16T10:00:05.000Z 0 0 0 22
  run --separate-stderr bash "$SCRIPT" --transcript "$T"
  [ "$status" -eq 0 ]
  echo "$output" | jq -e '.main.output == 33' > /dev/null
}

@test "T10: fractional-second timestamps produce a real wall clock" {
  # fromdateiso8601 refuses ".296Z" raw; a normalisation bug reports 0 here.
  msg m1 false 2026-09-16T10:00:00.296Z 0 0 0 1
  msg m2 false 2026-09-16T10:01:30.742Z 0 0 0 1
  run --separate-stderr bash "$SCRIPT" --transcript "$T"
  [ "$status" -eq 0 ]
  echo "$output" | jq -e '.wall_clock_seconds == 90' > /dev/null
  echo "$output" | jq -e '.started == "2026-09-16T10:00:00.296Z"' > /dev/null
}

@test "T11: non-assistant events and assistant events without usage are ignored" {
  printf '{"type":"user","timestamp":"2026-09-16T10:00:00.000Z","message":{"content":"hi"}}\n' >> "$T"
  printf '{"type":"attachment","timestamp":"2026-09-16T10:00:01.000Z"}\n' >> "$T"
  printf '{"type":"assistant","timestamp":"2026-09-16T10:00:02.000Z","message":{"id":"no-usage"}}\n' >> "$T"
  msg m1 false 2026-09-16T10:00:03.000Z 0 0 0 9
  run --separate-stderr bash "$SCRIPT" --transcript "$T"
  echo "$output" | jq -e '.events == 1 and .unique_messages == 1' > /dev/null
  echo "$output" | jq -e '.main.output == 9' > /dev/null
}

@test "T11: a transcript with no usable event at all is zeros, not a crash" {
  printf '{"type":"user","message":{"content":"only me"}}\n' >> "$T"
  run --separate-stderr bash "$SCRIPT" --transcript "$T"
  [ "$status" -eq 0 ]
  echo "$output" | jq -e '.unique_messages == 0 and .started == null' > /dev/null
}

@test "sub-agent transcripts in <session>/subagents/ are counted as subagent tokens" {
  # Claude Code writes each sub-agent's transcript to its own file beside the
  # session's; the session transcript itself carries none of those events.
  d=$(mktemp -d)
  mkdir -p "$d/s1/subagents"
  printf '%s\n' '{"type":"assistant","timestamp":"2026-01-01T00:00:00Z","isSidechain":false,"message":{"id":"m1","model":"x","usage":{"input_tokens":10,"output_tokens":1}}}' > "$d/s1.jsonl"
  printf '%s\n' '{"type":"assistant","timestamp":"2026-01-01T00:00:05Z","isSidechain":true,"message":{"id":"m2","model":"x","usage":{"input_tokens":7,"output_tokens":2}}}' > "$d/s1/subagents/agent-a.jsonl"
  run bash "$BATS_TEST_DIRNAME/../scripts/story-telemetry.sh" --transcript "$d/s1.jsonl"
  rm -rf "$d"
  [ "$status" -eq 0 ]
  [ "$(echo "$output" | jq '.main.input')" = "10" ]
  [ "$(echo "$output" | jq '.subagent.input')" = "7" ]
  [ "$(echo "$output" | jq '.subagent_split_verified')" = "true" ]
}



@test "T12: context is the last main-thread prompt by time, sub-agents excluded" {
  # Written out of id order on purpose: the pick must follow the timestamp.
  msg m9 false 2026-09-16T10:00:00.000Z 100 200 300 5
  msg m1 false 2026-09-16T10:05:00.000Z 10 40000 60000 5
  msg m5 true  2026-09-16T10:06:00.000Z 1 1 900000 5
  run --separate-stderr bash "$SCRIPT" --transcript "$T"
  [ "$status" -eq 0 ]
  echo "$output" | jq -e '.context.tokens == 100010' > /dev/null
  echo "$output" | jq -e '.context.at == "2026-09-16T10:05:00.000Z"' > /dev/null
}

@test "T13: a non-Haiku model gets a 1M window and the 200k/400k bands" {
  msg m1 false 2026-09-16T10:00:00.000Z 0 0 200000 1
  run --separate-stderr env -u CLAUDE_CODE_DISABLE_1M_CONTEXT bash "$SCRIPT" --transcript "$T"
  echo "$output" | jq -e '.context.family == "other" and .context.window == 1000000 and .context.window_source == "model"' > /dev/null
  echo "$output" | jq -e '.context.used_pct == 20 and .context.band == "high"' > /dev/null
  msg m2 false 2026-09-16T10:01:00.000Z 0 0 400000 1
  run --separate-stderr env -u CLAUDE_CODE_DISABLE_1M_CONTEXT bash "$SCRIPT" --transcript "$T"
  echo "$output" | jq -e '.context.band == "efficient"' > /dev/null
  msg m3 false 2026-09-16T10:02:00.000Z 0 0 400001 1
  run --separate-stderr env -u CLAUDE_CODE_DISABLE_1M_CONTEXT bash "$SCRIPT" --transcript "$T"
  echo "$output" | jq -e '.context.band == "degraded" and .context.thresholds == {"high":200000,"efficient":400000}' > /dev/null
}

@test "T13b: CLAUDE_CODE_DISABLE_1M_CONTEXT=1 puts every family on a 200k window with the Haiku bands" {
  msg m1 false 2026-09-16T10:00:00.000Z 0 0 120000 1
  run --separate-stderr env CLAUDE_CODE_DISABLE_1M_CONTEXT=1 bash "$SCRIPT" --transcript "$T"
  echo "$output" | jq -e '.context.window == 200000 and .context.window_source == "disable-1m" and .context.band == "efficient" and .context.thresholds == {"high":100000,"efficient":150000}' > /dev/null
}

@test "T14: a Haiku model gets a 200k window and the 100k/150k bands" {
  add() { printf '{"type":"assistant","uuid":"%s","isSidechain":false,"timestamp":"%s","message":{"id":"%s","model":"claude-haiku-4-5-20251001","usage":{"input_tokens":0,"cache_creation_input_tokens":0,"cache_read_input_tokens":%s,"output_tokens":1}}}\n' "$1" "$2" "$1" "$3" >> "$T"; }
  add h1 2026-09-16T10:00:00.000Z 100000
  run --separate-stderr bash "$SCRIPT" --transcript "$T"
  echo "$output" | jq -e '.context.family == "haiku" and .context.window == 200000 and .context.band == "high"' > /dev/null
  add h2 2026-09-16T10:01:00.000Z 150000
  run --separate-stderr bash "$SCRIPT" --transcript "$T"
  echo "$output" | jq -e '.context.used_pct == 75 and .context.band == "efficient"' > /dev/null
  add h3 2026-09-16T10:02:00.000Z 150001
  run --separate-stderr bash "$SCRIPT" --transcript "$T"
  echo "$output" | jq -e '.context.band == "degraded"' > /dev/null
}

@test "T15: --window overrides the derived window; each threshold is the lower of tokens and percentage" {
  msg m1 false 2026-09-16T10:00:00.000Z 0 0 50000 1
  run --separate-stderr bash "$SCRIPT" --transcript "$T" --window 200000
  echo "$output" | jq -e '.context.window == 200000 and .context.used_pct == 25' > /dev/null
  echo "$output" | jq -e '.context.thresholds == {"high":40000,"efficient":80000} and .context.band == "efficient"' > /dev/null
}

@test "T16: an empty window reports context null, and a bad --window exits 2" {
  msg m1 false 2026-09-16T10:00:00.000Z 1 2 3 4
  run --separate-stderr bash "$SCRIPT" --transcript "$T" --since 2030-01-01T00:00:00Z
  [ "$status" -eq 0 ]
  echo "$output" | jq -e '.context.tokens == null and .context.band == null and .context.used_pct == null' > /dev/null
  run --separate-stderr bash "$SCRIPT" --transcript "$T" --window 1M
  [ "$status" -eq 2 ]
  [ -z "$output" ]
}

# 2026-11-25 sweep (R4): a run that cd's into a sub-repo looked for the slug of
# that sub-directory, found nothing, and the context band went unmeasured.
@test "T17: the transcript is found from a sub-directory of the directory the session started in" {
  export CLAUDE_CONFIG_DIR="$TMP/cfg"
  mkdir -p "$TMP/ws/sub/repo"
  ws=$(cd "$TMP/ws" && pwd)
  slug=$(printf '%s' "$ws" | sed 's/[^a-zA-Z0-9]/-/g')
  mkdir -p "$CLAUDE_CONFIG_DIR/projects/$slug"
  # The sub-directory's own transcript directory exists, holding no transcript.
  sub=$(cd "$TMP/ws/sub/repo" && pwd | sed 's/[^a-zA-Z0-9]/-/g')
  mkdir -p "$CLAUDE_CONFIG_DIR/projects/$sub/some-session/subagents"
  T="$CLAUDE_CONFIG_DIR/projects/$slug/s1.jsonl"
  msg m1 false 2026-11-01T10:00:00Z 10 0 0 5
  run bash "$SCRIPT" --project-dir "$TMP/ws/sub/repo"
  [ "$status" -eq 0 ]
  [ "$(jq -r .transcript <<< "$output")" = "$T" ]
}

@test "T18: with no transcript directory above it either, it still refuses with the reason" {
  export CLAUDE_CONFIG_DIR="$TMP/empty-cfg"
  mkdir -p "$CLAUDE_CONFIG_DIR/projects" "$TMP/ws2"
  run bash "$SCRIPT" --project-dir "$TMP/ws2"
  [ "$status" -ne 0 ]
  [[ "$output" == *"or any directory above it"* ]]
}
