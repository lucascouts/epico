#!/usr/bin/env bats
# epico-lanes: an approved plan becomes one worktree, branch and port per lane,
# a stacked base for a lane with one dependency, and a merge order.

bats_require_minimum_version 1.5.0

setup() {
  PLUGIN_ROOT="$(cd "$BATS_TEST_DIRNAME/.." && pwd)"
  WORK=$(mktemp -d)
  PROJ="$WORK/proj"
  mkdir -p "$PROJ"
  cd "$PROJ"
  git init -q -b main
  git config user.email t@example.invalid
  git config user.name T
  printf '.epico/\n.env.local\n' > .gitignore
  git add .gitignore && git commit -q -m init
  for s in 031-search 032-export 033-report; do
    mkdir -p ".epico/stories/$s"
    printf -- '---\nversion: 1\nscale: standard\nstatus: draft\n---\n- [ ] 1 - Do\n' > ".epico/stories/$s/tasks.md"
  done
  mkdir -p .epico/lanes
  PLAN=.epico/lanes/wave.json
  # Ports far from anything a test host runs.
  cat > "$PLAN" <<'EOF'
{"name": "wave", "base": "main", "port_base": 47000,
 "lanes": [{"id": 1, "story": "031-search", "depends_on": []},
           {"id": 2, "story": "032-export", "depends_on": [1]},
           {"id": 3, "story": "033-report", "depends_on": [1, 2]}]}
EOF
}

teardown() {
  cd /
  rm -rf "$WORK"
}

lanes() { bash "$PLUGIN_ROOT/scripts/lanes-setup.sh" "$@"; }

@test "each lane gets its worktree, branch, linked .epico and port" {
  run --separate-stderr lanes "$PLAN"
  [ "$status" -eq 0 ]
  echo "$output" | jq -e '.policy == "local-only" and .merge_order == [1,2,3]'
  for i in 1 2 3; do
    wt="$WORK/proj-lanes/wave-$i"
    [ -d "$wt" ]
    [ -L "$wt/.epico" ]
    [ -f "$wt/.epico/stories/031-search/tasks.md" ]
    grep -qx "PORT=$((47000 + 10 * i))" "$wt/.env.local"
  done
  [ "$(git -C "$WORK/proj-lanes/wave-1" symbolic-ref --short HEAD)" = lane/wave/1-search ]
  echo "$output" | jq -e '.lanes[0].command | test("claude \"/epico:epico stories run 031\"$")'
}

@test "one dependency stacks the lane on it; two or more wait on base" {
  run --separate-stderr lanes "$PLAN"
  [ "$status" -eq 0 ]
  echo "$output" | jq -e '.lanes[] | select(.id == 2) | .base == "lane/wave/1-search" and .wait_for == []'
  echo "$output" | jq -e '.lanes[] | select(.id == 3) | .base == "main" and .wait_for == [1,2]'
}

@test "re-running reuses the worktrees" {
  lanes "$PLAN" >/dev/null 2>&1
  run --separate-stderr lanes "$PLAN"
  [ "$status" -eq 0 ]
  [ "$(git worktree list | wc -l)" -eq 4 ]
}

@test "--dry validates and touches nothing" {
  run --separate-stderr lanes "$PLAN" --dry
  [ "$status" -eq 0 ]
  echo "$output" | jq -e '.dry == true and (.lanes | length) == 3'
  [ ! -e "$WORK/proj-lanes" ]
  [ "$(git worktree list | wc -l)" -eq 1 ]
}

@test "a cycle, an unknown dependency or a missing story is refused before any git change" {
  jq '.lanes[0].depends_on = [3]' "$PLAN" > cyc.json
  run --separate-stderr lanes cyc.json
  [ "$status" -eq 2 ]
  [[ "$stderr" == *cycle* ]]
  jq '.lanes[0].depends_on = [9]' "$PLAN" > unk.json
  run --separate-stderr lanes unk.json
  [ "$status" -eq 2 ]
  jq '.lanes[0].story = "099-nope"' "$PLAN" > miss.json
  run --separate-stderr lanes miss.json
  [ "$status" -eq 2 ]
  [ ! -e "$WORK/proj-lanes" ]
}

@test "a .env.local git does not ignore is never written" {
  printf '.epico/\n' > .gitignore
  git commit -q -am 'track env'
  run --separate-stderr lanes "$PLAN"
  [ "$status" -eq 0 ]
  echo "$output" | jq -e '[.lanes[].port_written] | all(. == false)'
  [ ! -e "$WORK/proj-lanes/wave-1/.env.local" ]
  [[ "$stderr" == *"not git-ignored"* ]]
}

@test "under tracked-md the lane stories are committed once and every branch carries them" {
  printf '.env.local\n.epico/**/.draft/\n' > .gitignore
  printf 'tracked-md\n' > .epico/.gitpolicy
  git add .gitignore .epico/.gitpolicy && git commit -q -m policy
  mkdir -p .epico/stories/031-search/.draft && echo scratch > .epico/stories/031-search/.draft/notes.md
  run --separate-stderr lanes "$PLAN"
  echo "stderr: $stderr"
  [ "$status" -eq 0 ]
  echo "$output" | jq -e '.policy == "tracked-md" and .committed != null'
  [ "$(git log -1 --format=%s main)" = "docs(lanes): plan wave" ]
  [ "$(git show --name-only --format= main | sort | tr '\n' ' ')" = ".epico/stories/031-search/tasks.md .epico/stories/032-export/tasks.md .epico/stories/033-report/tasks.md " ]
  [ -f "$WORK/proj-lanes/wave-3/.epico/stories/033-report/tasks.md" ]
  [ ! -L "$WORK/proj-lanes/wave-3/.epico" ]
}

@test "a port already in use is reported and not written" {
  python3 -I -c 'import socket,time; s=socket.socket(); s.setsockopt(socket.SOL_SOCKET, socket.SO_REUSEADDR, 1); s.bind(("127.0.0.1", 47010)); s.listen(); time.sleep(30)' &
  pid=$!
  for _ in $(seq 50); do (exec 3<>/dev/tcp/127.0.0.1/47010) 2>/dev/null && break; sleep 0.1; done
  run --separate-stderr lanes "$PLAN"
  kill "$pid" 2>/dev/null || true
  [ "$status" -eq 0 ]
  echo "$output" | jq -e '.lanes[] | select(.id == 1) | .port_written == false'
  [[ "$stderr" == *"port 47010 is in use"* ]]
  echo "$output" | jq -e '.lanes[] | select(.id == 2) | .port_written == true'
}
