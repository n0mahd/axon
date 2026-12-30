#!/usr/bin/env bash
set -euo pipefail

# verify-axon.sh — Isolated end-to-end verification harness for axon + axond.
#
# Subcommands:
#   launch [--run-id <id>] [--rebuild]
#   doctor [--run-id <id>]
#   cli [--run-id <id>] [--label <name>] -- <axon args...>
#   capture-cdp-shot [--run-id <id>] <out.png>
#   cleanup [--run-id <id>]

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
DEFAULT_REPO_ROOT="$(cd "$SCRIPT_DIR/../../../.." && pwd)"
REPO_ROOT="${AXON_REPO_ROOT:-$DEFAULT_REPO_ROOT}"
CACHE_BASE="${AXON_VERIFY_CACHE_DIR:-$HOME/.cache/axon-verify}"
CHROMIUM_BIN="${AXON_VERIFY_CHROMIUM:-/usr/bin/chromium}"

export PATH="$HOME/.blood/bin:$PATH"
export BROWSER=false

die() {
  echo "verify-axon: ERROR: $*" >&2
  exit 1
}

free_port() {
  python3 -c 'import socket; s=socket.socket(); s.bind(("127.0.0.1", 0)); print(s.getsockname()[1]); s.close()'
}

resolve_run_id() {
  local explicit="${1:-}"
  if [[ -n "$explicit" ]]; then
    echo "$explicit"
    return
  fi
  if [[ -n "${AXON_VERIFY_RUN_ID:-}" ]]; then
    echo "$AXON_VERIFY_RUN_ID"
    return
  fi
  if [[ -f "$CACHE_BASE/LATEST_RUN_ID" ]]; then
    cat "$CACHE_BASE/LATEST_RUN_ID"
    return
  fi
  die "no run ID provided (pass --run-id <id>, set AXON_VERIFY_RUN_ID, or run launch first)"
}

load_state() {
  local run_id="$1"
  local state_file="$CACHE_BASE/$run_id/state.env"
  [[ -f "$state_file" ]] || die "state file not found: $state_file"
  # shellcheck disable=SC1090
  source "$state_file"
}

is_pid_alive() {
  local pid="${1:-}"
  [[ -n "$pid" && "$pid" =~ ^[0-9]+$ ]] && kill -0 "$pid" 2>/dev/null
}

kill_exact_pid() {
  local pid="${1:-}"
  local label="${2:-proc}"
  if ! is_pid_alive "$pid"; then
    return 0
  fi
  # Each spawned daemon/browser runs in its own setsid process group (PGID == PID).
  kill -TERM -- "-$pid" 2>/dev/null || kill -TERM "$pid" 2>/dev/null || true
  for _ in $(seq 1 30); do
    if ! is_pid_alive "$pid"; then
      return 0
    fi
    sleep 0.1
  done
  kill -KILL -- "-$pid" 2>/dev/null || kill -KILL "$pid" 2>/dev/null || true
  sleep 0.1
  if is_pid_alive "$pid"; then
    echo "verify-axon: WARN: $label (PID $pid) still alive after SIGKILL" >&2
  fi
}

needs_build() {
  local axon_bin="$REPO_ROOT/dist/axon"
  local axond_bin="$REPO_ROOT/dist/axond"
  [[ ! -x "$axon_bin" || ! -x "$axond_bin" ]] && return 0
  if find "$REPO_ROOT/pkg" "$REPO_ROOT/apps" -name '*.blood' -newer "$axon_bin" -print -quit 2>/dev/null | grep -q .; then
    return 0
  fi
  if find "$REPO_ROOT/pkg" "$REPO_ROOT/apps" -name '*.blood' -newer "$axond_bin" -print -quit 2>/dev/null | grep -q .; then
    return 0
  fi
  return 1
}

build_binaries() {
  local force="${1:-0}"
  if [[ "$force" == "1" ]] || needs_build; then
    echo "verify-axon: building dist/axon and dist/axond in $REPO_ROOT ..."
    (
      cd "$REPO_ROOT"
      mkdir -p dist
      blood load . >/dev/null
      blood build axon.cli.main -o dist/axon
      blood build axon.daemon.main -o dist/axond
    )
  fi
  [[ -x "$REPO_ROOT/dist/axon" ]] || die "missing compiled binary: $REPO_ROOT/dist/axon"
  [[ -x "$REPO_ROOT/dist/axond" ]] || die "missing compiled binary: $REPO_ROOT/dist/axond"
}

cmd_launch() {
  local run_id=""
  local force_rebuild="0"
  while [[ $# -gt 0 ]]; do
    case "$1" in
      --run-id) run_id="$2"; shift 2 ;;
      --rebuild) force_rebuild="1"; shift ;;
      *) die "launch: unknown argument: $1" ;;
    esac
  done

  [[ -x "$CHROMIUM_BIN" ]] || die "chromium binary not found or not executable at $CHROMIUM_BIN"
  build_binaries "$force_rebuild"

  if [[ -z "$run_id" ]]; then
    run_id="$(date -u +%Y%m%dT%H%M%SZ)-$$-$RANDOM"
  fi

  local run_dir="$CACHE_BASE/$run_id"
  local evidence_dir="$run_dir/evidence"
  local logs_dir="$run_dir/logs"
  local pids_dir="$run_dir/pids"
  local profile_dir="$run_dir/chrome-profile"
  local sock_path="$run_dir/axon.sock"

  mkdir -p "$evidence_dir" "$logs_dir" "$pids_dir" "$profile_dir"

  local fixture_port cdp_port
  fixture_port="$(free_port)"
  cdp_port="$(free_port)"
  while [[ "$cdp_port" == "$fixture_port" ]]; do
    cdp_port="$(free_port)"
  done

  local fixture_url="http://127.0.0.1:${fixture_port}/"
  local fixture_pid="" chromium_pid="" axond_pid=""

  rollback_launch() {
    echo "verify-axon: launch failed; rolling back started processes..." >&2
    kill_exact_pid "$axond_pid" "axond"
    kill_exact_pid "$chromium_pid" "chromium"
    kill_exact_pid "$fixture_pid" "fixture"
    rm -rf "$profile_dir" "$sock_path"
  }
  trap rollback_launch ERR

  # 1. Start isolated HTTP fixture server
  setsid python3 "$SCRIPT_DIR/fixture-server.py" --port "$fixture_port" \
    </dev/null >"$logs_dir/fixture.log" 2>&1 &
  fixture_pid="$!"
  echo "$fixture_pid" >"$pids_dir/fixture.pid"

  local fixture_ready="0"
  for _ in $(seq 1 50); do
    if curl -fsS "http://127.0.0.1:${fixture_port}/health" >/dev/null 2>&1; then
      fixture_ready="1"
      break
    fi
    sleep 0.1
  done
  [[ "$fixture_ready" == "1" ]] || die "fixture server failed to become ready (see $logs_dir/fixture.log)"

  # 2. Start isolated headless Chromium on ephemeral CDP port
  setsid "$CHROMIUM_BIN" \
    --headless=new \
    --no-sandbox \
    --disable-gpu \
    --disable-dev-shm-usage \
    --no-first-run \
    --no-default-browser-check \
    --window-size=1280,800 \
    --remote-debugging-address=127.0.0.1 \
    --remote-debugging-port="$cdp_port" \
    --user-data-dir="$profile_dir" \
    "$fixture_url" \
    </dev/null >"$logs_dir/chromium.log" 2>&1 &
  chromium_pid="$!"
  echo "$chromium_pid" >"$pids_dir/chromium.pid"

  local cdp_ready="0"
  for _ in $(seq 1 100); do
    if curl -fsS "http://127.0.0.1:${cdp_port}/json/list" 2>/dev/null | grep -q "127.0.0.1:${fixture_port}"; then
      cdp_ready="1"
      break
    fi
    sleep 0.1
  done
  [[ "$cdp_ready" == "1" ]] || die "headless Chromium CDP failed to expose fixture page (see $logs_dir/chromium.log)"

  # 3. Start compiled axond bound to isolated 0600 Unix socket
  setsid "$REPO_ROOT/dist/axond" \
    --sock "$sock_path" \
    --cdp-port "$cdp_port" \
    </dev/null >"$logs_dir/axond.log" 2>&1 &
  axond_pid="$!"
  echo "$axond_pid" >"$pids_dir/axond.pid"

  local daemon_ready="0"
  for _ in $(seq 1 50); do
    if [[ -S "$sock_path" ]] && "$REPO_ROOT/dist/axon" --sock "$sock_path" ping >/dev/null 2>&1; then
      daemon_ready="1"
      break
    fi
    sleep 0.1
  done
  [[ "$daemon_ready" == "1" ]] || die "axond failed to respond to axon ping (see $logs_dir/axond.log)"

  local sock_mode
  sock_mode="$(stat -c '%a' "$sock_path")"
  [[ "$sock_mode" == "600" ]] || die "axond socket mode is $sock_mode, expected 600 ($sock_path)"

  trap - ERR

  cat >"$run_dir/state.env" <<EOF
RUN_ID="$run_id"
REPO_ROOT="$REPO_ROOT"
RUN_DIR="$run_dir"
EVIDENCE_DIR="$evidence_dir"
LOGS_DIR="$logs_dir"
PIDS_DIR="$pids_dir"
PROFILE_DIR="$profile_dir"
AXON_SOCK="$sock_path"
FIXTURE_PORT="$fixture_port"
FIXTURE_URL="$fixture_url"
CDP_PORT="$cdp_port"
FIXTURE_PID="$fixture_pid"
CHROMIUM_PID="$chromium_pid"
AXOND_PID="$axond_pid"
AXON_BIN="$REPO_ROOT/dist/axon"
AXOND_BIN="$REPO_ROOT/dist/axond"
CLEANED_UP="0"
EOF
  printf '%s\n' "$run_id" >"$CACHE_BASE/LATEST_RUN_ID"

  cat <<EOF
READY verify-axon
RUN_ID=$run_id
EVIDENCE_DIR=$evidence_dir
AXON_SOCK=$sock_path (mode $sock_mode)
CDP_PORT=$cdp_port
FIXTURE_URL=$fixture_url
PIDS=fixture:$fixture_pid chromium:$chromium_pid axond:$axond_pid
EOF
}

cmd_doctor() {
  local run_id_arg=""
  while [[ $# -gt 0 ]]; do
    case "$1" in
      --run-id) run_id_arg="$2"; shift 2 ;;
      *) die "doctor: unknown argument: $1" ;;
    esac
  done

  local run_id
  run_id="$(resolve_run_id "$run_id_arg")"
  load_state "$run_id"

  local ok=0
  check_item() {
    local name="$1"
    shift
    if "$@"; then
      echo "PASS  $name"
    else
      echo "FAIL  $name"
      ok=1
    fi
  }

  check_item "fixture PID ($FIXTURE_PID) alive" is_pid_alive "$FIXTURE_PID"
  check_item "chromium PID ($CHROMIUM_PID) alive" is_pid_alive "$CHROMIUM_PID"
  check_item "axond PID ($AXOND_PID) alive" is_pid_alive "$AXOND_PID"
  check_item "socket exists ($AXON_SOCK)" test -S "$AXON_SOCK"
  check_item "socket mode is 600" bash -c "[[ \"\$(stat -c '%a' '$AXON_SOCK')\" == '600' ]]"
  check_item "fixture HTTP /health 200" bash -c "curl -fsS 'http://127.0.0.1:${FIXTURE_PORT}/health' >/dev/null"
  check_item "CDP /json/list exposes fixture" bash -c "curl -fsS 'http://127.0.0.1:${CDP_PORT}/json/list' | grep -q '127.0.0.1:${FIXTURE_PORT}'"

  local ping_out=""
  if ping_out="$("$AXON_BIN" --sock "$AXON_SOCK" ping 2>&1)" && [[ "$ping_out" == *"cdp=127.0.0.1:${CDP_PORT}"* ]]; then
    echo "PASS  axon ping ($ping_out)"
  else
    echo "FAIL  axon ping ($ping_out)"
    ok=1
  fi

  echo "INFO  run_id=$RUN_ID evidence=$EVIDENCE_DIR"
  return "$ok"
}

cmd_cli() {
  local run_id_arg=""
  local label=""
  local timeout_sec="15"
  while [[ $# -gt 0 ]]; do
    case "$1" in
      --run-id) run_id_arg="$2"; shift 2 ;;
      --label) label="$2"; shift 2 ;;
      --timeout) timeout_sec="$2"; shift 2 ;;
      --) shift; break ;;
      *) break ;;
    esac
  done
  [[ $# -gt 0 ]] || die "cli: missing axon arguments (use: cli [--run-id ID] [--label NAME] [--timeout SEC] -- <axon args...>)"

  local run_id
  run_id="$(resolve_run_id "$run_id_arg")"
  load_state "$run_id"

  local tmp_out tmp_err rc
  tmp_out="$(mktemp "$RUN_DIR/cli-out.XXXXXX")"
  tmp_err="$(mktemp "$RUN_DIR/cli-err.XXXXXX")"
  set +e
  timeout "$timeout_sec" "$AXON_BIN" --sock "$AXON_SOCK" "$@" >"$tmp_out" 2>"$tmp_err"
  rc=$?
  set -e
  if [[ "$rc" -eq 124 ]]; then
    echo "verify-axon: command timed out after ${timeout_sec}s" >>"$tmp_err"
  fi

  local ts cmd_str
  ts="$(date -u +%Y-%m-%dT%H:%M:%SZ)"
  cmd_str="axon --sock $AXON_SOCK $(printf '%q ' "$@")"

  {
    echo "=== [$ts] ${label:-cli} ==="
    echo "\$ $cmd_str"
    echo "exit_code: $rc"
    echo "--- stdout ---"
    cat "$tmp_out"
    if [[ -s "$tmp_err" ]]; then
      echo "--- stderr ---"
      cat "$tmp_err"
    fi
    echo ""
  } >>"$EVIDENCE_DIR/transcript.log"

  if [[ -n "$label" ]]; then
    {
      echo "\$ $cmd_str"
      echo "exit_code: $rc"
      echo "--- stdout ---"
      cat "$tmp_out"
      if [[ -s "$tmp_err" ]]; then
        echo "--- stderr ---"
        cat "$tmp_err"
      fi
    } >"$EVIDENCE_DIR/${label}.txt"
  fi

  cat "$tmp_out"
  if [[ -s "$tmp_err" ]]; then
    cat "$tmp_err" >&2
  fi
  rm -f "$tmp_out" "$tmp_err"
  return "$rc"
}

cmd_capture_shot() {
  local run_id_arg=""
  while [[ $# -gt 0 ]]; do
    case "$1" in
      --run-id) run_id_arg="$2"; shift 2 ;;
      *) break ;;
    esac
  done
  [[ $# -ge 1 ]] || die "capture-cdp-shot: missing output PNG path"
  local out_arg="$1"

  local run_id
  run_id="$(resolve_run_id "$run_id_arg")"
  load_state "$run_id"

  local out_path="$out_arg"
  if [[ "$out_path" != /* ]]; then
    out_path="$EVIDENCE_DIR/$out_path"
  fi

  python3 "$SCRIPT_DIR/cdp-shot.py" \
    --cdp-port "$CDP_PORT" \
    --url-contains "127.0.0.1:${FIXTURE_PORT}" \
    --out "$out_path"
}

cmd_cleanup() {
  local run_id_arg=""
  while [[ $# -gt 0 ]]; do
    case "$1" in
      --run-id) run_id_arg="$2"; shift 2 ;;
      *) die "cleanup: unknown argument: $1" ;;
    esac
  done

  local run_id
  run_id="$(resolve_run_id "$run_id_arg")"
  load_state "$run_id"

  # Try graceful axond shutdown first (bounded timeout in case daemon is wedged)
  if is_pid_alive "$AXOND_PID" && [[ -S "$AXON_SOCK" ]]; then
    timeout 2 "$AXON_BIN" --sock "$AXON_SOCK" shutdown >/dev/null 2>&1 || true
    sleep 0.2
  fi

  # Kill ONLY exact recorded PIDs — never pkill/killall
  kill_exact_pid "$AXOND_PID" "axond"
  kill_exact_pid "$CHROMIUM_PID" "chromium"
  kill_exact_pid "$FIXTURE_PID" "fixture"

  # Remove scratch runtime state while PRESERVING evidence/ and state.env
  rm -rf "$PROFILE_DIR" "$LOGS_DIR" "$PIDS_DIR" "$AXON_SOCK"

  sed -i 's/^CLEANED_UP=.*/CLEANED_UP="1"/' "$RUN_DIR/state.env"

  echo "CLEANED verify-axon run_id=$run_id"
  echo "PRESERVED_EVIDENCE=$EVIDENCE_DIR"
  ls -la "$EVIDENCE_DIR"
}

main() {
  [[ $# -ge 1 ]] || die "usage: verify-axon.sh <launch|doctor|cli|capture-cdp-shot|cleanup> [args...]"
  local sub="$1"
  shift
  case "$sub" in
    launch) cmd_launch "$@" ;;
    doctor) cmd_doctor "$@" ;;
    cli) cmd_cli "$@" ;;
    capture-cdp-shot) cmd_capture_shot "$@" ;;
    cleanup) cmd_cleanup "$@" ;;
    *) die "unknown subcommand: $sub" ;;
  esac
}

main "$@"
