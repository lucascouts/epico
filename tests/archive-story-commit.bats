#!/usr/bin/env bats
# archive-story.sh step 9: under the tracked-md policy the archive is committed
# locally, by name — the moved markdown, the index, the manifest — and never by
# an add that sweeps in .draft/. Left to a rule, the commit was made in one of
# two harness runs (2026-11-28). Skipped, with the reason in the report, under
# any other policy, with no git identity, or when other work is already staged.

bats_require_minimum_version 1.5.0
. "$BATS_TEST_DIRNAME/lib/archive-story-common.sh"

tracked_repo() {  # a repository where git tracks the story's markdown: effective tracked-md
  git -C "$PROJ" init -q -b main
  git -C "$PROJ" config user.email t@example.invalid
  git -C "$PROJ" config user.name T
  make_story 007-done complete
  mkdir -p "$PROJ/.epico/stories/007-done/.draft"
  printf 'note\n' > "$PROJ/.epico/stories/007-done/.draft/progress.log"
  git -C "$PROJ" add .epico/stories/007-done/story.md .epico/stories/007-done/tasks.md
  git -C "$PROJ" commit -q -m "docs(007): plan"
}

@test "under tracked-md the archive is one local commit of the moved markdown, never .draft/" {
  tracked_repo
  run --separate-stderr bash "$ARCHIVE_SH" .epico/stories/007-done
  [ "$status" -eq 0 ]
  jq -e '.status == "archived" and (.commit.sha | type == "string")' <<< "$output"
  [ "$(git -C "$PROJ" log -1 --format=%s)" = "docs(007): archive story" ]
  files=$(git -C "$PROJ" show --name-only --format= HEAD)
  [[ "$files" == *".epico/archive/007-done/tasks.md"* ]]
  [[ "$files" == *".epico/archive/manifest.yaml"* ]]
  if grep -q '\.draft/' <<< "$files"; then echo 'a .draft file was committed'; return 1; fi
  [ -z "$(git -C "$PROJ" ls-files .epico/stories/007-done)" ]
}

@test "other staged work is never swept in: the commit is skipped and the archive stands" {
  tracked_repo
  printf 'wip\n' > "$PROJ/app.js"
  git -C "$PROJ" add app.js
  run --separate-stderr bash "$ARCHIVE_SH" .epico/stories/007-done
  [ "$status" -eq 0 ]
  jq -e '.status == "archived" and .commit.sha == null and (.commit.skipped | test("already staged"))' <<< "$output"
  [ "$(git -C "$PROJ" log -1 --format=%s)" = "docs(007): plan" ]
  [ -d "$PROJ/.epico/archive/007-done" ]
}

@test "outside tracked-md nothing is committed, and the report says why" {
  git -C "$PROJ" init -q -b main
  git -C "$PROJ" config user.email t@example.invalid
  git -C "$PROJ" config user.name T
  git -C "$PROJ" commit -q --allow-empty -m init
  make_story 008-local complete
  run --separate-stderr bash "$ARCHIVE_SH" .epico/stories/008-local
  [ "$status" -eq 0 ]
  jq -e '.commit.sha == null and (.commit.skipped | test("not tracked-md"))' <<< "$output"
  [ "$(git -C "$PROJ" log -1 --format=%s)" = init ]
}

@test "outside git the archive reports the skip and still succeeds" {
  make_story 009-nogit complete
  run --separate-stderr bash "$ARCHIVE_SH" .epico/stories/009-nogit
  [ "$status" -eq 0 ]
  jq -e '.status == "archived" and (.commit.skipped | test("not a git work tree"))' <<< "$output"
}
