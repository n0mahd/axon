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
#   run-suite [--run-id <id>] [--rebuild]
#   run-native-suite [--run-id <id>] [--rebuild]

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

extract_ref() {
  local snap_text="$1"
  local pattern="$2"
  python3 -c '
import re, sys
text, pat = sys.argv[1], sys.argv[2]
m = re.search(pat, text)
if not m:
    sys.exit(1)
print(m.group(1))
' "$snap_text" "$pattern"
}

verify_png() {
  local path="$1"
  local min_bytes="${2:-10000}"
  python3 -c '
import pathlib, sys
p = pathlib.Path(sys.argv[1])
min_b = int(sys.argv[2])
if not p.is_file():
    sys.exit(f"missing PNG: {p}")
data = p.read_bytes()
if len(data) < min_b:
    sys.exit(f"PNG too small ({len(data)} < {min_b} bytes): {p}")
if data[:8] != b"\x89PNG\r\n\x1a\n":
    sys.exit(f"invalid PNG magic header: {p}")
print(f"PNG OK: {p} ({len(data)} bytes)")
' "$path" "$min_bytes"
}

assert_contains() {
  local haystack="$1"
  local needle="$2"
  local ctx="$3"
  if [[ "$haystack" != *"$needle"* ]]; then
    echo "verify-axon: ASSERT FAILED [$ctx]: expected substring '$needle' not found" >&2
    echo "--- actual output ---" >&2
    echo "$haystack" >&2
    return 1
  fi
}

assert_not_contains() {
  local haystack="$1"
  local needle="$2"
  local ctx="$3"
  if [[ "$haystack" == *"$needle"* ]]; then
    echo "verify-axon: ASSERT FAILED [$ctx]: unexpected substring '$needle' found" >&2
    echo "--- actual output ---" >&2
    echo "$haystack" >&2
    return 1
  fi
}

SUITE_LAUNCHED="0"
SUITE_RUN_ID=""
SUITE_AUTOSPAWN_PID=""
SUITE_AUTOSPAWN_SOCK=""
SUITE_STATUS="FAIL"

suite_cleanup() {
  local exit_rc=$?
  set +e
  if [[ -n "${SUITE_AUTOSPAWN_PID:-}" ]]; then
    kill_exact_pid "$SUITE_AUTOSPAWN_PID" "axond-autospawn"
  fi
  if [[ -n "${SUITE_AUTOSPAWN_SOCK:-}" ]]; then
    rm -f "$SUITE_AUTOSPAWN_SOCK"
  fi
  if [[ "${SUITE_LAUNCHED:-0}" == "1" && -n "${SUITE_RUN_ID:-}" ]]; then
    cmd_cleanup --run-id "$SUITE_RUN_ID"
  fi
  if [[ "${SUITE_STATUS:-FAIL}" == "PASS" && "$exit_rc" -eq 0 ]]; then
    echo "SUITE PASS run_id=${SUITE_RUN_ID:-unknown}"
  else
    echo "SUITE FAIL run_id=${SUITE_RUN_ID:-unknown} (exit=$exit_rc)" >&2
  fi
  exit "$exit_rc"
}

cmd_run_suite() {
  local run_id="${RUN_ID:-${AXON_VERIFY_RUN_ID:-}}"
  local force_rebuild="0"
  while [[ $# -gt 0 ]]; do
    case "$1" in
      --run-id) run_id="$2"; shift 2 ;;
      --rebuild) force_rebuild="1"; shift ;;
      *) die "run-suite: unknown argument: $1" ;;
    esac
  done

  if [[ -z "$run_id" ]]; then
    run_id="suite-$(date -u +%Y%m%dT%H%M%SZ)-$$-$RANDOM"
  fi

  SUITE_RUN_ID="$run_id"
  SUITE_LAUNCHED="0"
  SUITE_AUTOSPAWN_PID=""
  SUITE_AUTOSPAWN_SOCK=""
  SUITE_STATUS="FAIL"
  trap suite_cleanup EXIT

  local launch_args=(--run-id "$run_id")
  if [[ "$force_rebuild" == "1" ]]; then
    launch_args+=(--rebuild)
  fi

  echo "=== [0/5] Launch & Doctor ==="
  cmd_launch "${launch_args[@]}"
  SUITE_LAUNCHED="1"
  load_state "$run_id"
  cmd_doctor --run-id "$run_id"

  # Wait until Chromium finishes loading the fixture page and /json/list exposes its title.
  local dom_ready="0"
  for _ in $(seq 1 50); do
    local ready_state=""
    ready_state="$("$AXON_BIN" --sock "$AXON_SOCK" eval @tab:1 "document.readyState + ':' + document.title" 2>/dev/null || true)"
    if [[ "$ready_state" == "complete:Axon Verification Workbench" ]] && \
       "$AXON_BIN" --sock "$AXON_SOCK" targets 2>/dev/null | grep -q "Axon Verification Workbench"; then
      dom_ready="1"
      break
    fi
    sleep 0.1
  done
  [[ "$dom_ready" == "1" ]] || die "fixture page did not reach complete:Axon Verification Workbench"

  echo "=== [1/5] Journey 1: Targets & Snapshots ==="
  local targets_out snap_full snap_budget snap_focus_range invalid_target_out invalid_target_rc
  targets_out="$(cmd_cli --run-id "$run_id" --label j1-targets -- targets)"
  assert_contains "$targets_out" "@tab:1" "j1-targets"
  assert_contains "$targets_out" "Axon Verification Workbench" "j1-targets"
  assert_contains "$targets_out" "http://127.0.0.1:${FIXTURE_PORT}/" "j1-targets"

  snap_full="$(cmd_cli --run-id "$run_id" --label j1-snap-full -- snap @tab:1)"
  assert_contains "$snap_full" "Axon Verification Workbench" "j1-snap-full"
  assert_contains "$snap_full" "Environment Name" "j1-snap-full"
  assert_contains "$snap_full" "Access Scope" "j1-snap-full"
  assert_contains "$snap_full" "Create Token" "j1-snap-full"
  assert_contains "$snap_full" "Catalog Items" "j1-snap-full"

  snap_budget="$(cmd_cli --run-id "$run_id" --label j1-snap-budget -- snap @tab:1 --budget 300 --collapse-nav)"
  assert_contains "$snap_budget" "Primary navigation" "j1-snap-budget"
  assert_contains "$snap_budget" "5 controls" "j1-snap-budget"
  if [[ "${#snap_budget}" -ge "${#snap_full}" ]]; then
    die "j1-snap-budget (${#snap_budget} chars) was not shorter than j1-snap-full (${#snap_full} chars)"
  fi

  local catalog_list_ref
  catalog_list_ref="$(extract_ref "$snap_budget" 'list (@l[0-9]+) \([0-9]+/60 shown\)')" || die "j1: failed to extract catalog list ref"

  snap_focus_range="$(cmd_cli --run-id "$run_id" --label j1-snap-focus-range -- snap @tab:1 --focus "$catalog_list_ref" --range 1:3)"
  assert_contains "$snap_focus_range" "focus:" "j1-snap-focus-range"
  assert_contains "$snap_focus_range" "showing 1..3 of 60" "j1-snap-focus-range"
  assert_contains "$snap_focus_range" "Catalog Item 02" "j1-snap-focus-range"
  assert_contains "$snap_focus_range" "Catalog Item 03" "j1-snap-focus-range"
  assert_not_contains "$snap_focus_range" "Catalog Item 01" "j1-snap-focus-range"
  assert_not_contains "$snap_focus_range" "Catalog Item 04" "j1-snap-focus-range"

  set +e
  invalid_target_out="$(cmd_cli --run-id "$run_id" --label j1-invalid-target -- snap @tab:99 2>&1)"
  invalid_target_rc=$?
  set -e
  [[ "$invalid_target_rc" -ne 0 ]] || die "j1-invalid-target: expected non-zero exit for @tab:99"
  assert_contains "$invalid_target_out" "target_not_found" "j1-invalid-target"

  echo "=== [2/5] Journey 2: Batched Actions & Merkle Deltas ==="
  local snap_pre_batch env_input scope_select create_btn do_batch_out snap_post_batch do_guard_out
  snap_pre_batch="$(cmd_cli --run-id "$run_id" --label j2-snap-pre -- snap @tab:1 --collapse-nav)"
  env_input="$(extract_ref "$snap_pre_batch" 'input (@i[0-9]+) "Environment Name"')" || die "j2: missing env input ref"
  scope_select="$(extract_ref "$snap_pre_batch" 'select (@s[0-9]+) "Access Scope"')" || die "j2: missing scope select ref"
  create_btn="$(extract_ref "$snap_pre_batch" 'btn (@b[0-9]+) "Create Token"')" || die "j2: missing create btn ref"

  do_batch_out="$(cmd_cli --run-id "$run_id" --label j2-do-batch -- do @tab:1 "fill ${env_input} \"staging\"" "select ${scope_select} \"write\"" "click ${create_btn}")"
  assert_contains "$do_batch_out" "ok do (3/3)" "j2-do-batch"
  assert_contains "$do_batch_out" "~ " "j2-do-batch"
  assert_contains "$do_batch_out" "+ " "j2-do-batch"
  assert_contains "$do_batch_out" "Token created: staging (write, audit=off)" "j2-do-batch"
  assert_contains "$do_batch_out" "Revoke staging" "j2-do-batch"

  snap_post_batch="$(cmd_cli --run-id "$run_id" --label j2-snap-post -- snap @tab:1 --collapse-nav)"
  assert_contains "$snap_post_batch" "Token created: staging (write, audit=off)" "j2-snap-post"
  assert_contains "$snap_post_batch" "Revoke staging" "j2-snap-post"

  do_guard_out="$(cmd_cli --run-id "$run_id" --label j2-do-guard -- do @tab:1 'if @b999 click' 'scroll 200')"
  assert_contains "$do_guard_out" "ok do (2/2)" "j2-do-guard"

  echo "=== [3/5] Journey 3: Guarded Refs & Occlusion ==="
  local open_modal_btn open_modal_out snap_modal modal_ref dismiss_btn occluded_create_btn
  local occluded_out occluded_rc dismiss_out snap_recovered stale_out stale_rc unknown_out unknown_rc
  open_modal_btn="$(extract_ref "$snap_post_batch" 'btn (@b[0-9]+) "Open Modal"')" || die "j3: missing open modal ref"

  open_modal_out="$(cmd_cli --run-id "$run_id" --label j3-open-modal -- do @tab:1 "click ${open_modal_btn}")"
  assert_contains "$open_modal_out" "Blocking Confirmation Modal" "j3-open-modal"
  assert_contains "$open_modal_out" "Dismiss Modal" "j3-open-modal"

  snap_modal="$(cmd_cli --run-id "$run_id" --label j3-snap-modal -- snap @tab:1 --budget 300 --collapse-nav)"
  assert_contains "$snap_modal" "[occluded]" "j3-snap-modal"
  modal_ref="$(extract_ref "$snap_modal" 'dialog (@d[0-9]+) "Blocking Confirmation Modal"')" || die "j3: missing modal dialog ref"
  dismiss_btn="$(extract_ref "$snap_modal" 'btn (@b[0-9]+) "Dismiss Modal"')" || die "j3: missing dismiss modal ref"
  occluded_create_btn="$(extract_ref "$snap_modal" 'btn (@b[0-9]+) "Create Token"')" || die "j3: missing occluded create btn ref"

  local modal_png="$EVIDENCE_DIR/modal-occluded.png"
  cmd_cli --run-id "$run_id" --label j3-shot-modal -- shot @tab:1 --out "$modal_png" >/dev/null
  verify_png "$modal_png" 10000

  set +e
  occluded_out="$(cmd_cli --run-id "$run_id" --label j3-click-occluded -- do @tab:1 "click ${occluded_create_btn}" 2>&1)"
  occluded_rc=$?
  set -e
  [[ "$occluded_rc" -ne 0 ]] || die "j3-click-occluded: expected non-zero exit for occluded button"
  assert_contains "$occluded_out" "occluded" "j3-click-occluded"
  assert_contains "$occluded_out" "blocked by ${modal_ref}" "j3-click-occluded"

  dismiss_out="$(cmd_cli --run-id "$run_id" --label j3-dismiss-modal -- do @tab:1 "click ${dismiss_btn}")"
  assert_contains "$dismiss_out" "Modal dismissed" "j3-dismiss-modal"

  snap_recovered="$(cmd_cli --run-id "$run_id" --label j3-snap-recovered -- snap @tab:1 --collapse-nav)"
  assert_not_contains "$snap_recovered" 'btn '"${occluded_create_btn}"' "Create Token" [occluded]' "j3-snap-recovered"

  # Stale ref (dismiss button removed when modal closed) + nonexistent ref must fail fast.
  set +e
  stale_out="$(cmd_cli --run-id "$run_id" --label j3-stale-ref -- do @tab:1 "click ${dismiss_btn}" 2>&1)"
  stale_rc=$?
  set -e
  [[ "$stale_rc" -ne 0 ]] || die "j3-stale-ref: expected non-zero exit for dismissed modal ref ${dismiss_btn}"
  assert_contains "$stale_out" "unknown_ref" "j3-stale-ref"

  set +e
  unknown_out="$(cmd_cli --run-id "$run_id" --label j3-unknown-ref -- do @tab:1 'click @b9999' 2>&1)"
  unknown_rc=$?
  set -e
  [[ "$unknown_rc" -ne 0 ]] || die "j3-unknown-ref: expected non-zero exit for @b9999"
  assert_contains "$unknown_out" "unknown_ref" "j3-unknown-ref"

  echo "=== [4/5] Journey 4: Passive Telemetry & Quiescence Settle ==="
  local async_btn js_err_btn net_err_btn async_out wait_to_out wait_to_rc js_err_out net_err_out watch_out
  async_btn="$(extract_ref "$snap_recovered" 'btn (@b[0-9]+) "Trigger Async Reveal"')" || die "j4: missing async btn ref"
  js_err_btn="$(extract_ref "$snap_recovered" 'btn (@b[0-9]+) "Trigger JS Error"')" || die "j4: missing js err btn ref"
  net_err_btn="$(extract_ref "$snap_recovered" 'btn (@b[0-9]+) "Trigger Failing Request"')" || die "j4: missing net err btn ref"

  async_out="$(cmd_cli --run-id "$run_id" --label j4-async-wait -- do @tab:1 "click ${async_btn}" 'wait "Async payload ready" --timeout 3000')"
  assert_contains "$async_out" "ok do (2/2)" "j4-async-wait"
  assert_contains "$async_out" "Async payload ready" "j4-async-wait"

  set +e
  wait_to_out="$(cmd_cli --run-id "$run_id" --label j4-wait-timeout -- do @tab:1 'wait "Never appears" --timeout 200' 2>&1)"
  wait_to_rc=$?
  set -e
  [[ "$wait_to_rc" -ne 0 ]] || die "j4-wait-timeout: expected non-zero exit for unmet wait"
  assert_contains "$wait_to_out" "wait_timeout" "j4-wait-timeout"

  js_err_out="$(cmd_cli --run-id "$run_id" --label j4-js-err -- do @tab:1 "click ${js_err_btn}")"
  assert_contains "$js_err_out" "! js.exception" "j4-js-err"
  assert_contains "$js_err_out" "axon-verify-js-error" "j4-js-err"

  net_err_out="$(cmd_cli --run-id "$run_id" --label j4-net-err -- do @tab:1 "click ${net_err_btn}")"
  assert_contains "$net_err_out" "! net.http" "j4-net-err"
  assert_contains "$net_err_out" "500" "j4-net-err"
  assert_contains "$net_err_out" "/api/fail" "j4-net-err"

  watch_out="$(cmd_cli --run-id "$run_id" --label j4-watch -- watch @tab:1 --timeout 300)"
  if [[ "$watch_out" != *"= no events"* && "$watch_out" != *"! "* ]]; then
    die "j4-watch: unexpected watch output: $watch_out"
  fi

  echo "=== [5/5] Journey 5: Screenshots, Eval & Auto-Spawn ==="
  local final_png="$EVIDENCE_DIR/final-workbench.png"
  cmd_cli --run-id "$run_id" --label j5-shot-final -- shot @tab:1 --out "$final_png" >/dev/null
  verify_png "$final_png" 10000

  local eval_out
  eval_out="$(cmd_cli --run-id "$run_id" --label j5-eval-title -- eval @tab:1 "document.title")"
  assert_contains "$eval_out" "Axon Verification Workbench" "j5-eval-title"

  # Isolated auto-spawn + 0600 socket + clean shutdown check
  SUITE_AUTOSPAWN_SOCK="$RUN_DIR/autospawn.sock"
  rm -f "$SUITE_AUTOSPAWN_SOCK"
  local auto_ping_out auto_sock_mode auto_shut_out
  auto_ping_out="$(AXON_CDP_PORT="$CDP_PORT" AXON_DAEMON_BIN="$AXOND_BIN" timeout 10 "$AXON_BIN" --sock "$SUITE_AUTOSPAWN_SOCK" ping)"
  assert_contains "$auto_ping_out" "pong axond/" "j5-autospawn-ping"
  assert_contains "$auto_ping_out" "cdp=127.0.0.1:${CDP_PORT}" "j5-autospawn-ping"

  [[ -S "$SUITE_AUTOSPAWN_SOCK" ]] || die "j5-autospawn: socket not created at $SUITE_AUTOSPAWN_SOCK"
  auto_sock_mode="$(stat -c '%a' "$SUITE_AUTOSPAWN_SOCK")"
  [[ "$auto_sock_mode" == "600" ]] || die "j5-autospawn: socket mode is $auto_sock_mode, expected 600"

  SUITE_AUTOSPAWN_PID="$(pgrep -f -- "$SUITE_AUTOSPAWN_SOCK" | head -n 1 || true)"
  [[ -n "$SUITE_AUTOSPAWN_PID" ]] || die "j5-autospawn: could not locate auto-spawned axond PID for $SUITE_AUTOSPAWN_SOCK"

  auto_shut_out="$(timeout 5 "$AXON_BIN" --sock "$SUITE_AUTOSPAWN_SOCK" shutdown)"
  assert_contains "$auto_shut_out" "ok" "j5-autospawn-shutdown"

  local auto_dead="0"
  for _ in $(seq 1 30); do
    if ! is_pid_alive "$SUITE_AUTOSPAWN_PID"; then
      auto_dead="1"
      break
    fi
    sleep 0.1
  done
  [[ "$auto_dead" == "1" ]] || die "j5-autospawn: PID $SUITE_AUTOSPAWN_PID still alive after shutdown"
  local recorded_auto_pid="$SUITE_AUTOSPAWN_PID"
  SUITE_AUTOSPAWN_PID=""
  rm -f "$SUITE_AUTOSPAWN_SOCK"
  SUITE_AUTOSPAWN_SOCK=""

  {
    echo "=== [$(date -u +%Y-%m-%dT%H:%M:%SZ)] j5-autospawn ==="
    echo "ping: $auto_ping_out"
    echo "socket_mode: $auto_sock_mode"
    echo "pid: $recorded_auto_pid (cleanly exited after shutdown)"
    echo ""
  } >>"$EVIDENCE_DIR/transcript.log"

  cat >"$EVIDENCE_DIR/summary.txt" <<EOF
RUN_ID=$run_id
STATUS=PASS
JOURNEYS=5/5 PASS
  1. Targets & Snapshots: PASS (targets, snap, --budget 300 --collapse-nav, --focus $catalog_list_ref --range 1:3, @tab:99 target_not_found)
  2. Batched Actions & Merkle Deltas: PASS (fill+select+click 3/3 +/~ delta, DOM persistence, if @b999 click + scroll)
  3. Guarded Refs & Occlusion: PASS (modal open, modal-occluded.png, occluded blocked by $modal_ref, dismiss recovery, stale/unknown ref fail-fast)
  4. Passive Telemetry & Quiescence Settle: PASS (async wait 400ms, wait_timeout 200ms, ! js.exception, ! net.http 500 /api/fail, watch)
  5. Screenshots, Eval & Auto-Spawn: PASS (final-workbench.png, eval document.title, auto-spawn 0600 socket + shutdown PID $recorded_auto_pid teardown)
ARTIFACTS:
  $EVIDENCE_DIR/transcript.log
  $EVIDENCE_DIR/summary.txt
  $modal_png
  $final_png
EOF

  SUITE_STATUS="PASS"
  cat "$EVIDENCE_DIR/summary.txt"
}

NATIVE_RUN_ID=""
NATIVE_RUN_DIR=""
NATIVE_EVIDENCE_DIR=""
NATIVE_LOGS_DIR=""
NATIVE_PIDS_DIR=""
NATIVE_PROFILE_DIR=""
NATIVE_XDG_DIR=""
NATIVE_SOCK=""
NATIVE_DBUS_SOCK=""
NATIVE_AXON_BIN=""
NATIVE_AXOND_PID=""
NATIVE_CHROMIUM_PID=""
NATIVE_FIXTURE_PID=""
NATIVE_GTK_PID=""
NATIVE_BROADWAY_PID=""
NATIVE_ATSPI_PID=""
NATIVE_DBUS_PID=""
NATIVE_SUITE_STATUS="FAIL"

find_atspi_registryd() {
  local cand
  for cand in /usr/lib/at-spi2-registryd /usr/libexec/at-spi2-registryd /usr/lib/at-spi2-core/at-spi2-registryd; do
    if [[ -x "$cand" ]]; then
      echo "$cand"
      return 0
    fi
  done
  return 1
}

native_suite_cleanup() {
  local exit_rc=$?
  set +e
  if [[ -n "${NATIVE_AXOND_PID:-}" ]] && is_pid_alive "$NATIVE_AXOND_PID" && [[ -S "${NATIVE_SOCK:-}" ]]; then
    timeout 2 "$NATIVE_AXON_BIN" --sock "$NATIVE_SOCK" shutdown >/dev/null 2>&1 || true
    sleep 0.2
  fi

  kill_exact_pid "${NATIVE_AXOND_PID:-}" "axond"
  kill_exact_pid "${NATIVE_CHROMIUM_PID:-}" "chromium"
  kill_exact_pid "${NATIVE_FIXTURE_PID:-}" "fixture"
  kill_exact_pid "${NATIVE_GTK_PID:-}" "native-gtk-fixture"
  kill_exact_pid "${NATIVE_BROADWAY_PID:-}" "broadwayd"
  kill_exact_pid "${NATIVE_ATSPI_PID:-}" "at-spi2-registryd"
  kill_exact_pid "${NATIVE_DBUS_PID:-}" "dbus-daemon"

  if [[ -n "${NATIVE_RUN_DIR:-}" ]]; then
    rm -rf "${NATIVE_PROFILE_DIR:-}" "${NATIVE_LOGS_DIR:-}" "${NATIVE_PIDS_DIR:-}" \
      "${NATIVE_XDG_DIR:-}" "${NATIVE_SOCK:-}" "${NATIVE_DBUS_SOCK:-}"
    if [[ -f "$NATIVE_RUN_DIR/state.env" ]]; then
      sed -i 's/^CLEANED_UP=.*/CLEANED_UP="1"/' "$NATIVE_RUN_DIR/state.env"
    fi
  fi

  if [[ -n "${NATIVE_EVIDENCE_DIR:-}" && -d "${NATIVE_EVIDENCE_DIR:-}" ]]; then
    echo "CLEANED verify-axon native run_id=${NATIVE_RUN_ID:-unknown}"
    echo "PRESERVED_EVIDENCE=$NATIVE_EVIDENCE_DIR"
    ls -la "$NATIVE_EVIDENCE_DIR"
  fi

  if [[ "${NATIVE_SUITE_STATUS:-FAIL}" == "PASS" && "$exit_rc" -eq 0 ]]; then
    echo "NATIVE SUITE PASS run_id=${NATIVE_RUN_ID:-unknown}"
  else
    echo "NATIVE SUITE FAIL run_id=${NATIVE_RUN_ID:-unknown} (exit=$exit_rc)" >&2
  fi
  exit "$exit_rc"
}

cmd_run_native_suite() {
  local run_id="${RUN_ID:-${AXON_VERIFY_RUN_ID:-}}"
  local force_rebuild="0"
  while [[ $# -gt 0 ]]; do
    case "$1" in
      --run-id) run_id="$2"; shift 2 ;;
      --rebuild) force_rebuild="1"; shift ;;
      *) die "run-native-suite: unknown argument: $1" ;;
    esac
  done

  [[ -x "$CHROMIUM_BIN" ]] || die "chromium binary not found or not executable at $CHROMIUM_BIN"
  command -v dbus-daemon >/dev/null 2>&1 || die "dbus-daemon not found on PATH"
  command -v broadwayd >/dev/null 2>&1 || die "broadwayd not found on PATH"
  local atspi_reg_bin
  atspi_reg_bin="$(find_atspi_registryd)" || die "at-spi2-registryd not found in /usr/lib or /usr/libexec"
  python3 -c 'import gi; gi.require_version("Gtk", "3.0"); from gi.repository import Gtk' 2>/dev/null \
    || die "Python PyGObject GTK 3.0 bindings are required for run-native-suite"

  build_binaries "$force_rebuild"

  if [[ -z "$run_id" ]]; then
    run_id="native-suite-$(date -u +%Y%m%dT%H%M%SZ)-$$-$RANDOM"
  fi

  local run_dir="$CACHE_BASE/$run_id"
  local evidence_dir="$run_dir/evidence"
  local logs_dir="$run_dir/logs"
  local pids_dir="$run_dir/pids"
  local profile_dir="$run_dir/chrome-profile"
  local xdg_dir="$run_dir/xdg-runtime"
  local sock_path="$run_dir/axon.sock"
  local dbus_sock="$run_dir/a11y-bus.sock"
  local dbus_addr="unix:path=${dbus_sock}"

  mkdir -p "$evidence_dir" "$logs_dir" "$pids_dir" "$profile_dir" "$xdg_dir"
  chmod 700 "$xdg_dir"

  NATIVE_RUN_ID="$run_id"
  NATIVE_RUN_DIR="$run_dir"
  NATIVE_EVIDENCE_DIR="$evidence_dir"
  NATIVE_LOGS_DIR="$logs_dir"
  NATIVE_PIDS_DIR="$pids_dir"
  NATIVE_PROFILE_DIR="$profile_dir"
  NATIVE_XDG_DIR="$xdg_dir"
  NATIVE_SOCK="$sock_path"
  NATIVE_DBUS_SOCK="$dbus_sock"
  NATIVE_AXON_BIN="$REPO_ROOT/dist/axon"
  NATIVE_AXOND_PID=""
  NATIVE_CHROMIUM_PID=""
  NATIVE_FIXTURE_PID=""
  NATIVE_GTK_PID=""
  NATIVE_BROADWAY_PID=""
  NATIVE_ATSPI_PID=""
  NATIVE_DBUS_PID=""
  NATIVE_SUITE_STATUS="FAIL"
  trap native_suite_cleanup EXIT

  local fixture_port cdp_port broadway_port broadway_display
  fixture_port="$(free_port)"
  cdp_port="$(free_port)"
  while [[ "$cdp_port" == "$fixture_port" ]]; do
    cdp_port="$(free_port)"
  done
  broadway_port="$(free_port)"
  while [[ "$broadway_port" == "$fixture_port" || "$broadway_port" == "$cdp_port" ]]; do
    broadway_port="$(free_port)"
  done
  broadway_display="5"
  local fixture_url="http://127.0.0.1:${fixture_port}/"

  echo "=== [0/6] Launch Isolated D-Bus + AT-SPI2 + Broadway + GTK3 + Chromium + axond ==="

  # 1. Start isolated D-Bus session daemon for AT-SPI2
  setsid dbus-daemon --session --nofork --address="$dbus_addr" \
    </dev/null >"$logs_dir/dbus.log" 2>&1 &
  NATIVE_DBUS_PID="$!"
  echo "$NATIVE_DBUS_PID" >"$pids_dir/dbus.pid"

  local dbus_ready="0"
  for _ in $(seq 1 50); do
    if [[ -S "$dbus_sock" ]]; then
      dbus_ready="1"
      break
    fi
    sleep 0.1
  done
  [[ "$dbus_ready" == "1" ]] || die "isolated dbus-daemon failed to bind $dbus_sock (see $logs_dir/dbus.log)"

  # 2. Start isolated AT-SPI2 registry daemon on our private bus
  setsid env \
    DBUS_SESSION_BUS_ADDRESS="$dbus_addr" \
    AT_SPI_BUS_ADDRESS="$dbus_addr" \
    "$atspi_reg_bin" \
    </dev/null >"$logs_dir/atspi-registryd.log" 2>&1 &
  NATIVE_ATSPI_PID="$!"
  echo "$NATIVE_ATSPI_PID" >"$pids_dir/atspi-registryd.pid"
  sleep 0.3
  is_pid_alive "$NATIVE_ATSPI_PID" || die "at-spi2-registryd exited early (see $logs_dir/atspi-registryd.log)"

  # 3. Start isolated GTK3 Broadway display daemon
  setsid env \
    XDG_RUNTIME_DIR="$xdg_dir" \
    broadwayd -a 127.0.0.1 -p "$broadway_port" ":$broadway_display" \
    </dev/null >"$logs_dir/broadwayd.log" 2>&1 &
  NATIVE_BROADWAY_PID="$!"
  echo "$NATIVE_BROADWAY_PID" >"$pids_dir/broadwayd.pid"
  sleep 0.3
  is_pid_alive "$NATIVE_BROADWAY_PID" || die "broadwayd exited early (see $logs_dir/broadwayd.log)"

  # 4. Start GTK3 native fixture app wired to Broadway + our private AT-SPI2 bus
  setsid env \
    XDG_RUNTIME_DIR="$xdg_dir" \
    GDK_BACKEND=broadway \
    BROADWAY_DISPLAY=":$broadway_display" \
    GTK_A11Y=atspi \
    NO_AT_BRIDGE=0 \
    DBUS_SESSION_BUS_ADDRESS="$dbus_addr" \
    AT_SPI_BUS_ADDRESS="$dbus_addr" \
    python3 "$SCRIPT_DIR/native-gtk-fixture.py" \
    </dev/null >"$logs_dir/native-gtk-fixture.log" 2>&1 &
  NATIVE_GTK_PID="$!"
  echo "$NATIVE_GTK_PID" >"$pids_dir/native-gtk-fixture.pid"
  sleep 0.4
  is_pid_alive "$NATIVE_GTK_PID" || die "native-gtk-fixture.py exited early (see $logs_dir/native-gtk-fixture.log)"

  # 5. Start isolated HTTP fixture server
  setsid python3 "$SCRIPT_DIR/fixture-server.py" --port "$fixture_port" \
    </dev/null >"$logs_dir/fixture.log" 2>&1 &
  NATIVE_FIXTURE_PID="$!"
  echo "$NATIVE_FIXTURE_PID" >"$pids_dir/fixture.pid"

  local fixture_ready="0"
  for _ in $(seq 1 50); do
    if curl -fsS "http://127.0.0.1:${fixture_port}/health" >/dev/null 2>&1; then
      fixture_ready="1"
      break
    fi
    sleep 0.1
  done
  [[ "$fixture_ready" == "1" ]] || die "fixture server failed to become ready (see $logs_dir/fixture.log)"

  # 6. Start isolated headless Chromium on ephemeral CDP port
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
  NATIVE_CHROMIUM_PID="$!"
  echo "$NATIVE_CHROMIUM_PID" >"$pids_dir/chromium.pid"

  local cdp_ready="0"
  for _ in $(seq 1 100); do
    if curl -fsS "http://127.0.0.1:${cdp_port}/json/list" 2>/dev/null | grep -q "127.0.0.1:${fixture_port}"; then
      cdp_ready="1"
      break
    fi
    sleep 0.1
  done
  [[ "$cdp_ready" == "1" ]] || die "headless Chromium CDP failed to expose fixture page (see $logs_dir/chromium.log)"

  # 7. Start ONE compiled axond serving both CDP (@tab:1) and AT-SPI2 (@win:1)
  setsid env \
    DBUS_SESSION_BUS_ADDRESS="$dbus_addr" \
    AT_SPI_BUS_ADDRESS="$dbus_addr" \
    "$REPO_ROOT/dist/axond" \
    --sock "$sock_path" \
    --cdp-port "$cdp_port" \
    </dev/null >"$logs_dir/axond.log" 2>&1 &
  NATIVE_AXOND_PID="$!"
  echo "$NATIVE_AXOND_PID" >"$pids_dir/axond.pid"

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
BROADWAY_PORT="$broadway_port"
ATSPI_BUS="$dbus_addr"
FIXTURE_PID="$NATIVE_FIXTURE_PID"
CHROMIUM_PID="$NATIVE_CHROMIUM_PID"
AXOND_PID="$NATIVE_AXOND_PID"
DBUS_PID="$NATIVE_DBUS_PID"
ATSPI_PID="$NATIVE_ATSPI_PID"
BROADWAY_PID="$NATIVE_BROADWAY_PID"
GTK_PID="$NATIVE_GTK_PID"
AXON_BIN="$REPO_ROOT/dist/axon"
AXOND_BIN="$REPO_ROOT/dist/axond"
CLEANED_UP="0"
EOF
  printf '%s\n' "$run_id" >"$CACHE_BASE/LATEST_RUN_ID"

  # Wait until both @tab:1 (Axon Verification Workbench) and @win:1 (Axon Native Verification Fixture) appear.
  local both_ready="0"
  for _ in $(seq 1 60); do
    local t_probe=""
    t_probe="$("$REPO_ROOT/dist/axon" --sock "$sock_path" targets 2>/dev/null || true)"
    if [[ "$t_probe" == *"@tab:1"* && "$t_probe" == *"Axon Verification Workbench"* && \
          "$t_probe" == *"@win:1"* && "$t_probe" == *"Axon Native Verification Fixture"* ]]; then
      both_ready="1"
      break
    fi
    sleep 0.1
  done
  [[ "$both_ready" == "1" ]] || die "both @tab:1 and @win:1 did not become ready in axon targets"

  echo "=== [1/6] Unified Targets (@tab:1 + @win:1) ==="
  local targets_out
  targets_out="$(cmd_cli --run-id "$run_id" --label n1-targets -- targets)"
  assert_contains "$targets_out" "@tab:1" "n1-targets"
  assert_contains "$targets_out" "Axon Verification Workbench" "n1-targets"
  assert_contains "$targets_out" "@win:1" "n1-targets"
  assert_contains "$targets_out" "Axon Native Verification Fixture" "n1-targets"

  echo "=== [2/6] Native Window Snapshot (snap @win:1) ==="
  local snap_win note_input apply_btn remove_btn
  snap_win="$(cmd_cli --run-id "$run_id" --label n2-snap-win -- snap @win:1)"
  assert_contains "$snap_win" "Axon Native Verification Fixture" "n2-snap-win"
  assert_contains "$snap_win" "Note Input" "n2-snap-win"
  assert_contains "$snap_win" "Apply Note" "n2-snap-win"
  assert_contains "$snap_win" "Remove Action" "n2-snap-win"
  assert_contains "$snap_win" "Status: ready" "n2-snap-win"

  note_input="$(extract_ref "$snap_win" 'input (@i[0-9]+) "Note Input"')" || die "n2: missing Note Input ref"
  apply_btn="$(extract_ref "$snap_win" 'btn (@b[0-9]+) "Apply Note"')" || die "n2: missing Apply Note ref"
  remove_btn="$(extract_ref "$snap_win" 'btn (@b[0-9]+) "Remove Action"')" || die "n2: missing Remove Action ref"

  echo "=== [3/6] Batched Native fill + click + wait with Merkle Delta ==="
  local do_batch_out
  do_batch_out="$(cmd_cli --run-id "$run_id" --label n3-do-batch -- do @win:1 \
    "fill ${note_input} \"hello native\"" \
    "click ${apply_btn}" \
    'wait "Applied: hello native" --timeout 3000')"
  assert_contains "$do_batch_out" "ok do (3/3)" "n3-do-batch"
  assert_contains "$do_batch_out" "Applied: hello native" "n3-do-batch"
  if [[ "$do_batch_out" != *"~ "* && "$do_batch_out" != *"+ "* ]]; then
    die "n3-do-batch: expected Merkle delta (+ or ~) in output"
  fi

  echo "=== [4/6] Live stale_gone Guard on Removed Native Widget ==="
  local stale_out stale_rc
  set +e
  stale_out="$(cmd_cli --run-id "$run_id" --label n4-stale-gone -- do @win:1 \
    "click ${remove_btn}" \
    "click ${apply_btn}" 2>&1)"
  stale_rc=$?
  set -e
  [[ "$stale_rc" -ne 0 ]] || die "n4-stale-gone: expected non-zero exit when clicking removed native button"
  assert_contains "$stale_out" "stale_gone" "n4-stale-gone"

  echo "=== [5/6] Unsupported Browser-Only Verb (goto) on @win:1 ==="
  local goto_out goto_rc
  set +e
  goto_out="$(cmd_cli --run-id "$run_id" --label n5-unsupported-goto -- do @win:1 "goto http://127.0.0.1/" 2>&1)"
  goto_rc=$?
  set -e
  [[ "$goto_rc" -ne 0 ]] || die "n5-unsupported-goto: expected non-zero exit for goto on @win:1"
  assert_contains "$goto_out" "unsupported_native_step" "n5-unsupported-goto"

  echo "=== [6/6] Side-by-Side Browser Snapshot (snap @tab:1) ==="
  local snap_tab
  snap_tab="$(cmd_cli --run-id "$run_id" --label n6-snap-tab -- snap @tab:1 --collapse-nav)"
  assert_contains "$snap_tab" "Axon Verification Workbench" "n6-snap-tab"
  assert_contains "$snap_tab" "Create Token" "n6-snap-tab"

  cat >"$evidence_dir/summary.txt" <<EOF
RUN_ID=$run_id
STATUS=PASS
CHECKS=6/6 PASS
  1. Unified Targets: PASS (@tab:1 Axon Verification Workbench + @win:1 Axon Native Verification Fixture on 1 axond, socket mode $sock_mode)
  2. Native Snapshot: PASS (snap @win:1 -> $note_input, $apply_btn, $remove_btn, Status: ready)
  3. Batched Native Do: PASS (fill+click+wait 3/3 -> Applied: hello native Merkle delta)
  4. Live stale_gone: PASS (click $remove_btn then click $apply_btn -> stale_gone)
  5. Unsupported Verb: PASS (goto on @win:1 -> unsupported_native_step)
  6. Side-by-Side Tab Snapshot: PASS (snap @tab:1 --collapse-nav -> Axon Verification Workbench)
PIDS_CLEANED=dbus:$NATIVE_DBUS_PID atspi:$NATIVE_ATSPI_PID broadway:$NATIVE_BROADWAY_PID gtk:$NATIVE_GTK_PID fixture:$NATIVE_FIXTURE_PID chromium:$NATIVE_CHROMIUM_PID axond:$NATIVE_AXOND_PID
ARTIFACTS:
  $evidence_dir/transcript.log
  $evidence_dir/summary.txt
EOF

  NATIVE_SUITE_STATUS="PASS"
  cat "$evidence_dir/summary.txt"
}

main() {
  [[ $# -ge 1 ]] || die "usage: verify-axon.sh <launch|doctor|cli|capture-cdp-shot|cleanup|run-suite|run-native-suite> [args...]"
  local sub="$1"
  shift
  case "$sub" in
    launch) cmd_launch "$@" ;;
    doctor) cmd_doctor "$@" ;;
    cli) cmd_cli "$@" ;;
    capture-cdp-shot) cmd_capture_shot "$@" ;;
    cleanup) cmd_cleanup "$@" ;;
    run-suite) cmd_run_suite "$@" ;;
    run-native-suite) cmd_run_native_suite "$@" ;;
    *) die "unknown subcommand: $sub" ;;
  esac
}

main "$@"
