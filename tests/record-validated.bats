#!/usr/bin/env bats
# epico-validated: the commit a story is validated against, recorded by a script
# before the Auditor's spawn, and carried into the archive manifest.

setup() {
  PLUGIN_ROOT="$(cd "$BATS_TEST_DIRNAME/.." && pwd)"
  P=$(mktemp -d)
  git -C "$P" init -q
  git -C "$P" -c user.email=t@t -c user.name=t commit -q --allow-empty -m init
  STORY="$P/.epico/stories/001-x"
  mkdir -p "$STORY"
}

teardown() { rm -rf "$P"; }

rec() { bash "$PLUGIN_ROOT/scripts/record-validated.sh" "$STORY"; }

@test "a clean tree records HEAD and dirty: false" {
  run rec
  [ "$status" -eq 0 ]
  head=$(git -C "$P" rev-parse HEAD)
  grep -qx "sha: $head" "$STORY/.draft/validated.yaml"
  grep -qx 'dirty: false' "$STORY/.draft/validated.yaml"
  echo "$output" | jq -e --arg h "$head" '.sha == $h and .dirty == false'
}

@test "changes under .epico/ do not make the tree dirty" {
  echo x > "$STORY/tasks.md"
  run rec
  grep -qx 'dirty: false' "$STORY/.draft/validated.yaml"
}

@test "a change outside .epico/ makes it dirty" {
  echo x > "$P/main.go"
  run rec
  grep -qx 'dirty: true' "$STORY/.draft/validated.yaml"
}

@test "outside a git repository nothing is written and the exit is 2" {
  rm -rf "$P/.git"
  run rec
  [ "$status" -eq 2 ]
  [ ! -e "$STORY/.draft/validated.yaml" ]
}

@test "validate runs it before the Auditor's spawn" {
  grep -qF 'epico-validated <story-dir>' "$PLUGIN_ROOT/references/validate-mode.md"
}

# 2026-11-25 sweep (O3/A11): with the story in the main tree and the code in a
# worktree reached through a linked .epico/, the main checkout's HEAD was recorded.
wt_commit() { git -C "$P-wt" -c user.email=t@t -c user.name=t commit -q --allow-empty -m "feat(001): in the worktree"; }

@test "a story reached through a worktree's linked .epico/ records the worktree's HEAD" {
  git -C "$P" worktree add -q "$P-wt" -b story
  wt_commit
  ln -s "$P/.epico" "$P-wt/.epico"
  out=$(cd "$P-wt" && bash "$PLUGIN_ROOT/scripts/record-validated.sh" "$P-wt/.epico/stories/001-x")
  story_sha=$(git -C "$P" rev-parse story) main_sha=$(git -C "$P" rev-parse HEAD)
  git -C "$P" worktree remove --force "$P-wt"
  [ "$(jq -r .sha <<< "$out")" = "$story_sha" ]
  [ "$story_sha" != "$main_sha" ]
}

@test "--tree names the tree explicitly, and a caller in another repository lends it nothing" {
  git -C "$P" worktree add -q "$P-wt" -b story
  wt_commit
  out=$(bash "$PLUGIN_ROOT/scripts/record-validated.sh" "$STORY" --tree "$P-wt")
  [ "$(jq -r .sha <<< "$out")" = "$(git -C "$P" rev-parse story)" ]
  grep -q "^tree: $P-wt$" "$STORY/.draft/validated.yaml"
  out=$(cd "$PLUGIN_ROOT" && bash scripts/record-validated.sh "$STORY")
  git -C "$P" worktree remove --force "$P-wt"
  [ "$(jq -r .sha <<< "$out")" = "$(git -C "$P" rev-parse HEAD)" ]
}

@test "the archive-on-pass marker is consumed into archive_on_pass: true" {
  mkdir -p "$STORY/.draft"
  printf 'answered_at: x\n' > "$STORY/.draft/archive-on-pass"
  run rec
  [ "$status" -eq 0 ]
  grep -qx 'archive_on_pass: true' "$STORY/.draft/validated.yaml"
  echo "$output" | jq -e '.archive_on_pass == true'
  [ ! -e "$STORY/.draft/archive-on-pass" ]
}

@test "a validation started without the marker records archive_on_pass: false" {
  mkdir -p "$STORY/.draft"
  printf 'answered_at: x\n' > "$STORY/.draft/archive-on-pass"
  rec >/dev/null
  run rec
  grep -qx 'archive_on_pass: false' "$STORY/.draft/validated.yaml"
  echo "$output" | jq -e '.archive_on_pass == false'
}
