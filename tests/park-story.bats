#!/usr/bin/env bats
# epico-park: a story set aside with a reason, and every reader of `status:`
# that has to know it — validation, index, doctor, close and archive.

bats_require_minimum_version 1.5.0

setup() {
  PLUGIN_ROOT="$(cd "$BATS_TEST_DIRNAME/.." && pwd)"
  WORK=$(mktemp -d)
  PROJ="$WORK/proj"
  mkdir -p "$PROJ/.epico/stories"
  git -C "$PROJ" init -q
  cd "$PROJ"
}

teardown() {
  cd /
  rm -rf "$WORK"
}

# make_story <dir> <status> <box lines...>
make_story() {
  local dir="$PROJ/.epico/stories/$1" st=$2
  shift 2
  mkdir -p "$dir"
  printf -- '---\nstory: x\ntype: feature\nscale: standard\nversion: 1\ncreated: 2026-11-01\nstatus: %s\n---\n\n# Story\n' "$st" > "$dir/story.md"
  {
    printf -- '---\nversion: 1\ncreated: 2026-11-01\nscale: standard\nstatus: %s\n---\n\n## Task List\n' "$st"
    printf '%s\n' "$@"
  } > "$dir/tasks.md"
}

park() { bash "$PLUGIN_ROOT/scripts/park-story.sh" "$@"; }
S=.epico/stories/312-cron

@test "park writes status, reason and date in every artifact with frontmatter" {
  make_story 312-cron in-progress '- [x] 1 - Done' '- [ ] 2 - Open'
  run --separate-stderr park 312 --reason 'client paused the cron work'
  [ "$status" -eq 0 ]
  echo "$output" | jq -e '.status == "parked" and .previous == "in-progress" and (.artifacts | sort) == ["story.md","tasks.md"]'
  for f in story.md tasks.md; do
    grep -qx 'status: parked' "$S/$f"
    grep -qx 'parked-reason: "client paused the cron work"' "$S/$f"
    grep -q '^parked-at: ' "$S/$f"
  done
  [ "$(grep -c '^status:' "$S/tasks.md")" -eq 1 ]
}

@test "the reason is required, and a finished story is refused" {
  make_story 312-cron in-progress '- [ ] 1 - Open'
  run --separate-stderr park 312 --reason '   '
  [ "$status" -eq 2 ]
  grep -qx 'status: in-progress' "$S/tasks.md"
  make_story 313-done validated '- [x] 1 - Done'
  run --separate-stderr park 313 --reason 'x'
  [ "$status" -eq 3 ]
  echo "$output" | jq -e '.refused | test("validated")'
  grep -qx 'status: validated' .epico/stories/313-done/tasks.md
}

@test "re-parking replaces the reason instead of adding a second one" {
  make_story 312-cron draft '- [ ] 1 - Open'
  park 312 --reason 'first' >/dev/null
  park 312 --reason 'second' >/dev/null
  [ "$(grep -c '^parked-reason:' "$S/tasks.md")" -eq 1 ]
  grep -qx 'parked-reason: "second"' "$S/tasks.md"
}

@test "resume writes the status the boxes give and drops the parked keys" {
  make_story 312-cron draft '- [ ] 1 - Open'
  park 312 --reason r >/dev/null
  run --separate-stderr park 312 --resume
  [ "$status" -eq 0 ]
  echo "$output" | jq -e '.status == "draft" and .previous == "parked"'
  if grep -q '^parked-' "$S/tasks.md"; then echo 'resume left a parked key'; return 1; fi

  make_story 314-half in-progress '- [x] 1 - Done' '- [ ] 2 - Open'
  park 314 --reason r >/dev/null
  park 314 --resume | jq -e '.status == "in-progress"'

  make_story 315-full in-progress '- [x] 1 - Done' '- [~] 2 - Gate (waived: not applicable)'
  park 315 --reason r >/dev/null
  park 315 --resume | jq -e '.status == "done"'

  make_story 316-owed in-progress '- [x] 1 - Done' '- [~] 2 - Prod (deferred: needs live account)'
  park 316 --reason r >/dev/null
  park 316 --resume | jq -e '.status == "in-progress"'
}

@test "resuming a story that is not parked is refused" {
  make_story 312-cron draft '- [ ] 1 - Open'
  run --separate-stderr park 312 --resume
  [ "$status" -eq 3 ]
}

@test "validate-story accepts parked over an open census, with no warning" {
  make_story 312-cron in-progress '- [ ] 1 - Open'
  park 312 --reason r >/dev/null
  run bash "$PLUGIN_ROOT/scripts/validate-story.sh" "$S"
  if echo "$output" | grep -qi 'not a lifecycle state'; then echo 'parked rejected as a status'; return 1; fi
}

@test "the index renders parked with its reason" {
  make_story 312-cron in-progress '- [ ] 1 - Open'
  park 312 --reason 'client paused it' >/dev/null
  run --separate-stderr bash "$PLUGIN_ROOT/scripts/epico-index.sh"
  [ "$status" -eq 0 ]
  grep -q 'parked: client paused it' .epico/EPICO.md
}

@test "the doctor skips a parked story and offers parking for a dormant one" {
  make_story 312-cron draft '- [ ] 1 - Open'
  make_story 320-idle draft '- [ ] 1 - Open'
  find .epico/stories -type f -exec touch -d '2026-10-01' {} +
  park 312 --reason r >/dev/null
  touch -d '2026-10-01' .epico/stories/312-cron/*.md
  run --separate-stderr bash "$PLUGIN_ROOT/scripts/doctor.sh" --epico-dir .epico
  echo "$output" | jq -e '[.findings[] | select(.check == "dormant" and (.target | test("312")))] | length == 0'
  echo "$output" | jq -e '[.findings[] | select(.check == "dormant" and (.target | test("320")) and (.detail | test("epico-park 320")))] | length == 1'
}

@test "a box cannot be closed on a parked story" {
  make_story 312-cron in-progress '- [x] 1 - Done' '- [ ] 2 - Open'
  park 312 --reason r >/dev/null
  run --separate-stderr bash "$PLUGIN_ROOT/scripts/close-subtask.sh" 312 2
  [ "$status" -ne 0 ]
  echo "$output" | grep -q 'parked'
  grep -qx -- '- \[ \] 2 - Open' "$S/tasks.md"
}

@test "archive takes a parked story with open boxes and records the reason" {
  make_story 312-cron in-progress '- [x] 1 - Done' '- [ ] 2 - Open'
  park 312 --reason 'client paused it' >/dev/null
  run --separate-stderr bash "$PLUGIN_ROOT/scripts/archive-story.sh" "$S" --skip-secrets
  [ "$status" -eq 0 ]
  grep -qxF '    forced_reason: "parked: client paused it"' .epico/archive/manifest.yaml
  echo "$output" | jq -e '.manifest_entry.forced_reason == "parked: client paused it"'
  [ -d .epico/archive/312-cron ]
}
