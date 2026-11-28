#!/usr/bin/env bats
# record-commits.sh (epico-record): work done outside the run engine becomes one
# group of closed boxes, one per commit, from the branch's history — the record
# a two-developer project was writing by hand after every inline run
# (2026-11-25 sweep, P1/P8).

bats_require_minimum_version 1.5.0

setup() {
  ROOT="$(cd "$BATS_TEST_DIRNAME/.." && pwd)"
  SCRIPT="$ROOT/scripts/record-commits.sh"
  WORK=$(mktemp -d)
  P="$WORK/proj"
  mkdir -p "$P"
  git -C "$P" init -q -b main
  # The fixture's own identity: a runner has no global one.
  git -C "$P" config user.email t@example.invalid
  git -C "$P" config user.name T
  printf '.epico/\n' > "$P/.gitignore"
  git -C "$P" add .gitignore
  git -C "$P" commit -q -m "chore: base"
  git -C "$P" switch -q -c feat/007-cart
  STORY="$P/.epico/stories/007-cart"
  mkdir -p "$STORY"
  cat > "$STORY/story.md" <<'EOF'
---
story: 007-cart
type: feature
scale: standard
engineering: project
version: 1
created: 2026-11-20
status: draft
---

# Story - Server cart

## Introduction

A cart.
EOF
  mkdir -p "$P/src" "$P/tests"
  printf 'a\n' > "$P/src/cart.ts"; git -C "$P" add src; git -C "$P" commit -q -m "feat(007): cart store"
  printf 'b\n' > "$P/tests/cart.test.ts"; git -C "$P" add tests; git -C "$P" commit -q -m "test(007): cart cases"
  printf 'c\n' > "$P/README.md"; git -C "$P" add README.md; git -C "$P" commit -q -m "docs: unrelated readme"
}

teardown() { rm -rf "$WORK"; }

rec() { run --separate-stderr bash -c 'cd "$1" && shift && bash "$@"' _ "$P" "$SCRIPT" "$@"; }

@test "with no tasks.md, one is created from story.md: one closed box per anchored commit, files and Commit named" {
  rec 007
  [ "$status" -eq 0 ]
  jq -e '.recorded == 2 and .group == 1 and .created == true and .file == "tasks.md"' <<< "$output"
  T="$STORY/tasks.md"
  grep -q '^scale: standard$' "$T"
  grep -q '^engineering: project$' "$T"
  grep -q '^# Implementation Plan - Server cart$' "$T"
  grep -qE '^- \[x\] 1 - Recorded from [0-9a-f]+\.\.HEAD \(2 commits\)$' "$T"
  grep -q '^  - \[x\] 1.1 - feat(007): cart store$' "$T"
  grep -q '^    - Files: `src/cart.ts`$' "$T"
  grep -q '^    - Commit: "test(007): cart cases"$' "$T"
  if grep -q 'unrelated readme' "$T"; then echo 'an unanchored commit was recorded'; return 1; fi
  grep -q '^## Quality Gates$' "$T"
}

@test "a second run records only what is new, and --all takes the unanchored commits too" {
  rec 007
  rec 007
  jq -e '.recorded == 0 and .skipped_known == 2' <<< "$output"
  rec 007 --all
  jq -e '.recorded == 1 and .group == 2 and .skipped_known == 2' <<< "$output"
  grep -q '^  - \[x\] 2.1 - docs: unrelated readme$' "$STORY/tasks.md"
}

@test "into an existing tasks.md the group lands before Quality Gates, after the last group" {
  cat > "$STORY/tasks.md" <<'EOF'
---
story: 007-cart
scale: standard
status: in-progress
---

## Task List

- [x] 1 - Planned
  - [x] 1.1 - Planned work
    - Commit: "feat(007): cart store"

## Quality Gates

- [ ] All task validations pass
EOF
  rec 007
  jq -e '.recorded == 1 and .group == 2 and .skipped_known == 1' <<< "$output"
  awk '/^- \[x\] 2 - Recorded/ {g = NR} /^## Quality Gates/ {q = NR} END {exit !(g && q && g < q)}' "$STORY/tasks.md"
}

@test "a recorded story passes validate-run: every commit is found" {
  rec 007
  run bash "$ROOT/scripts/validate-run.sh" --story "$STORY"
  jq -e '[.entries[] | select(.kind == "sub")] | length == 2 and all(.detail | test("commit not found") | not)' "$STORY/.draft/validation-run.json"
}

@test "--dry writes nothing and returns the markdown" {
  rec 007 --dry
  [ "$status" -eq 0 ]
  [ ! -e "$STORY/tasks.md" ]
  jq -e '.markdown | test("feat\\(007\\): cart store")' <<< "$output"
}

@test "refuses a CRLF tasks.md, and outside git; a bad argument is usage" {
  printf -- '---\r\nstory: 007-cart\r\n---\r\n' > "$STORY/tasks.md"
  rec 007
  [ "$status" -eq 1 ]
  jq -e '.status == "refused" and (.reason | test("CRLF"))' <<< "$output"
  run bash "$SCRIPT" "$STORY" --bogus
  [ "$status" -eq 2 ]
}

@test "a story.md missing some frontmatter fields still yields a tasks.md, and one commit reads singular" {
  printf -- '---\nstory: 007-cart\nscale: standard\n---\n\n# Story - Cart\n' > "$STORY/story.md"
  git -C "$P" reset -q --hard HEAD~2
  rec 007
  [ "$status" -eq 0 ]
  jq -e '.recorded == 1 and .created == true' <<< "$output"
  grep -qE '\(1 commit\)$' "$STORY/tasks.md"
  if grep -q '^engineering:' "$STORY/tasks.md"; then echo 'a missing field was invented'; return 1; fi
}

@test "refine-mode routes committed work to epico-record and never adds open boxes for it" {
  f="$ROOT/references/refine-mode.md"
  grep -q '^## Recording Committed Work' "$f"
  grep -q '\*\*a refine never adds open boxes for code that exists\*\*' "$f"
  grep -q 'Never write a recorded `\[x\]` by hand' "$f"
  [ -x "$ROOT/bin/epico-record" ]
}
