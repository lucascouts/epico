#!/usr/bin/env bats
# scripts/hook-commit-identity-guard.sh — a commit is authored by the identity
# git already has. A headless run on a repository with no identity committed
# as the account's name and e-mail, passed with `git -c`; these cases pin that
# every inline identity is denied and every ordinary git call passes.

setup() {
  ROOT="$(cd "$BATS_TEST_DIRNAME/.." && pwd)"
}

# decide <command> → prints "deny" or "allow"
decide() {
  out=$(jq -n --arg c "$1" '{tool_name: "Bash", tool_input: {command: $c}}' \
    | bash "$ROOT/scripts/hook-commit-identity-guard.sh")
  if [ -n "$out" ] && printf '%s' "$out" | jq -e '.hookSpecificOutput.permissionDecision == "deny"' > /dev/null; then
    echo deny
  else
    echo allow
  fi
}

@test "I1: the exact command the headless run used is denied" {
  [ "$(decide 'cd /tmp/w; epico-close 001 1.1; git add a.js && git -c user.name=lucascs -c user.email=l@example.invalid commit -q -m "chore(001): x"')" = deny ]
}

@test "I2: --author and GIT_AUTHOR/GIT_COMMITTER variables are denied" {
  [ "$(decide 'git commit --author="A <a@example.invalid>" -m x')" = deny ]
  [ "$(decide 'GIT_AUTHOR_EMAIL=a@example.invalid git commit -m x')" = deny ]
  [ "$(decide 'GIT_COMMITTER_NAME=A git commit -m x')" = deny ]
}

@test "I3: writing an identity with git config is denied, in any scope" {
  [ "$(decide 'git config user.email a@example.invalid')" = deny ]
  [ "$(decide 'git config --global user.name "A B"')" = deny ]
  [ "$(decide 'git config --local user.email a@example.invalid && git commit -m x')" = deny ]
}

@test "I4: reading the identity and an ordinary commit pass" {
  [ "$(decide 'git config user.email')" = allow ]
  [ "$(decide 'git config --get user.name; git log -1')" = allow ]
  [ "$(decide 'git add a.js && git commit -q -m "feat(001): add a"')" = allow ]
  [ "$(decide 'npm test')" = allow ]
}

@test "I4b: a read with a redirection passes, a write followed by one is still denied (2026-11-25 sweep, A4)" {
  [ "$(decide 'git config user.email >/dev/null && echo identity_ok')" = allow ]
  [ "$(decide 'git config user.email 2>&1')" = allow ]
  [ "$(decide 'git config user.name 2>/dev/null || echo none')" = allow ]
  [ "$(decide 'git config --get user.email > /tmp/who')" = allow ]
  [ "$(decide 'git config user.email bot@example.invalid >/dev/null')" = deny ]
  [ "$(decide 'git config --global user.name Bot 2>&1')" = deny ]
}

@test "I5: the deny tells the model what to do instead" {
  out=$(jq -n '{tool_name: "Bash", tool_input: {command: "git -c user.email=a@example.invalid commit -m x"}}' \
    | bash "$ROOT/scripts/hook-commit-identity-guard.sh")
  printf '%s' "$out" | jq -r '.hookSpecificOutput.permissionDecisionReason' | grep -q 'do not commit'
}

@test "I6: hooks.json registers the guard on every Bash call, with no if filter" {
  jq -e '.hooks.PreToolUse[] | select(.matcher == "Bash") | .hooks[]
         | select(.command | test("hook-commit-identity-guard.sh")) | select(has("if") | not)' \
    "$ROOT/hooks/hooks.json" > /dev/null
}

@test "I7: run-mode.md states the rule the guard enforces" {
  grep -q '\*\*Commit as the identity git already has — never supply one.\*\*' "$ROOT/references/run-mode.md"
}

@test "I8: an identity is denied however long the command is" {
  # A pipe holds 64 KiB. Past it, `printf | grep -q` under pipefail returned the
  # writer's SIGPIPE instead of grep's match, and the guard let the commit pass.
  # 100,000 bytes stay under the 128 KiB Linux allows for one argument of jq.
  pad=$(head -c 100000 /dev/zero | tr '\0' 'a')
  [ "$(decide "git -c user.name=A -c user.email=a@example.invalid commit -m x
: $pad")" = deny ]
  [ "$(decide "git config --global user.name Bot
: $pad")" = deny ]
  [ "$(decide "git add a.js && git commit -m x
: $pad")" = allow ]
  # A CI runner ignores SIGPIPE: the writer then reports a broken pipe, and
  # nothing but the decision may reach the caller.
  for cmd in 'git -c user.name=A commit -m x' 'git config --global user.name Bot'; do
    run bash -c 'trap "" PIPE; jq -n --arg c "$1" "{tool_name:\"Bash\",tool_input:{command:\$c}}" | bash "$2"' _ "$cmd
: $pad" "$ROOT/scripts/hook-commit-identity-guard.sh"
    echo "$output" | jq -e '.hookSpecificOutput.permissionDecision == "deny"'
  done
}
