#!/usr/bin/env bats
# bats suite for agy-guard — hermetic: stub CLI, fake proxy, throwaway $HOME.
#   bats tests/guard.bats        (or: ./tests/run.sh)
#
# Nothing here talks to the real Antigravity CLI or the real network.

setup_file() {
  SRC_DIR="$(cd "$BATS_TEST_DIRNAME/.." && pwd)"
  export SRC_DIR
  export GUARD="$SRC_DIR/agy-guard"
  PROXY_PORT=$((20000 + RANDOM % 20000))
  export PROXY_PORT
  python3 "$SRC_DIR/tests/fake-proxy.py" "$PROXY_PORT" >"$BATS_FILE_TMPDIR/proxy.log" 2>&1 &
  export PROXY_PID=$!
  for _ in $(seq 1 50); do
    grep -q ready "$BATS_FILE_TMPDIR/proxy.log" 2>/dev/null && return 0
    sleep 0.1
  done
  echo "fake proxy did not start" >&2
  return 1
}

teardown_file() {
  kill "$PROXY_PID" 2>/dev/null || true
}

setup() {
  TMP_HOME="$BATS_TEST_TMPDIR/home"
  mkdir -p "$TMP_HOME/.local/bin"
  export HOME="$TMP_HOME"
  export PATH="$HOME/.local/bin:/usr/bin:/bin:$PATH"

  STUB="$BATS_TEST_TMPDIR/stub-cli"
  cat >"$STUB" <<'EOF'
#!/usr/bin/env bash
# --stub-exit N: exercise CLI exit-status propagation through the guard
[ "${1:-}" = "--stub-exit" ] && stub_rc="${2:-0}" || stub_rc=""
printf 'ARGS: %s\n' "$*"
printf 'HTTP_PROXY=%s\n' "${HTTP_PROXY:-}"
printf 'HTTPS_PROXY=%s\n' "${HTTPS_PROXY:-}"
printf 'ALL_PROXY=%s\n' "${ALL_PROXY:-}"
printf 'NO_PROXY=%s\n' "${NO_PROXY:-}"
printf 'GATEWAY_URL=%s\n' "${AGY_LLM_GATEWAY_URL:-}"
printf 'GATEWAY_WIRE=%s\n' "${AGY_LLM_GATEWAY_WIRE_PROTOCOL:-}"
printf 'GATEWAY_MODELS=%s\n' "${AGY_LLM_GATEWAY_MODELS:-}"
printf 'GATEWAY_KEY=%s\n' "${AGY_LLM_GATEWAY_API_KEY:-}"
# traffic for `trace`: one TLS (CONNECT) and one plain-http dial, both optional
curl -s -o /dev/null --max-time 5 https://accounts.example.invalid/x 2>/dev/null || true
curl -s -o /dev/null --max-time 5 http://plain.example.invalid/y 2>/dev/null || true
[ -t 0 ] && printf 'STDIN_IS_TTY=1\n'
[ -t 1 ] && printf 'STDOUT_IS_TTY=1\n'
[ -n "${stub_rc:-}" ] && exit "$stub_rc"
exit 0
EOF
  chmod +x "$STUB"
  export ANTIGRAVITY_CLI_BIN="$STUB"

  # plain-http probe through the stub proxy: no CONNECT, no real network
  export ANTIGRAVITY_PROXY="http://127.0.0.1:$PROXY_PORT"
  export AGY_GUARD_PROBE_URL="http://probe.invalid/generate_204"
}

# ---------------------------------------------------------------- guard help
@test "--gh prints the guard help, not the CLI help" {
  run "$GUARD" --gh
  [ "$status" -eq 0 ]
  [[ "$output" == *"fail-closed proxy launcher"* ]]
  [[ "$output" == *"Exit codes: 0 success"* ]]
}

@test "--guard-version prints the guard version only" {
  run "$GUARD" --guard-version
  [ "$status" -eq 0 ]
  [ "$output" = "$("$GUARD" --guard-version)" ]
}

# ---------------------------------------------------------------- pass-through
@test "launcher forwards CLI args verbatim" {
  run "$GUARD" models --output json --effort high
  [ "$status" -eq 0 ]
  [[ "$output" == *"ARGS: models --output json --effort high"* ]]
}

@test "-h is forwarded to the CLI, never intercepted" {
  run "$GUARD" -h
  [ "$status" -eq 0 ]
  [[ "$output" == *"ARGS: -h"* ]]
}

@test "-- passes a management name through to the CLI" {
  run "$GUARD" -- restore
  [ "$status" -eq 0 ]
  [[ "$output" == *"ARGS: restore"* ]]
}

@test "launcher appends each invocation with args to the launch log" {
  LOG="$BATS_TEST_TMPDIR/launches.log"
  export AGY_GUARD_LAUNCH_LOG="$LOG"
  run "$GUARD" models --effort high
  [ "$status" -eq 0 ]
  run "$GUARD" -h
  [ "$status" -eq 0 ]
  [ -f "$LOG" ]
  [ "$(wc -l <"$LOG")" -eq 2 ]
  grep -q "agy models --effort high" "$LOG"
  grep -q "agy -h" "$LOG"
  stat -c '%a' "$LOG" | grep -qx '600'
}

@test "empty AGY_GUARD_LAUNCH_LOG disables the launch log" {
  export AGY_GUARD_LAUNCH_LOG=""
  run "$GUARD" models
  [ "$status" -eq 0 ]
  [ ! -e "${XDG_STATE_HOME:-$HOME/.local/state}/agy-guard/launches.log" ]
}

@test "unwritable AGY_GUARD_LAUNCH_LOG never fails the launch" {
  export AGY_GUARD_LAUNCH_LOG="/proc/agy-guard-nope/launches.log"
  run "$GUARD" models
  [ "$status" -eq 0 ]
  [[ "$output" == *"ARGS: models"* ]]
}

@test "start and trace log the executed CLI command" {
  LOG="$BATS_TEST_TMPDIR/sub.log"
  export AGY_GUARD_LAUNCH_LOG="$LOG"
  run "$GUARD" start --endpoint http://localhost:11434 --model m -p "hi there"
  [ "$status" -eq 0 ]
  grep -qF "agy --model m -p hi\\ there" "$LOG"
  TLOG="$BATS_TEST_TMPDIR/st.jsonl"
  run "$GUARD" trace --log-file "$TLOG" -- models
  [ "$status" -eq 0 ]
  grep -q "agy models" "$LOG"
  [ "$(wc -l <"$LOG")" -eq 2 ]
}

@test "launcher logs to the default state path when unset" {
  unset AGY_GUARD_LAUNCH_LOG
  run "$GUARD" models
  [ "$status" -eq 0 ]
  grep -q "agy models" "$HOME/.local/state/agy-guard/launches.log"
}

@test "start never logs the --api-key value" {
  LOG="$BATS_TEST_TMPDIR/key.log"
  export AGY_GUARD_LAUNCH_LOG="$LOG"
  run "$GUARD" start --endpoint http://localhost:11434 --model m --api-key "super-secret-key"
  [ "$status" -eq 0 ]
  grep -q "agy --model m" "$LOG"
  ! grep -q "super-secret-key" "$LOG"
}

@test "refused launches leave no log line" {
  LOG="$BATS_TEST_TMPDIR/refused.log"
  export AGY_GUARD_LAUNCH_LOG="$LOG"
  ANTIGRAVITY_PROXY="http://127.0.0.1:9" run "$GUARD" models
  [ "$status" -eq 3 ]
  [ ! -e "$LOG" ]
}

@test "XDG_STATE_HOME overrides the default log location" {
  unset AGY_GUARD_LAUNCH_LOG
  export XDG_STATE_HOME="$BATS_TEST_TMPDIR/xdg"
  run "$GUARD" models
  [ "$status" -eq 0 ]
  grep -q "agy models" "$XDG_STATE_HOME/agy-guard/launches.log"
}

@test "launch log rotates at the size cap, keeping one backup" {
  LOG="$BATS_TEST_TMPDIR/rot.log"
  export AGY_GUARD_LAUNCH_LOG="$LOG" AGY_GUARD_LAUNCH_LOG_MAX_BYTES=50
  run "$GUARD" models --effort high
  [ "$status" -eq 0 ]
  run "$GUARD" models --effort high
  [ "$status" -eq 0 ]
  run "$GUARD" models --effort high
  [ "$status" -eq 0 ]
  [ -f "$LOG" ] && [ -f "$LOG.1" ]
  grep -q "agy models --effort high" "$LOG"
  grep -q "agy models --effort high" "$LOG.1"
  stat -c '%a' "$LOG" | grep -qx '600'
}

@test "AGY_GUARD_LAUNCH_LOG_MAX_BYTES=0 disables rotation" {
  LOG="$BATS_TEST_TMPDIR/norot.log"
  export AGY_GUARD_LAUNCH_LOG="$LOG" AGY_GUARD_LAUNCH_LOG_MAX_BYTES=0
  run "$GUARD" models
  [ "$status" -eq 0 ]
  run "$GUARD" models
  [ "$status" -eq 0 ]
  [ -f "$LOG" ] && [ ! -e "$LOG.1" ]
  [ "$(wc -l <"$LOG")" -eq 2 ]
}

@test "garbage AGY_GUARD_LAUNCH_LOG_MAX_BYTES falls back to the default" {
  LOG="$BATS_TEST_TMPDIR/garbage.log"
  export AGY_GUARD_LAUNCH_LOG="$LOG" AGY_GUARD_LAUNCH_LOG_MAX_BYTES="huge"
  run "$GUARD" models
  [ "$status" -eq 0 ]
  [ -f "$LOG" ] && [ ! -e "$LOG.1" ]
}

@test "launcher chains the CLI through the domain logger by default" {
  run "$GUARD" anything
  [ "$status" -eq 0 ]
  [[ "$output" == *"HTTP_PROXY=http://127.0.0.1:"* ]]
  [[ "$output" != *"HTTP_PROXY=http://127.0.0.1:$PROXY_PORT"* ]]
  [[ "$output" == *"HTTPS_PROXY=http://127.0.0.1:"* ]]
  [[ "$output" == *"ALL_PROXY=http://127.0.0.1:"* ]]
  [[ "$output" == *"NO_PROXY=localhost,127.0.0.1,::1"* ]]
  grep -q 'plain.example.invalid' "$HOME/.local/state/agy-guard/domains.log"
}

@test "AGY_GUARD_TRACE=0 bypasses the logger but keeps the proxy gate" {
  AGY_GUARD_TRACE=0 run "$GUARD" anything
  [ "$status" -eq 0 ]
  [[ "$output" == *"HTTP_PROXY=http://127.0.0.1:$PROXY_PORT"* ]]
  [[ "$output" == *"HTTPS_PROXY=http://127.0.0.1:$PROXY_PORT"* ]]
  [[ "$output" == *"ALL_PROXY=http://127.0.0.1:$PROXY_PORT"* ]]
  [ ! -e "$HOME/.local/state/agy-guard/domains.log" ]
  ANTIGRAVITY_PROXY="http://127.0.0.1:9" AGY_GUARD_TRACE=0 run "$GUARD" models
  [ "$status" -eq 3 ]
}

@test "empty AGY_GUARD_DOMAINS_LOG disables the logger" {
  AGY_GUARD_DOMAINS_LOG="" run "$GUARD" anything
  [ "$status" -eq 0 ]
  [[ "$output" == *"HTTP_PROXY=http://127.0.0.1:$PROXY_PORT"* ]]
}

@test "logger failure warns and continues direct through the proxy" {
  mkdir -p "$BATS_TEST_TMPDIR/nopy"
  printf '#!/usr/bin/env bash\nexit 1\n' >"$BATS_TEST_TMPDIR/nopy/python3"
  chmod +x "$BATS_TEST_TMPDIR/nopy/python3"
  PATH="$BATS_TEST_TMPDIR/nopy:$PATH" run "$GUARD" anything
  [ "$status" -eq 0 ]
  [[ "$output" == *"continuing without per-domain logging"* ]]
  [[ "$output" == *"HTTP_PROXY=http://127.0.0.1:$PROXY_PORT"* ]]
  [[ "$output" == *"ARGS: anything"* ]]
}

@test "domains log rotates at the size cap, keeping one backup" {
  DLOG="$BATS_TEST_TMPDIR/domains.log"
  export AGY_GUARD_DOMAINS_LOG="$DLOG" AGY_GUARD_DOMAINS_LOG_MAX_BYTES=10
  run "$GUARD" models
  [ "$status" -eq 0 ]
  [ -f "$DLOG" ]
  run "$GUARD" models
  [ "$status" -eq 0 ]
  [ -f "$DLOG" ] && [ -f "$DLOG.1" ]
  stat -c '%a' "$DLOG" | grep -qx '600'
}

@test "AGY_GUARD_DOMAINS_LOG_MAX_BYTES=0 disables rotation" {
  DLOG="$BATS_TEST_TMPDIR/nodomrot.log"
  export AGY_GUARD_DOMAINS_LOG="$DLOG" AGY_GUARD_DOMAINS_LOG_MAX_BYTES=0
  run "$GUARD" models
  [ "$status" -eq 0 ]
  run "$GUARD" models
  [ "$status" -eq 0 ]
  [ -f "$DLOG" ] && [ ! -e "$DLOG.1" ]
}

@test "garbage AGY_GUARD_DOMAINS_LOG_MAX_BYTES falls back to the default" {
  DLOG="$BATS_TEST_TMPDIR/domgarbage.log"
  export AGY_GUARD_DOMAINS_LOG="$DLOG" AGY_GUARD_DOMAINS_LOG_MAX_BYTES="huge"
  run "$GUARD" models
  [ "$status" -eq 0 ]
  [ -f "$DLOG" ] && [ ! -e "$DLOG.1" ]
  grep -q 'plain.example.invalid' "$DLOG"
}

have_pty_script() {
  command -v script >/dev/null 2>&1 || return 1
  script -qec true /dev/null >/dev/null 2>&1 || return 1
  return 0
}

@test "TTY run chains the logger, keeps stdio a TTY, and exits 0" {
  have_pty_script || skip "no util-linux script(1)"
  DLOG="$BATS_TEST_TMPDIR/tty-domains.log"
  export AGY_GUARD_DOMAINS_LOG="$DLOG"
  OUT="$BATS_TEST_TMPDIR/tty.out"
  script -qec "$GUARD tty-probe" /dev/null >"$OUT" 2>&1
  [ "$?" -eq 0 ]
  grep -q 'ARGS: tty-probe' "$OUT"
  grep -q 'STDIN_IS_TTY=1' "$OUT"
  grep -q 'STDOUT_IS_TTY=1' "$OUT"
  grep -q 'plain.example.invalid' "$DLOG"
}

@test "TTY run with TRACE=0 reaches the upstream proxy directly" {
  have_pty_script || skip "no util-linux script(1)"
  OUT="$BATS_TEST_TMPDIR/tty-direct.out"
  AGY_GUARD_TRACE=0 script -qec "$GUARD tty-direct" /dev/null >"$OUT" 2>&1
  [ "$?" -eq 0 ]
  grep -q "HTTP_PROXY=http://127.0.0.1:$PROXY_PORT" "$OUT"
  grep -q 'STDOUT_IS_TTY=1' "$OUT"
}

@test "TTY run propagates a nonzero CLI exit status" {
  have_pty_script || skip "no util-linux script(1)"
  run script -qec "$GUARD --stub-exit 7" /dev/null
  [ "$status" -eq 7 ]
}

# ---------------------------------------------------------------- fail closed
@test "dead proxy port is refused with exit 3" {
  ANTIGRAVITY_PROXY="http://127.0.0.1:9" run "$GUARD" models
  [ "$status" -eq 3 ]
  [[ "$output" == *"is not reachable"* ]]
  [[ "$output" == *"refusing to run the Antigravity CLI without a working proxy"* ]]
}

@test "non-http proxy scheme is a usage error (exit 2)" {
  ANTIGRAVITY_PROXY="socks5://127.0.0.1:1080" run "$GUARD" models
  [ "$status" -eq 2 ]
  [[ "$output" == *"must be an http(s) proxy URL"* ]]
}

@test "missing CLI binary is a runtime error (exit 1)" {
  ANTIGRAVITY_CLI_BIN="$BATS_TEST_TMPDIR/nope" run "$GUARD" models
  [ "$status" -eq 1 ]
  [[ "$output" == *"CLI binary not found"* ]]
}

@test "open proxy port with no Google egress is refused (exit 3)" {
  # point at the stub proxy but ask for a scheme it cannot serve: CONNECT
  AGY_GUARD_PROBE_URL="https://probe.invalid/generate_204" run "$GUARD" models
  [ "$status" -eq 3 ]
  [[ "$output" == *"cannot reach Google"* ]]
}

# ---------------------------------------------------------------- verify
@test "verify reports OK after restore" {
  run "$GUARD" restore
  [ "$status" -eq 0 ]
  [ -x "$HOME/.local/bin/agy" ]
  run "$GUARD" verify
  [ "$status" -eq 0 ]
  [[ "$output" == *"launcher logic matches this copy"* ]]
  [[ "$output" == *"agy-guard: OK"* ]]
}

@test "verify detects a launcher replaced by a raw ELF binary" {
  "$GUARD" restore >/dev/null
  printf '\177ELF\002\001\001fake' >"$HOME/.local/bin/agy"
  chmod 755 "$HOME/.local/bin/agy"
  run "$GUARD" verify
  [ "$status" -eq 1 ]
  [[ "$output" == *"REPLACED BY A RAW ELF BINARY"* ]]
}

@test "verify detects a missing launcher" {
  run "$GUARD" verify
  [ "$status" -eq 1 ]
  [[ "$output" == *"MISSING — run: agy-guard restore"* ]]
}

@test "verify detects installer PATH lines in shell profiles" {
  "$GUARD" restore >/dev/null
  echo 'export PATH="$HOME/.local/share/antigravity-cli:$PATH"' >>"$HOME/.bashrc"
  run "$GUARD" verify
  [ "$status" -eq 1 ]
  [[ "$output" == *"PATH prepends that would shadow the launcher"* ]]
  [[ "$output" == *".bashrc"* ]]
}

@test "doctor is an alias of verify" {
  "$GUARD" restore >/dev/null
  run "$GUARD" doctor
  [ "$status" -eq 0 ]
  [[ "$output" == *"agy-guard: OK"* ]]
}

@test "--quiet keeps stdout empty and still returns the verdict" {
  run "$GUARD" verify --quiet
  [ "$status" -eq 1 ]
  [ -z "$output" ]
}

@test "verify --json emits a cli-hub doctor envelope" {
  "$GUARD" restore >/dev/null
  run "$GUARD" verify --json
  [ "$status" -eq 0 ]
  [ "$(echo "$output" | jq -r .status)" = "ok" ]
  [ "$(echo "$output" | jq -r .checks.launcher)" = "ok" ]

  printf '\177ELF\002\001\001fake' >"$HOME/.local/bin/agy"
  run "$GUARD" doctor --json
  [ "$status" -eq 1 ]
  [ "$(echo "$output" | jq -r .status)" = "stale" ]
  [ "$(echo "$output" | jq -r .checks.launcher)" = "replaced-by-binary" ]

  rm -f "$HOME/.local/bin/agy"
  run "$GUARD" verify -o json
  [ "$status" -eq 1 ]
  [ "$(echo "$output" | jq -r .status)" = "missing" ]
}

# ---------------------------------------------------------------- trace
@test "trace records the domains the CLI dials and writes a JSON summary" {
  LOG="$BATS_TEST_TMPDIR/trace.jsonl"
  run "$GUARD" trace --log-file "$LOG"
  [ "$status" -eq 0 ]
  [ -f "$LOG" ]
  grep -q 'accounts.example.invalid' "$LOG"
  grep -q 'plain.example.invalid' "$LOG"
  SUM="${LOG%.jsonl}.summary.json"
  [ -f "$SUM" ]
  [ "$(jq -r '.domains | length' "$SUM")" = "2" ]
  [ "$(jq -r '.upstream_proxy' "$SUM")" = "http://127.0.0.1:$PROXY_PORT" ]
  [ "$(jq -r '.domains[0].kind' "$SUM")" = "connect" ]
}

@test "trace points the CLI at the logging proxy, never directly at the tunnel" {
  LOG="$BATS_TEST_TMPDIR/env.jsonl"
  run "$GUARD" trace --log-file "$LOG"
  [ "$status" -eq 0 ]
  [[ "$output" == *"HTTP_PROXY=http://127.0.0.1:"* ]]
  [[ "$output" != *"HTTP_PROXY=http://127.0.0.1:$PROXY_PORT"* ]]
}

@test "trace passes CLI arguments after -- through" {
  LOG="$BATS_TEST_TMPDIR/args.jsonl"
  run "$GUARD" trace --log-file "$LOG" -- models --effort high
  [ "$status" -eq 0 ]
  [[ "$output" == *"ARGS: models --effort high"* ]]
}

@test "trace --json appends the summary JSON and refuses a dead upstream" {
  LOG="$BATS_TEST_TMPDIR/json.jsonl"
  run "$GUARD" trace --log-file "$LOG" --json
  [ "$status" -eq 0 ]
  # CLI output comes first; the summary object follows on stdout
  [[ "$output" == *'"tool": "agy-guard trace"'* ]]
  [ "$(jq -r '.domains | length' "${LOG%.jsonl}.summary.json")" = "2" ]

  ANTIGRAVITY_PROXY="http://127.0.0.1:9" run "$GUARD" trace --log-file "$BATS_TEST_TMPDIR/dead.jsonl"
  [ "$status" -eq 3 ]
  [[ "$output" == *"is not reachable"* ]]
}

# ---------------------------------------------------------------- restore
@test "restore strips installer PATH lines and is idempotent" {
  echo 'export PATH="/home/bs/.local/share/antigravity-cli:$PATH"' >>"$HOME/.bashrc"
  run "$GUARD" restore
  [ "$status" -eq 0 ]
  [[ "$output" == *"stripped 1 PATH line(s)"* ]]
  ! grep -q 'antigravity-cli:$PATH' "$HOME/.bashrc"
  run "$GUARD" restore
  [ "$status" -eq 0 ]
  [[ "$output" == *"already identical to this copy"* ]]
}

@test "restore --dry-run changes nothing" {
  run "$GUARD" restore --dry-run
  [ "$status" -eq 0 ]
  [[ "$output" == *"would write"* ]]
  [ ! -e "$HOME/.local/bin/agy" ]
}

# ---------------------------------------------------------------- start
@test "start forwards --model and strips /v1 from the gateway URL" {
  run "$GUARD" start --endpoint http://localhost:11434/v1 --model llama3.1
  [ "$status" -eq 0 ]
  [[ "$output" == *"ARGS: --model llama3.1"* ]]
  [[ "$output" == *"GATEWAY_URL=http://localhost:11434"* ]]
  [[ "$output" == *"GATEWAY_WIRE=openai"* ]]
  [[ "$output" == *"GATEWAY_MODELS=llama3.1"* ]]
}

@test "start passes a root endpoint verbatim and proxies the session" {
  run "$GUARD" start --endpoint http://localhost:7698/ --model m -p "hi"
  [ "$status" -eq 0 ]
  [[ "$output" == *"GATEWAY_URL=http://localhost:7698"* ]]
  [[ "$output" == *"ARGS: --model m -p hi"* ]]
  [[ "$output" == *"HTTP_PROXY=http://127.0.0.1:"* ]]
  [[ "$output" != *"HTTP_PROXY=http://127.0.0.1:$PROXY_PORT"* ]]
  grep -q 'plain.example.invalid' "$HOME/.local/state/agy-guard/domains.log"
}

@test "start honors AGY_GUARD_TRACE=0" {
  AGY_GUARD_TRACE=0 run "$GUARD" start --endpoint http://localhost:7698/ --model m
  [ "$status" -eq 0 ]
  [[ "$output" == *"HTTP_PROXY=http://127.0.0.1:$PROXY_PORT"* ]]
}

@test "start uses keyless env by default and honors --api-key and env inheritance" {
  local dummy_key="test-placeholder-val"
  local override_key="test-override-val"
  unset AGY_LLM_GATEWAY_API_KEY
  run "$GUARD" start --endpoint http://localhost:11434 --model m
  [ "$status" -eq 0 ]
  printf '%s\n' "$output" | grep -qx 'GATEWAY_KEY='

  AGY_LLM_GATEWAY_API_KEY="$dummy_key" run "$GUARD" start --endpoint http://localhost:11434 --model m
  [ "$status" -eq 0 ]
  printf '%s\n' "$output" | grep -qx "GATEWAY_KEY=$dummy_key"

  AGY_LLM_GATEWAY_API_KEY="$dummy_key" run "$GUARD" start --endpoint http://localhost:11434 --model m --api-key "$override_key"
  [ "$status" -eq 0 ]
  printf '%s\n' "$output" | grep -qx "GATEWAY_KEY=$override_key"
}

@test "start --defaults uses the bundled endpoint and model" {
  run "$GUARD" start --defaults
  [ "$status" -eq 0 ]
  [[ "$output" == *"GATEWAY_URL=http://localhost:7698"* ]]
  [[ "$output" == *"cline-pass/cline-pass/muse-spark-1.3-contributor"* ]]
  [[ "$output" == *"ARGS: --model cline-pass/cline-pass/muse-spark-1.3-contributor"* ]]
}

@test "start missing or invalid args are usage errors" {
  run "$GUARD" start --model m
  [ "$status" -eq 2 ]
  [[ "$output" == *"--endpoint"* ]]
  run "$GUARD" start --endpoint http://x
  [ "$status" -eq 2 ]
  [[ "$output" == *"--model"* ]]
  run "$GUARD" start --endpoint socks5://x --model m
  [ "$status" -eq 2 ]
  [[ "$output" == *"must be an http(s) URL"* ]]
  run "$GUARD" start --endpoint http:// --model m
  [ "$status" -eq 2 ]
  [[ "$output" == *"must be an http(s) URL"* ]]
  run "$GUARD" start --endpoint http:///v1 --model m
  [ "$status" -eq 2 ]
  [[ "$output" == *"must be an http(s) URL"* ]]
  run "$GUARD" start --endpoint http://localhost:7698///v1/// --model m
  [ "$status" -eq 0 ]
  [[ "$output" == *"GATEWAY_URL=http://localhost:7698"* ]]
  run "$GUARD" start --bogus --model m --endpoint http://x
  [ "$status" -eq 0 ]
  [[ "$output" == *"ARGS: --model m --bogus"* ]]
  run "$GUARD" start --defaults --endpoint http://x --model m
  [ "$status" -eq 2 ]
  [[ "$output" == *"conflicts with"* ]]
}

@test "start refuses a dead proxy and refuses modelProvider settings" {
  ANTIGRAVITY_PROXY="http://127.0.0.1:9" run "$GUARD" start --endpoint http://x --model m
  [ "$status" -eq 3 ]
  [[ "$output" == *"is not reachable"* ]]
  mkdir -p "$HOME/.gemini/antigravity-cli"
  printf '{"modelProvider":null,"model":"x"}\n' >"$HOME/.gemini/antigravity-cli/settings.json"
  run "$GUARD" start --endpoint http://x --model m
  [ "$status" -eq 0 ]
  printf '{"modelProvider":"gemini","model":"x"}\n' >"$HOME/.gemini/antigravity-cli/settings.json"
  run "$GUARD" start --endpoint http://x --model m
  [ "$status" -eq 2 ]
  [[ "$output" == *"modelProvider"* ]]
}

@test "start keeps stdout pure and forwards --output json immediately after start" {
  local stdout_file="$BATS_TEST_TMPDIR/start.stdout"
  local stderr_file="$BATS_TEST_TMPDIR/start.stderr"
  "$GUARD" start --output json --endpoint http://x/v1 --model m >"$stdout_file" 2>"$stderr_file"
  ! grep -q 'agy-guard: starting' "$stdout_file"
  grep -q 'agy-guard: starting' "$stderr_file"
  grep -qx 'ARGS: --model m --output json' "$stdout_file"
}

@test "start passes extra CLI args through and -- start reaches the CLI" {
  run "$GUARD" start --endpoint http://x/v1 --model m -- -p "hello"
  [ "$status" -eq 0 ]
  [[ "$output" == *"ARGS: --model m -p hello"* ]]
  run "$GUARD" -- start --endpoint http://x --model m
  [ "$status" -eq 0 ]
  [[ "$output" == *"ARGS: start --endpoint http://x --model m"* ]]
}

# ---------------------------------------------------------------- install.sh
@test "install.sh --dry-run creates nothing, real install is usable and idempotent" {
  export AGY_GUARD_INSTALL_DIR="$BATS_TEST_TMPDIR/bin"
  run "$SRC_DIR/install.sh" --dry-run
  [ "$status" -eq 0 ]
  [[ "$output" == *"would:"* ]]
  [ ! -e "$AGY_GUARD_INSTALL_DIR/agy-guard" ]

  run "$SRC_DIR/install.sh" --yes
  [ "$status" -eq 0 ]
  [ -x "$AGY_GUARD_INSTALL_DIR/agy-guard" ]

  run "$AGY_GUARD_INSTALL_DIR/agy-guard" --guard-version
  [ "$output" = "$("$GUARD" --guard-version)" ]

  run "$SRC_DIR/install.sh" --yes
  [ "$status" -eq 0 ]
}

@test "install.sh --link symlinks and uninstall removes only our install" {
  export AGY_GUARD_INSTALL_DIR="$BATS_TEST_TMPDIR/bin2"
  run "$SRC_DIR/install.sh" --link --yes
  [ "$status" -eq 0 ]
  [ -L "$AGY_GUARD_INSTALL_DIR/agy-guard" ]

  run "$SRC_DIR/install.sh" uninstall
  [ "$status" -eq 0 ]
  [ ! -e "$AGY_GUARD_INSTALL_DIR/agy-guard" ]

  # a foreign file must not be removed
  mkdir -p "$AGY_GUARD_INSTALL_DIR"
  printf '#!/bin/sh\necho foreign\n' >"$AGY_GUARD_INSTALL_DIR/agy-guard"
  run "$SRC_DIR/install.sh" uninstall
  [ "$status" -eq 1 ]
  [ -f "$AGY_GUARD_INSTALL_DIR/agy-guard" ]
}
