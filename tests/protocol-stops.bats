#!/usr/bin/env bats
# Protocol stops that only ever had one answer are gone, and test authoring
# happens once, against a reviewed plan (2026-11-25 sweep, T2/T3):
#   - a developer's, a Fast or a spike run goes straight through (run-defaults.bats D1)
#   - the run's confirmation never recommends a stricter gating than the default
#   - an in-scope tech-review finding is fixed without asking
#   - under tracked-md the story's markdown is committed without asking
#   - the Reviewer reads the plan before the Test Advisor writes tests for it
#   - a batch authors tests for the next story per lane; the rest at run start

ROOT="$BATS_TEST_DIRNAME/.."

@test "the run's confirmation recommends the story's default gating, never a stricter one" {
  grep -q 'whose recommended option is the default this story gets from the Execution Flags table, never a stricter one' "$ROOT/references/run-mode.md"
}

@test "an in-scope tech-review finding is fixed without asking; only widening scope or rejecting a finding asks" {
  f="$ROOT/references/run-tech-review.md"
  grep -q "Fix an issue inside the sub-task's scope without asking" "$f"
  grep -q '\*\*Ask only\*\* when a fix would widen the scope' "$f"
  if grep -q 'Present issues to user' "$f"; then echo 'the old ask-first rule is back'; return 1; fi
}

@test "under tracked-md the story's markdown is committed without a question, never .draft/" {
  grep -q '\*\*When the effective policy is `tracked-md`\*\* (`epico-gitpolicy`), the policy is the answer, so do not ask' "$ROOT/references/run-mode.md"
  grep -q 'never `.draft/`' "$ROOT/references/run-mode.md"
}

@test "the Reviewer runs before the Test Advisor, on the task structure without Tests fields" {
  f="$ROOT/references/phase-gates.md"
  grep -q '\*\*Before the Test Advisor, never after it\*\*' "$f"
  grep -q 'after the \[Reviewer\](#reviewer-sub-agent-full-mode-only) has read it and its findings are fixed' "$f"
  grep -q 'before tests are authored' "$ROOT/agents/reviewer.md"
}

@test "a batch authors tests for the next story per lane, defers the rest, and run mode honours the marker" {
  grep -q 'Phase 3 runs the Test Advisor now for the next story of each lane' "$ROOT/references/batch-create.md"
  grep -q 'records `phase_3: at-run` in `.draft/meta.yaml`' "$ROOT/references/batch-create.md"
  grep -q 'carries `phase_3: at-run` is not this case' "$ROOT/references/run-mode.md"
}

@test "the plan's commands are checked with --dry before approval" {
  grep -q 'epico-validate-run --story <dir> --dry' "$ROOT/references/phase-gates.md"
}

@test "the end-of-run Validate carries the archive: one answer, a failure archives nothing, deferred boxes still ask" {
  grep -q '\*\*The Validate option carries the archive with it\*\*' "$ROOT/references/run-end.md"
  grep -q '^### Pre-answered from the run' "$ROOT/references/validate-mode.md"
  grep -q 'the pre-answer is a yes to archiving, never to a guard flag' "$ROOT/references/validate-mode.md"
  grep -q '\*\*Ask anyway\*\* — with the prompt below — when the census shows deferred boxes' "$ROOT/references/validate-mode.md"
}

@test "under tracked-md epico-archive commits the archive itself, and a skipped commit is never followed by git add .epico" {
  f="$ROOT/references/validate-mode.md"
  grep -q '\*\*Under the `tracked-md` policy `epico-archive` commits the archive itself\*\*' "$f"
  grep -q 'never follow a skipped commit with `git add .epico`' "$f"
}
