#!/usr/bin/env bats
# Cross-regression harness for the checkbox grammar; the consumer roster lives
# in tests/lib/checkbox-consumers.sh.
# ONE mixed fixture ([x] / [ ] / [~] terminal / [~] deferred) is passed through
# the checkbox consumers, asserting they agree on which boxes exist and which
# work is open. This pins the duplicated regex so one drifted copy cannot
# silently reopen the false-clean/false-orphan class.
#
# WHICH SCRIPTS THOSE ARE IS DECLARED AS DATA, NOT LISTED HERE.
# tests/lib/checkbox-consumers.sh carries the roster — CHECKBOX_CONSUMERS — and
# the scan that derives the same set from scripts/; tests/consumer-roster.bats
# reddens and NAMES the script when the two disagree. Each @test title below
# says which consumer that case drives, so this file states what it compares
# without restating who they are: one list, in one place, that can fail.
#
# THE ROSTER HOLDS A WRITER, NOT ONLY READERS. close-subtask.sh WRITES the
# grammar — the one sanctioned writer — and every other consumer
# only reads it. That puts it further inside the roster, not outside it: a
# reader that drifts mis-counts a file someone else wrote, while a writer that
# drifts produces the file every reader then mis-counts. It is compared here
# through the `census` object of its stdout JSON, which is its own reading of
# the boxes as they now stand — the same statement the readers make directly in
# their output.
#
# A hand-maintained list of consumers goes stale without failing, so the roster
# is derived from scripts/ instead of counted by hand, and every script that
# reads or writes the checkbox grammar must be compared by a case here.
#
# Mixed fixture totals (the shared truth every consumer must agree on):
#   total = 5 boxes · closed = 3 ([x] 1.1, 1.2 + terminal [~] 1.3)
#   deferred = 1 ([~] 1.4) · open = 1 ([ ] 1.5)
#
# Plus the legacy compat contract: a story with no status: and no [~] produces
# BYTE-IDENTICAL validate-story and cross-reference JSON vs the recorded golden
# output.

bats_require_minimum_version 1.5.0

setup() {
  PLUGIN_ROOT="$(cd "$BATS_TEST_DIRNAME/.." && pwd)"
  WORK=$(mktemp -d)
  mkdir -p "$WORK/proj/.epico/stories/010-mixed"
  MIXED="$WORK/proj/.epico/stories/010-mixed"
  write_mixed_fixture
}

teardown() {
  rm -rf "$WORK"
}

# Assert $output does NOT match a pattern. (Bare `! grep` is exempt from
# bats' errexit trap and would never fail the test.)
refute_grep() {
  if grep -q "$1" <<< "$output"; then
    echo "did not expect pattern in output: $1"
    return 1
  fi
}

write_mixed_fixture() {
  cat > "$MIXED/story.md" <<'EOF'
---
story: mixed-fixture
type: feature
scale: standard
version: 1
created: 2026-08-02
---

## Introduction
Shared mixed-grammar fixture for the checkbox consumers.

### R1. First requirement
#### Acceptance Criteria
- R1.1: WHEN a THE SYSTEM SHALL b
- R1.2: WHEN c THE SYSTEM SHALL d
- R1.3: WHEN e THE SYSTEM SHALL f
- R1.4: WHEN g THE SYSTEM SHALL h
- R1.5: WHEN i THE SYSTEM SHALL j
EOF
  cat > "$MIXED/tasks.md" <<'EOF'
---
story: mixed-fixture
type: feature
scale: standard
version: 1
created: 2026-08-02
---

## Task List
- [x] 1.1 - First done
  - _Complexity: Simple | Tests: none | Risks: none | Dependencies: None_
  - Requirements: R1.1
  - Validation: bats green
- [x] 1.2 - Second done
  - Requirements: R1.2
  - Validation: bats green
- [~] 1.3 - Waived gate (waived: tool absent)
  - Requirements: R1.3
  - Validation: waived
- [~] 1.4 - External proof (deferred: real hardware)
  - Requirements: R1.4
  - Validation: deferred
- [ ] 1.5 - Still open
  - Requirements: R1.5
  - Validation: bats green
  - Commit: "feat(010): mixed"

## Quality Gates
- Counts consistent
EOF
}

# Byte-stability is a contract about this fixture's OUTPUT, not a freeze on its
# input. The group header is `- [ ]` because a header must agree with its open
# sub-task `1.2` — closing `1.2` instead would fabricate completion to satisfy
# the checker. Neither validate-story.sh nor cross-reference.sh emits a
# box-state count, so the goldens below do not depend on which box is open.
#
# The cross-reference report carries `scale` on BOTH of its paths — the measured
# report below, and the `{story, scale, status: "no-requirements-chain"}` object
# that a scale owing no requirements chain gets instead of a measurement —
# because the RESOLVED scale is observable nowhere else in the system. It reads
# `standard` here because this fixture declares `scale: standard` in both
# artifacts; a fixture declaring none anywhere would read a bare `null`. The key
# is purely additive: every other key keeps its position and its value byte for
# byte, so nothing reading `coverage`, `mapping` or `status` moves.
#
# This golden pins the whole cross-reference object by equality, in a suite
# named after checkboxes rather than after the script. Whoever extends that
# object must sweep every suite for full-object goldens
# (`[ "$output" = "$expected" ]` over a heredoc), not only the suite named after
# the script.
write_legacy_fixture() { # writes $WORK/legacy/story — MUST stay byte-stable
  mkdir -p "$WORK/legacy/story"
  cat > "$WORK/legacy/story/story.md" <<'EOF'
---
story: legacy-fixture
type: feature
scale: standard
version: 1
created: 2026-01-10
---

## Introduction
Legacy story with no status field and no tilde boxes.

### R1. First requirement
#### Acceptance Criteria
- R1.1: WHEN x THE SYSTEM SHALL y
- R1.2: WHEN a THE SYSTEM SHALL b
EOF
  cat > "$WORK/legacy/story/tasks.md" <<'EOF'
---
story: legacy-fixture
type: feature
scale: standard
version: 1
created: 2026-01-10
---

## Task List
- [ ] 1 - Group
  - _Complexity: Simple | Tests: none | Risks: none | Dependencies: None_
  - [x] 1.1 - implement first
    - Requirements: R1.1
    - Validation: bats green
  - [ ] 1.2 - implement second
    - Requirements: R1.2
    - Validation: bats green
  - Commit: "feat: legacy"

## Quality Gates
- [ ] All acceptance criteria validated
EOF
}

# snapshot_fixture / assert_fixture_untouched. The shared fixture is read
# by every case in this file; a comparison that writes to it would make the
# suite order-dependent, which is the one failure a cross-regression harness
# cannot afford. Snapshot before the run, diff after.
snapshot_fixture() {
  rm -rf "$WORK/fixture-before"
  cp -r "$MIXED" "$WORK/fixture-before"
}

assert_fixture_untouched() {
  if ! diff -r "$WORK/fixture-before" "$MIXED"; then
    echo "the consumer under comparison wrote to the SHARED fixture"
    return 1
  fi
}

# load_roster — sources the declared consumer roster, used by the closing case.
load_roster() {
  local lib="$PLUGIN_ROOT/tests/lib/checkbox-consumers.sh"
  if [ ! -f "$lib" ]; then
    echo "the declared consumer roster does not exist yet: $lib"
    return 1
  fi
  # shellcheck disable=SC1090
  source "$lib"
}

@test "validate-story accepts the mixed fixture with zero errors" {
  run bash "$PLUGIN_ROOT/scripts/validate-story.sh" "$MIXED"
  [ "$status" -eq 0 ]
  echo "$output" | grep -q '"errors": 0'
  refute_grep 'no parseable checkbox tasks'
}

@test "cross-reference sees all 5 boxes and traces all 5 requirements" {
  run bash "$PLUGIN_ROOT/scripts/cross-reference.sh" "$MIXED"
  [ "$status" -eq 0 ]
  echo "$output" | grep -q '"status": "clean"'
  echo "$output" | grep -qF '"parseable_tasks": 5'
  echo "$output" | grep -qF '"coverage": "5/5"'
  echo "$output" | grep -qF '"orphan_requirements": []'
  # The [~] headings (terminal AND deferred) keep attributing:
  echo "$output" | grep -qF '"R1.3": ["1.3"]'
  echo "$output" | grep -qF '"R1.4": ["1.4"]'
}

@test "monitor-stale agrees — open [ ] pending, deferred/terminal [~] not pending" {
  # Mixed fixture has one [ ] box: an old story IS stale.
  touch -d '30 days ago' "$MIXED/tasks.md"
  cd "$WORK/proj"
  run timeout 5 bash "$PLUGIN_ROOT/scripts/monitor-stale.sh" --story-days 7
  [ "$status" -eq 0 ]
  echo "$output" | grep -q '010-mixed'

  # Close the last [ ]: only [x] + [~] remain — no pending work, not stale.
  sed -i 's/^- \[ \] 1.5/- [x] 1.5/' "$MIXED/tasks.md"
  touch -d '30 days ago' "$MIXED/tasks.md"
  run timeout 5 bash "$PLUGIN_ROOT/scripts/monitor-stale.sh" --story-days 7
  [ "$status" -eq 0 ]
  refute_grep '010-mixed'
}

@test "doctor.sh — every box shape counts as a box, so an old planned story is never a dormant draft" {
  # doctor only asks "does this story have any box?". [x], [~] terminal and
  # [~] deferred are boxes exactly like [ ]: an old story whose boxes are all
  # closed is finished, not a draft nobody started.
  snapshot_fixture
  sed -i 's/^- \[ \] 1.5/- [x] 1.5/' "$MIXED/tasks.md"
  find "$WORK/proj/.epico" -exec touch -d '30 days ago' {} +
  run bash "$PLUGIN_ROOT/scripts/doctor.sh" --epico-dir "$WORK/proj/.epico"
  [ "$status" -eq 0 ]
  echo "$output" | jq -e 'all(.findings[]; .check != "dormant")'

  # The same file with every box line gone is the dormant shape.
  sed -i -E '/^[[:space:]]*- \[[ x~]\]/d' "$MIXED/tasks.md"
  touch -d '30 days ago' "$MIXED/tasks.md"
  run bash "$PLUGIN_ROOT/scripts/doctor.sh" --epico-dir "$WORK/proj/.epico"
  echo "$output" | jq -e 'any(.findings[]; .check == "dormant" and (.target | endswith("010-mixed")))'
}

@test "hook-session-restore renders the census the other consumers parse" {
  cd "$WORK/proj"
  run bash -c "bash '$PLUGIN_ROOT/scripts/hook-session-restore.sh' > '$WORK/snapshot.md'"
  [ "$status" -eq 0 ]
  run grep '^- Tasks:' "$WORK/snapshot.md"
  # Same shared truth as the header: total 5, closed 3, deferred 1.
  [ "$output" = "- Tasks: 3/5 completed (+1 deferred)" ]
}

@test "only-deferred fixture — no work is open, and the deferred box is not hidden" {
  # Close the last [ ]:
  # what remains is [x] + terminal [~] + one deferred [~]. By the single
  # completion definition nothing is pending, and the story's computed
  # condition is done-except-external (1 deferred).
  sed -i 's/^- \[ \] 1.5/- [x] 1.5/' "$MIXED/tasks.md"

  # A persisted `validated` here must NOT trip the ahead-of-checkboxes warning
  # (that warning counts `[ ]` only) — this is what lets a done-except-external story
  # go in-progress -> validated, skipping done.
  sed -i 's/^created: 2026-08-02$/created: 2026-08-02\nstatus: validated/' \
    "$MIXED/tasks.md" "$MIXED/story.md"

  run bash "$PLUGIN_ROOT/scripts/validate-story.sh" "$MIXED"
  [ "$status" -eq 0 ]
  echo "$output" | grep -q '"errors": 0'
  echo "$output" | grep -q '"warning_count": 0'
  refute_grep 'ahead of the checkboxes'

  # cross-reference still traces every requirement, deferred box included.
  run bash "$PLUGIN_ROOT/scripts/cross-reference.sh" "$MIXED"
  [ "$status" -eq 0 ]
  echo "$output" | grep -qF '"parseable_tasks": 5'
  echo "$output" | grep -qF '"coverage": "5/5"'

  # The renderer reports 4 closed of 5, with the one deferred box counted apart
  # rather than folded into either number.
  cd "$WORK/proj"
  run bash -c "bash '$PLUGIN_ROOT/scripts/hook-session-restore.sh' > '$WORK/snapshot.md'"
  [ "$status" -eq 0 ]
  run grep '^- Tasks:' "$WORK/snapshot.md"
  [ "$output" = "- Tasks: 4/5 completed (+1 deferred)" ]

  # And nothing is pending: no "Next pending" line is emitted.
  run grep -c '^- Next pending:' "$WORK/snapshot.md"
  [ "$output" = "0" ]
}

@test "the malformed-but-qualified shape — validate-story and hook-session-restore agree on it" {
  # `- [~]waived: …` with no space after the box must be read identically by
  # validate-story and hook-session-restore. Replacing the terminal [~] of the mixed fixture with this shape must not
  # move the census: same 5 boxes, same 3 closed, same 1 deferred.
  sed -i 's/^- \[~\] 1.3 - Waived gate (waived: tool absent)/- [~]waived: tool absent/' "$MIXED/tasks.md"

  run bash "$PLUGIN_ROOT/scripts/validate-story.sh" "$MIXED"
  [ "$status" -eq 0 ]
  echo "$output" | grep -q '"errors": 0'
  refute_grep 'has no qualifier'

  cd "$WORK/proj"
  run bash -c "bash '$PLUGIN_ROOT/scripts/hook-session-restore.sh' > '$WORK/snapshot.md'"
  [ "$status" -eq 0 ]
  run grep '^- Tasks:' "$WORK/snapshot.md"
  [ "$output" = "- Tasks: 3/5 completed (+1 deferred)" ]
}

@test "close-subtask — the one consumer that WRITES the grammar" {
  # A WRITER IS COMPARED THROUGH ITS `census` OBJECT. That object is the
  # script's own reading of the grammar — it re-reads tasks.md after marking it
  # — so it is the comparable surface every reader above hands over directly in
  # its output. Drift then shows up here as a disagreement about the same five
  # boxes, in the same terms, rather than as a diff of the file it wrote.
  #
  # The close lands on a COPY: $MIXED is the shared fixture the cases above
  # read, and this is the one consumer that would write to it. The copy keeps
  # the proj/.epico/stories/010-mixed shape so the script resolves the story
  # exactly as a real caller's does.
  COPY=$(mktemp -d "$WORK/close.XXXXXX")
  mkdir -p "$COPY/proj/.epico/stories"
  cp -r "$MIXED" "$COPY/proj/.epico/stories/010-mixed"
  cd "$COPY/proj"

  # Diagnostics go to stderr and a clean close emits none, so $output is the
  # JSON object. (bats merges the two streams by default, so a stray diagnostic
  # would redden this case as a parse failure rather than pass unnoticed.)
  run bash "$PLUGIN_ROOT/scripts/close-subtask.sh" .epico/stories/010-mixed 1.5
  [ "$status" -eq 0 ]

  # The header's shared truth, advanced by that one close: 1.5 stops being the
  # open box, the terminal [~] 1.3 still counts as closed, and the deferred
  # [~] 1.4 still counts apart from both. The report also carries a validate
  # verdict; it is not this harness's subject, and this script never rolls a
  # landed marking back on it.
  echo "$output" | jq -e '.census.total == 5 and .census.open == 0 and .census.closed == 4 and .census.deferred == 1'
}

@test "archive-story.sh — the same five boxes, partitioned for the manifest" {
  # THE MAPPING THIS CASE ASSERTS. archive-story
  # reports three DISJOINT numbers a manifest reader must be able to add up, so
  # `closed` is [x] AND ONLY [x], and EVERY [~] — terminal or deferred — is
  # `deferred`. Against the shared truth that is:
  #   total 5   == 5   (identical)
  #   open  1   == 1   (identical)
  #   closed 2  = shared closed 3 MINUS the terminal [~] 1.3
  #   deferred 2 = shared deferred 1 PLUS that same terminal [~] 1.3
  # so the two readings differ by exactly one box, in one direction, and their
  # sum is the same 4 settled boxes. Asserting `closed == 3` here would not
  # detect drift — it would demand archive-story change an aggregation it
  # documents on purpose.
  #
  # The verdict path used is the REFUSAL: one box is still open, so the story
  # is incomplete and nothing is moved — and the census is reported anyway,
  # because a refusal reports what it measured. That keeps the comparison on
  # the reading, not on the move.
  snapshot_fixture
  COPY=$(mktemp -d "$WORK/archive.XXXXXX")
  mkdir -p "$COPY/proj/.epico/stories"
  cp -r "$MIXED" "$COPY/proj/.epico/stories/010-mixed"
  cd "$COPY/proj"

  # archive-story TALKS on stderr, and bats merges the streams — dropping
  # stderr is what keeps $output one parseable JSON object.
  run bash -c "bash '$PLUGIN_ROOT/scripts/archive-story.sh' .epico/stories/010-mixed 2>/dev/null"
  [ "$status" -eq 1 ]
  echo "$output" | jq -e '.status == "refused" and .moved == false'

  # Identical on the two totals that are not a matter of aggregation.
  echo "$output" | jq -e '.tasks.total == 5 and .tasks.open == 1'
  # The partition itself, and the fact that it partitions: the three numbers
  # are disjoint and exhaust the total.
  echo "$output" | jq -e '.tasks.closed == 2 and .tasks.deferred == 2'
  echo "$output" | jq -e '.tasks.closed + .tasks.deferred + .tasks.open == .tasks.total'
  # The mapping onto the shared truth: 4 settled boxes, one open, however the
  # settled four are split.
  echo "$output" | jq -e '.tasks.closed + .tasks.deferred == 4'

  assert_fixture_untouched
}

@test "epico-index.sh — the census the index renders folds the terminal [~] into done" {
  # epico-index RENDERS FOR A HUMAN and reuses hook-session-restore's split verbatim:
  # a terminal [~] closes the box, `deferred:` is reported apart. It emits no
  # `open` field at all, so the shared open count is recovered as
  # total − done − deferred — that arithmetic is the agreement, and it is
  # asserted on the numbers PARSED OUT OF THE RENDERED CELL, never on literals.
  snapshot_fixture
  COPY=$(mktemp -d "$WORK/index.XXXXXX")
  cp -r "$WORK/proj" "$COPY/proj"
  printf '# Epico\n\n<!-- epico:index:start -->\n<!-- epico:index:end -->\n' \
    > "$COPY/proj/.epico/EPICO.md"
  cd "$COPY/proj"

  run bash -c "bash '$PLUGIN_ROOT/scripts/epico-index.sh' 2>/dev/null"
  [ "$status" -eq 0 ]

  # Column 5 of the story's row is the progress cell: `done/total (+N deferred)`.
  prog=$(awk -F'|' '$2 ~ /010/ { gsub(/^[[:space:]]+|[[:space:]]+$/, "", $5); print $5 }' \
    "$COPY/proj/.epico/EPICO.md")
  if [[ ! "$prog" =~ ^([0-9]+)/([0-9]+)\ \(\+([0-9]+)\ deferred\)$ ]]; then
    echo "the index rendered no parseable census for the mixed fixture: '$prog'"
    return 1
  fi
  idx_done="${BASH_REMATCH[1]}"
  idx_total="${BASH_REMATCH[2]}"
  idx_deferred="${BASH_REMATCH[3]}"

  [ "$idx_total" -eq 5 ]
  [ "$idx_done" -eq 3 ]
  [ "$idx_deferred" -eq 1 ]
  # The shared open count, recovered from a report that never states it.
  [ "$((idx_total - idx_done - idx_deferred))" -eq 1 ]

  assert_fixture_untouched
}

@test "supersede-story.sh — the scope it carries is the open-or-deferred SET" {
  # supersede's reading of the grammar decides WHAT MOVES: every `[ ]` and every
  # `[~] (deferred: …)` is scope still owed and must land in the successor;
  # `[x]` and a TERMINAL `[~]` are settled, and a row for either would claim
  # work moved that never did. Against the shared truth that set is exactly
  # {1.4, 1.5} — the deferred box and the open one.
  #
  # THE SET IS ASSERTED, NOT THE COUNT. `remap_rows == 2` is true of a script
  # that carried 1.1 and 1.3 instead; the numbers themselves are what pins the
  # grammar, so they are read off both surfaces the operation produces — the
  # banner table, and the boxes it closed in tasks.md.
  snapshot_fixture
  COPY=$(mktemp -d "$WORK/supersede.XXXXXX")
  cp -r "$WORK/proj" "$COPY/proj"
  SUCCESSOR="$COPY/proj/.epico/stories/011-successor"
  mkdir -p "$SUCCESSOR"
  for f in story.md tasks.md; do
    printf -- '---\nstory: successor\ntype: feature\nscale: standard\nversion: 1\ncreated: 2026-08-16\n---\n\n# %s\n' \
      "$f" > "$SUCCESSOR/$f"
  done
  cd "$COPY/proj"

  run bash -c "bash '$PLUGIN_ROOT/scripts/supersede-story.sh' .epico/stories/010-mixed --by 011 2>/dev/null"
  [ "$status" -eq 0 ]
  echo "$output" | jq -e '.status == "superseded" and .remap_rows == 2 and .closed_subtasks == 2'

  SUPERSEDED="$COPY/proj/.epico/stories/010-mixed"

  # Surface 1 — the remap table written into the superseded story: which scope
  # was declared to have moved.
  carried=$(grep -oE '^> \| task [0-9]+\.[0-9]+' "$SUPERSEDED/story.md" \
    | grep -oE '[0-9]+\.[0-9]+' | sort | tr '\n' ' ')
  [ "$carried" = "1.4 1.5 " ]

  # Surface 2 — the boxes it closed: the same set, or the two surfaces
  # disagree with each other about the same five boxes.
  closed=$(grep -oE '^- \[~\] [0-9]+\.[0-9]+ .*\(superseded-by: 011\)' "$SUPERSEDED/tasks.md" \
    | grep -oE '^- \[~\] [0-9]+\.[0-9]+' | grep -oE '[0-9]+\.[0-9]+' | sort | tr '\n' ' ')
  [ "$closed" = "1.4 1.5 " ]

  # And the settled boxes were left alone — the terminal [~] keeps its own
  # qualifier rather than being re-closed as superseded.
  # `--` because the pattern opens with a dash, which grep would read as a flag.
  grep -qF -- '- [~] 1.3 - Waived gate (waived: tool absent)' "$SUPERSEDED/tasks.md"
  grep -qE '^- \[x\] 1\.1 ' "$SUPERSEDED/tasks.md"
  grep -qE '^- \[x\] 1\.2 ' "$SUPERSEDED/tasks.md"

  assert_fixture_untouched
}

@test "legacy story — validate-story output is byte-identical to the legacy golden" {
  write_legacy_fixture
  cd "$WORK/legacy"
  expected=$(cat <<'GOLDEN'
{
  "story": "story",
  "errors": 0,
  "warning_count": 0,
  "error_details": [],
  "warnings": [],
  "warning_details": [],
  "strict": false,
  "status": "pass"
}
GOLDEN
)
  run bash "$PLUGIN_ROOT/scripts/validate-story.sh" story
  [ "$status" -eq 0 ]
  [ "$output" = "$expected" ]
}

# This golden makes any change to the cross-reference key set deliberate rather
# than forbidding it. `scale` and `satisfied_by` (a leaf answered by a named
# non-code artifact, reported instead of dropped from the orphan list unnamed)
# are contract EXTENSIONS: no existing key changes name, type or value, and a
# legacy story still emits the empty list.
@test "legacy story — cross-reference output is byte-identical to the legacy golden" {
  write_legacy_fixture
  cd "$WORK/legacy"
  expected=$(cat <<'GOLDEN'
{
  "story": "story",
  "scale": "standard",
  "story_requirements": 2,
  "task_references": 2,
  "parseable_tasks": 3,
  "traced": 2,
  "orphan_requirements": [],
  "phantom_references": [],
  "satisfied_by": [],
  "coverage": "2/2",
  "mapping": {"R1.1": ["1.1"], "R1.2": ["1.2"]},
  "status": "clean"
}
GOLDEN
)
  run bash "$PLUGIN_ROOT/scripts/cross-reference.sh" story
  [ "$status" -eq 0 ]
  [ "$output" = "$expected" ]
}

@test "migrate-story.sh — the one consumer that REWRITES the grammar" {
  # It reads the same five boxes to decide there is nothing to normalize. Every
  # shape in the shared fixture is already canonical — [x], terminal [~],
  # deferred [~], [ ] — and the group carries a Commit FIELD rather than a
  # Commit box, so a correct reading produces a byte-identical no-op. A
  # consumer that disagreed with the others about what a box is would show up
  # here as a rewrite nobody asked for.
  cd "$WORK/proj"
  before=$(sha256sum "$MIXED/tasks.md" | cut -d' ' -f1)
  run bash "$PLUGIN_ROOT/scripts/migrate-story.sh" .epico/stories/010-mixed --apply
  [ "$status" -eq 0 ]
  echo "$output" | jq -e '[.rewrites[]] | add == 0' > /dev/null
  [ "$(sha256sum "$MIXED/tasks.md" | cut -d' ' -f1)" = "$before" ]

  # And the other direction: give the group a legacy Commit BOX and migrate
  # converts exactly that, leaving all five graded boxes untouched.
  cat >> "$MIXED/tasks.md" <<'LEGACY'

- [x] 1.6 - Commit
  - Validation: All tests pass
  - Commit: "feat(010): the legacy shape"
LEGACY
  run --separate-stderr bash "$PLUGIN_ROOT/scripts/migrate-story.sh" .epico/stories/010-mixed --apply
  [ "$status" -eq 0 ]
  echo "$output" | jq -e '.rewrites.commit_subtasks == 1' > /dev/null
  # the five graded boxes are all still there, states intact
  [ "$(grep -cE '^- \[[ x~]\] 1\.[1-5] - ' "$MIXED/tasks.md")" -eq 5 ]
  grep -qE '^- \[~\] 1\.4 - .*deferred: real hardware' "$MIXED/tasks.md"
  if grep -qE '^[[:space:]]*- \[[ x~]\][[:space:]]+1\.6[[:space:]]+-[[:space:]]+Commit' "$MIXED/tasks.md"; then
    echo "the legacy Commit box survived the conversion"
    return 1
  fi
  grep -qF -- '- Commit: "feat(010): the legacy shape"' "$MIXED/tasks.md"
}

@test "hook-commit-guard.sh — an open [ ] holds the group; once settled, its commit is owed" {
  git -C "$WORK/proj" init -q
  git -C "$WORK/proj" config user.email t@example.invalid
  git -C "$WORK/proj" config user.name T
  git -C "$WORK/proj" commit -q --allow-empty -m initial
  # The mixed fixture: 1.5 is open, so the guard agrees with every reader that
  # work remains — the group is not finished and no commit is owed yet.
  run bash -c "printf '%s' '{\"cwd\": \"$WORK/proj\"}' | bash '$PLUGIN_ROOT/scripts/hook-commit-guard.sh'"
  [ "$status" -eq 0 ]
  [ -z "$output" ]
  # Closed through the one sanctioned writer, the group is settled — [x] and both
  # [~] shapes — and its pre-authored message is now owed.
  bash "$PLUGIN_ROOT/scripts/close-subtask.sh" "$MIXED" 1.5 > /dev/null
  run bash -c "printf '%s' '{\"cwd\": \"$WORK/proj\"}' | bash '$PLUGIN_ROOT/scripts/hook-commit-guard.sh'"
  echo "$output" | jq -e '.decision == "block"'
  echo "$output" | jq -r .reason | grep -qF 'group 1: "feat(010): mixed"'
}

@test "validate-run.sh — runs the [x] boxes, SKIPs both [~] with their qualifier, leaves the [ ] out" {
  run bash "$PLUGIN_ROOT/scripts/validate-run.sh" --story "$MIXED"
  J="$MIXED/.draft/validation-run.json"
  [ "$(jq '[.entries[] | select(.kind == "sub")] | length' "$J")" -eq 4 ]
  [ "$(jq -r '.entries[] | select(.id == "1.3") | .result + " " + .qualifier' "$J")" = "SKIP waived" ]
  [ "$(jq -r '.entries[] | select(.id == "1.4") | .result + " " + .qualifier' "$J")" = "SKIP deferred" ]
  [ "$(jq '[.entries[] | select(.id == "1.5")] | length' "$J")" -eq 0 ]
  # "bats green" is prose, not a command: the Auditor judges it.
  [ "$(jq -r '.entries[] | select(.id == "1.1") | .result' "$J")" = JUDGE ]
}

@test "run-report.sh — the census line agrees: 5 boxes, 3 closed, 1 deferred, 1 open" {
  run bash "$PLUGIN_ROOT/scripts/run-report.sh" --story "$MIXED"
  [ "$status" -eq 0 ]
  grep -q ' · 5 boxes — 3 closed, 1 deferred, 1 open$' "$MIXED/.draft/run-report.md"
  [ "$(grep -c '^- \[[x~]\] 1\.' "$MIXED/.draft/run-report.md")" -eq 4 ]
}

@test "record-commits.sh — a recorded group lands after every box shape, numbered past them, and touches none of them" {
  git -C "$WORK/proj" init -q
  git -C "$WORK/proj" config user.email t@example.invalid
  git -C "$WORK/proj" config user.name T
  git -C "$WORK/proj" commit -q --allow-empty -m initial
  git -C "$WORK/proj" commit -q --allow-empty -m "feat(010): recorded after the run"
  before=$(grep -E '^[[:space:]]*- \[[ x~]\] 1(\.[0-9]+)? ' "$MIXED/tasks.md")
  run bash "$PLUGIN_ROOT/scripts/record-commits.sh" "$MIXED" --range HEAD~1..HEAD
  [ "$status" -eq 0 ]
  echo "$output" | jq -e '.recorded == 1 and .group == 2'
  [ "$(grep -E '^[[:space:]]*- \[[ x~]\] 1(\.[0-9]+)? ' "$MIXED/tasks.md")" = "$before" ]
  grep -qF -- '  - [x] 2.1 - feat(010): recorded after the run' "$MIXED/tasks.md"
}

@test "park-story.sh — resume reads the same census: an open [ ] keeps the story in-progress, boxes untouched" {
  before=$(grep -E '^[[:space:]]*- \[[ x~]\]' "$MIXED/tasks.md")
  run bash "$PLUGIN_ROOT/scripts/park-story.sh" "$MIXED" --reason 'set aside'
  [ "$status" -eq 0 ]
  run bash "$PLUGIN_ROOT/scripts/park-story.sh" "$MIXED" --resume
  [ "$status" -eq 0 ]
  echo "$output" | jq -e '.status == "in-progress"'
  [ "$(grep -E '^[[:space:]]*- \[[ x~]\]' "$MIXED/tasks.md")" = "$before" ]
}

@test "every declared consumer is compared by a case in this harness" {
  # THE LOOP CLOSER. The roster derivation reddens when a script under
  # scripts/ reads the grammar and is not on the roster. This is the other
  # direction: a name ON the roster that no case here compares. Without it,
  # registering a script — one line of data — turns the derivation green while
  # its copy of the regex stays unmeasured.
  #
  # The check is on @test TITLES, so the convention it enforces is that a
  # comparison case names the consumer it compares. That convention is what
  # makes this harness readable at all.
  load_roster
  HARNESS="$PLUGIN_ROOT/tests/checkbox-grammar.bats"
  [ -f "$HARNESS" ]

  missing=()
  for s in "${CHECKBOX_CONSUMERS[@]}"; do
    stem="${s%.sh}"
    if ! grep -E '^@test ' "$HARNESS" | grep -qF "$stem"; then
      missing+=("$s")
    fi
  done

  if [ "${#missing[@]}" -gt 0 ]; then
    echo "declared consumers with no comparison case in ${HARNESS##*/}: ${missing[*]}"
    return 1
  fi
}
