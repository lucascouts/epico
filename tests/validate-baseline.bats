#!/usr/bin/env bats
# validate-run.sh --baseline: a gate that fails in the story is re-run on the
# base the story started from. Red there too, for a real failure, it is SKIP
# `red-on-base <sha>` — not the story's defect and not argued again. Green on
# base, the story broke it. A base that cannot run the command (no such
# command, a timeout) gives no verdict. The base reuses the installed
# dependencies, so a clean checkout without them never fakes "red on base".

bats_require_minimum_version 1.5.0

setup() {
  ROOT="$(cd "$BATS_TEST_DIRNAME/.." && pwd)"
  WORK=$(mktemp -d)
  PROJ="$WORK/proj"
  mkdir -p "$PROJ"
  git -C "$PROJ" init -q -b main
  # The fixture's own identity: a runner has no global one.
  git -C "$PROJ" config user.email t@example.invalid
  git -C "$PROJ" config user.name T
  printf 'node_modules/\n.epico/\n*.flag\n' > "$PROJ/.gitignore"
  printf 'v1\n' > "$PROJ/app.txt"
  git -C "$PROJ" add -A
  git -C "$PROJ" commit -q -m "chore: base"
  git -C "$PROJ" switch -q -c feat/story
  printf 'v2\n' > "$PROJ/app.txt"
  git -C "$PROJ" commit -q -am "feat(021): story work"
  STORY="$PROJ/.epico/stories/021-base"
  mkdir -p "$STORY"
}

teardown() { rm -rf "$WORK"; }

gates() {  # <gate lines...>
  {
    printf -- '---\nstory: base\nscale: fast\nstatus: done\n---\n\n## Task List\n\n- [x] 1 - Work\n  - [x] 1.1 - Do it\n    - Validation: `true`\n\n## Quality Gates\n\n- [x] All task validations pass\n'
    for g in "$@"; do printf -- '- [ ] %s\n' "$g"; done
  } > "$STORY/tasks.md"
}

entry() { jq -c --arg p "$1" '.entries[] | select(.id | startswith($p))' "$STORY/.draft/validation-run.json"; }

@test "a gate red on the base too is SKIP red-on-base, and the verdict passes" {
  gates 'Q1 — Security policy: `test -f SECURITY.md` passes'
  run bash "$ROOT/scripts/validate-run.sh" --story "$STORY" --baseline
  [ "$status" -eq 0 ]
  base=$(git -C "$PROJ" rev-parse --short=7 main)
  jq -e --arg q "red-on-base $base" '.result == "SKIP" and .qualifier == $q and (.detail | test("not the story.s defect"))' <<< "$(entry 'Q1 ')"
  [ "$(jq -r .verdict "$STORY/.draft/validation-run.json")" = pass ]
}

@test "a gate green on the base stays FAIL and says the story broke it" {
  gates 'Q1 — App unchanged: `grep -q v1 app.txt` passes'
  run bash "$ROOT/scripts/validate-run.sh" --story "$STORY" --baseline
  [ "$status" -eq 1 ]
  jq -e '.result == "FAIL" and (.detail | test("green on base [0-9a-f]{7}: the story broke it"))' <<< "$(entry 'Q1 ')"
}

@test "a base that cannot run the command gives no verdict: the gate stays FAIL" {
  printf 'exit 1\n' > "$PROJ/check.sh"
  git -C "$PROJ" add check.sh
  git -C "$PROJ" commit -q -m "feat(021): a check the base does not have"
  gates 'Q1 — Story check: `bash check.sh` passes'
  run bash "$ROOT/scripts/validate-run.sh" --story "$STORY" --baseline
  [ "$status" -eq 1 ]
  jq -e '.result == "FAIL" and (.detail | test("could not run it"))' <<< "$(entry 'Q1 ')"
}

@test "the base reuses the installed dependencies, so a missing node_modules never fakes red on base" {
  mkdir -p "$PROJ/node_modules/dep"
  touch "$PROJ/broken.flag"
  gates 'Q1 — Deps and no breakage: `test -d node_modules/dep && test ! -f broken.flag` passes'
  run bash "$ROOT/scripts/validate-run.sh" --story "$STORY" --baseline
  jq -e '.result == "FAIL" and (.detail | test("the story broke it"))' <<< "$(entry 'Q1 ')"
}

@test "the base worktree is removed, and without --baseline nothing is re-run on the base" {
  gates 'Q1 — Security policy: `test -f SECURITY.md` passes'
  run bash "$ROOT/scripts/validate-run.sh" --story "$STORY" --baseline
  [ "$(git -C "$PROJ" worktree list | wc -l)" -eq 1 ]
  run bash "$ROOT/scripts/validate-run.sh" --story "$STORY"
  [ "$status" -eq 1 ]
  jq -e '.result == "FAIL" and (.detail | test("base") | not)' <<< "$(entry 'Q1 ')"
}

@test "--base-ref names the base explicitly" {
  gates 'Q1 — Security policy: `test -f SECURITY.md` passes'
  run bash "$ROOT/scripts/validate-run.sh" --story "$STORY" --base-ref main
  [ "$status" -eq 0 ]
  jq -e '.qualifier | startswith("red-on-base ")' <<< "$(entry 'Q1 ')"
}

@test "validate-mode runs --baseline on a failing gate and routes red-on-base to Not verified, no question" {
  grep -q '\*\*When a gate FAILs, run the script once more with `--baseline`\*\*' "$ROOT/references/validate-mode.md"
  grep -q 'is not argued and not asked about' "$ROOT/references/validate-mode.md"
  grep -q 'a gate `red-on-base`' "$ROOT/references/run-end.md"
}
