#!/usr/bin/env bats
# validate-run.sh defects found in real use (2026-11-25 sweep,
# .epico/docs/analise-casos-reais-2026-11-25.md, T1 and T9):
#   - the documented E2E form ``E2E · `tool` · `path` `` was read as the tool,
#     "test file missing: playwright" 101 times in 18 transcripts
#   - a failed command's output was deleted, so the agent re-ran 30-min gates
#     by hand to read it
#   - `--only Q13` matched nothing and silently repeated the old FAIL, and a
#     gate prefix Q1 also named Q10–Q19
#   - the 300 s default cut real suites; a cut command now reads apart (timeout)

bats_require_minimum_version 1.5.0

setup() {
  ROOT="$(cd "$BATS_TEST_DIRNAME/.." && pwd)"
  WORK=$(mktemp -d)
  PROJ="$WORK/proj"
  STORY="$PROJ/.epico/stories/011-cart"
  mkdir -p "$STORY" "$PROJ/e2e" "$PROJ/tests"
  git -C "$PROJ" init -q
  git -C "$PROJ" -c user.email=t@example.invalid -c user.name=t commit -q --allow-empty -m "feat(011): cart"
  touch "$PROJ/e2e/cart.spec.ts" "$PROJ/tests/cart_test.sh" "$PROJ/q13.ok"
  cat > "$STORY/tasks.md" <<'EOF'
---
story: cart
type: feature
scale: standard
engineering: project
status: in-progress
---

# Implementation Plan - Cart

## Task List

- [x] 1 - Cart

  - [x] 1.1 - Unit form
    - Tests: Unit · `tests/cart_test.sh` — adds, removes
    - Validation: `true` exits 0

  - [x] 1.2 - E2E form with the tool segment
    - Tests: E2E · `playwright` · `e2e/cart.spec.ts` — checkout path
    - Validation: `true` exits 0

  - [x] 1.3 - Covered elsewhere
    - Tests: Covered by Task 1.1
    - Validation: `true` exits 0

  - [x] 1.4 - Fails loudly
    - Validation: `sh -c 'echo first line of the reason; echo the real reason >&2; exit 3'` exits 0

## Quality Gates

- [ ] All task validations pass
- [ ] Q1 — Lint: `true` passes
- [ ] Q13 — Suite: `test -f q13.ok` passes
EOF
}

teardown() { rm -rf "$WORK"; }

result() { jq -r --arg i "$1" '.entries[] | select(.id == $i) | .result' "$STORY/.draft/validation-run.json"; }

@test "the Tests path is the last span before the scenarios, so an E2E tool segment is not read as the path" {
  run bash "$ROOT/scripts/validate-run.sh" --story "$STORY"
  [ "$(result 1.1)" = PASS ]
  [ "$(result 1.2)" = PASS ]
  [ "$(result 1.3)" = PASS ]
  if jq -e '.entries[] | select(.detail | test("test file missing"))' "$STORY/.draft/validation-run.json"; then echo 'a present test file was reported missing'; return 1; fi
  [ "$(jq -r '.entries[] | select(.id == "1.2") | .source.tests' "$STORY/.draft/validation-run.json")" = e2e/cart.spec.ts ]
}

@test "an E2E path that does not exist is still caught, under its own name" {
  rm "$PROJ/e2e/cart.spec.ts"
  run bash "$ROOT/scripts/validate-run.sh" --story "$STORY"
  [ "$(result 1.2)" = FAIL ]
  jq -e '.entries[] | select(.id == "1.2") | .detail == "test file missing: e2e/cart.spec.ts"' "$STORY/.draft/validation-run.json"
}

@test "a failed command keeps its whole output and names the log; a later pass removes it" {
  run bash "$ROOT/scripts/validate-run.sh" --story "$STORY"
  [ "$(result 1.4)" = FAIL ]
  [ -f "$STORY/.draft/validation-logs/1.4.log" ]
  grep -q 'the real reason' "$STORY/.draft/validation-logs/1.4.log"
  jq -e '.entries[] | select(.id == "1.4") | .detail | test("log: .draft/validation-logs/1.4.log")' "$STORY/.draft/validation-run.json"
  sed -i "s/exit 3'/exit 0'/" "$STORY/tasks.md"
  run bash "$ROOT/scripts/validate-run.sh" --story "$STORY" --only 1.4
  [ "$(result 1.4)" = PASS ]
  [ ! -e "$STORY/.draft/validation-logs/1.4.log" ]
}

@test "--only with an id that names no entry is bad usage and lists the valid ids" {
  run bash "$ROOT/scripts/validate-run.sh" --story "$STORY" --only 9.9
  [ "$status" -eq 2 ]
  [[ "$output" == *"--only '9.9' names no entry"* ]]
  [[ "$output" == *"1.4"* ]]
  [[ "$output" == *"gate:Q13"* ]]
  [ ! -f "$STORY/.draft/validation-run.json" ]
}

@test "--only takes a bare gate id, and a gate prefix matches whole tokens: Q1 is not Q13" {
  q13() { jq -r '.entries[] | select(.id | startswith("Q13")) | .result' "$STORY/.draft/validation-run.json"; }
  run bash "$ROOT/scripts/validate-run.sh" --story "$STORY"
  [ "$(q13)" = PASS ]
  rm "$PROJ/q13.ok"
  run bash "$ROOT/scripts/validate-run.sh" --story "$STORY" --only Q1
  [ "$(q13)" = PASS ]
  run bash "$ROOT/scripts/validate-run.sh" --story "$STORY" --only Q13
  [ "$(q13)" = FAIL ]
  touch "$PROJ/q13.ok"
  run bash "$ROOT/scripts/validate-run.sh" --story "$STORY" --only 'gate:Q13 —'
  [ "$(q13)" = PASS ]
}

@test "a command cut by the timeout is FAIL with qualifier timeout, apart from a red one" {
  sed -i 's/Q1 — Lint: `true`/Q1 — Lint: `sleep 5`/' "$STORY/tasks.md"
  run bash "$ROOT/scripts/validate-run.sh" --story "$STORY" --timeout 1
  [ "$(jq -r '.entries[] | select(.id | startswith("Q1 ")) | .qualifier' "$STORY/.draft/validation-run.json")" = timeout ]
  [ "$(jq -r '.entries[] | select(.id == "1.4") | .qualifier' "$STORY/.draft/validation-run.json")" = null ]
}

@test "the default per-command timeout is 1800 s and validate-mode.md documents --timeout" {
  grep -q 'TIMEOUT=1800' "$ROOT/scripts/validate-run.sh"
  grep -q -- '--timeout' "$ROOT/references/validate-mode.md"
}

# Wave 2 (2026-11-25 sweep, T1): validation stops redoing the run's work.

@test "closing a gate's box after it passed does not make --since-last re-run it" {
  run bash "$ROOT/scripts/validate-run.sh" --story "$STORY"
  sed -i 's/^- \[ \] Q1 — Lint/- [x] Q1 — Lint/' "$STORY/tasks.md"
  run bash "$ROOT/scripts/validate-run.sh" --story "$STORY" --since-last
  jq -e '.entries[] | select(.id | startswith("Q1 ")) | .kept != null' "$STORY/.draft/validation-run.json"
  jq -e '.scope.rerun | index("1.4") != null' "$STORY/.draft/validation-run.json"
}

@test "each run entry records its duration, and an explicit --timeout wins over it" {
  run bash "$ROOT/scripts/validate-run.sh" --story "$STORY"
  jq -e '.entries[] | select(.id == "1.1") | .duration_s | type == "number"' "$STORY/.draft/validation-run.json"
  jq '(.entries[] | select(.id | startswith("Q1 ")) | .duration_s) = 100' "$STORY/.draft/validation-run.json" > "$WORK/j" && mv "$WORK/j" "$STORY/.draft/validation-run.json"
  sed -i 's/Q1 — Lint: `true`/Q1 — Lint: `sleep 3`/' "$STORY/tasks.md"
  run bash "$ROOT/scripts/validate-run.sh" --story "$STORY" --timeout 1
  jq -e '.entries[] | select(.id | startswith("Q1 ")) | .qualifier == "timeout" and (.detail | test("timed out after 1s"))' "$STORY/.draft/validation-run.json"
}

@test "the report records the host, and the progress file names every entry and the end" {
  run bash "$ROOT/scripts/validate-run.sh" --story "$STORY"
  jq -e '.host.cores >= 1 and (.host | has("load1"))' "$STORY/.draft/validation-run.json"
  P="$STORY/.draft/validation-run.progress"
  [ -f "$P" ]
  jq -se 'map(select(.entry)) | (length >= 2) and (map(.total) | unique | length == 1) and (map(.index) == (map(.index) | sort))' "$P"
  jq -se 'last | .done == true and .verdict == "fail"' "$P"
}

@test "--dry checks the plan's commands without running or writing anything" {
  cat > "$PROJ/package.json" <<'JSON'
{"scripts": {"test": "true", "lint": "true"}}
JSON
  printf 'check:\n\ttrue\n.PHONY: check\n' > "$PROJ/Makefile"
  cat >> "$STORY/tasks.md" <<'EOF2'
- [ ] Q20 — Unit: `npm run test` passes
- [ ] Q21 — Typo script: `npm run tset` passes
- [ ] Q22 — Make: `make check` passes
- [ ] Q23 — Missing target: `make chekc` passes
- [ ] Q24 — Missing tool: `no-such-tool-xyz --all` passes
EOF2
  # npm and make as stubs: --dry only asks whether they resolve, and a runner's
  # test job installs neither.
  mkdir -p "$WORK/bin"
  printf '#!/bin/sh\nexit 0\n' > "$WORK/bin/npm"; cp "$WORK/bin/npm" "$WORK/bin/make"; chmod +x "$WORK/bin/npm" "$WORK/bin/make"
  objects_before=$(git -C "$PROJ" count-objects -v | awk '/^(count|in-pack):/ {n += $2} END {print n}')
  PATH="$WORK/bin:$PATH" run --separate-stderr bash "$ROOT/scripts/validate-run.sh" --story "$STORY" --dry
  [ "$status" -eq 1 ]
  [ "$(git -C "$PROJ" count-objects -v | awk '/^(count|in-pack):/ {n += $2} END {print n}')" = "$objects_before" ]
  [ ! -e "$STORY/.draft/validation-run.json" ]
  [ ! -e "$STORY/.draft" ]
  jq -e '.ok == false' <<< "$output"
  jq -e '[.problems[].id | split(" ")[0]] | sort == ["Q21", "Q23", "Q24"]' <<< "$output"
  jq -e '.problems[] | select(.id | startswith("Q21")) | .problem == "package.json has no script '"'"'tset'"'"'"' <<< "$output"
}

@test "--dry on a plan whose commands all resolve exits 0" {
  run --separate-stderr bash "$ROOT/scripts/validate-run.sh" --story "$STORY" --dry
  [ "$status" -eq 0 ]
  jq -e '.ok == true and .checked >= 5' <<< "$output"
}

@test "--dry leaves to the run what it cannot resolve: placeholders, expansions, prose and a script the story creates" {
  cat > "$PROJ/package.json" <<'JSON'
{"scripts": {"test": "true"}}
JSON
  printf 'check:\n\ttrue\n' > "$PROJ/Makefile"
  cat >> "$STORY/tasks.md" <<'EOF2'
- [ ] Q30 — Placeholder: `gh pr view <n> --json state` passes
- [ ] Q31 — Expansion: `make GOTOOLCHAIN=go$(sed -n 's/x//p' v.env) check` passes
- [ ] Q32 — Variable: `make $GT check` passes
- [ ] Q33 — Prose: `no persisted data` passes
- [ ] Q34 — Builtin: `npm outdated; true` passes
- [ ] Q35 — Created by the story: `scripts/cutover.sh --env staging` passes
- [ ] Q36 — Named again: `scripts/cutover.sh` is written by a sub-task
- [ ] Q37 — Missing tool: `no-such-db-cli -c "select 1"` passes
EOF2
  mkdir -p "$WORK/bin"
  printf '#!/bin/sh\nexit 0\n' > "$WORK/bin/npm"; cp "$WORK/bin/npm" "$WORK/bin/make"; cp "$WORK/bin/npm" "$WORK/bin/gh"; chmod +x "$WORK/bin/"*
  PATH="$WORK/bin:$PATH" run --separate-stderr bash "$ROOT/scripts/validate-run.sh" --story "$STORY" --dry
  jq -e '[.problems[].id | split(" ")[0]] == ["Q37"]' <<< "$output"
}
