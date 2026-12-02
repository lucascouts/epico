#!/usr/bin/env bats
# hook-archive-preanswer.sh: the end-of-run answer *Validate, and archive on a
# pass* becomes .draft/archive-on-pass, read from the chosen option's
# description — never from a label, never from an option that only mentions
# the command.

setup() {
  PLUGIN_ROOT="$(cd "$BATS_TEST_DIRNAME/.." && pwd)"
  WORK=$(mktemp -d)
  mkdir -p "$WORK/.epico/stories/020-home-overview" "$WORK/app/src"
  MARK="$WORK/.epico/stories/020-home-overview/.draft/archive-on-pass"
}

teardown() { rm -rf "$WORK"; }

# payload <chosen label> <validate description> <stop description> [cwd]
payload() {
  jq -n --arg l "$1" --arg vd "$2" --arg sd "$3" --arg cwd "${4:-$WORK}" '{
    tool_name: "AskUserQuestion", cwd: $cwd,
    tool_input: {questions: [{question: "Próximo passo?", header: "Fim", multiSelect: false,
      options: [{label: "Validar a 020 (Recomendado)", description: $vd},
                {label: "Parar aqui", description: $sd}]}]},
    tool_response: {questions: [], answers: {"Próximo passo?": $l}}}'
}

hook() { bash "$PLUGIN_ROOT/scripts/hook-archive-preanswer.sh"; }

@test "choosing the validate step writes the marker, in any language" {
  payload 'Validar a 020 (Recomendado)' '/epico:epico stories validate 020 — o Auditor reroda o que mudou' 'Nada roda agora.' > "$WORK/in.json"
  run bash "$PLUGIN_ROOT/scripts/hook-archive-preanswer.sh" < "$WORK/in.json"
  [ "$status" -eq 0 ]
  [ -z "$output" ]
  grep -q '^answered_at: ' "$MARK"
  grep -qx 'label: "Validar a 020 (Recomendado)"' "$MARK"
}

@test "the NNN-first command form and a backticked command count too" {
  payload 'Validar a 020 (Recomendado)' '`/epico:epico stories 020 validate` — revalida' 'x' | hook
  [ -f "$MARK" ]
}

@test "a Stop option that only mentions the command writes nothing" {
  payload 'Parar aqui' '/epico:epico stories validate 020 — valida' 'Nada roda agora; valide depois (/epico:epico stories validate 020).' | hook
  [ ! -e "$MARK" ]
}

@test "a refine step writes nothing" {
  payload 'Validar a 020 (Recomendado)' '/epico:epico stories refine 020 — incorpora as pendências' 'x' | hook
  [ ! -e "$MARK" ]
}

@test "a session started in a sub-directory still finds the story" {
  payload 'Validar a 020 (Recomendado)' '/epico:epico stories validate 020 — valida' 'x' "$WORK/app/src" | hook
  [ -f "$MARK" ]
}

@test "an unknown story, another tool or a malformed payload is silent and exits 0" {
  payload 'Validar a 020 (Recomendado)' '/epico:epico stories validate 099 — x' 'x' > "$WORK/in.json"
  run bash "$PLUGIN_ROOT/scripts/hook-archive-preanswer.sh" < "$WORK/in.json"
  [ "$status" -eq 0 ] && [ -z "$output" ]
  run bash -c "echo '{\"tool_name\":\"Bash\"}' | bash '$PLUGIN_ROOT/scripts/hook-archive-preanswer.sh'"
  [ "$status" -eq 0 ] && [ -z "$output" ]
  run bash -c "echo 'not json' | bash '$PLUGIN_ROOT/scripts/hook-archive-preanswer.sh'"
  [ "$status" -eq 0 ] && [ -z "$output" ]
  [ ! -e "$MARK" ]
}
