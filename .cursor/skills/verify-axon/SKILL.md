---
name: verify-axon
description: "End-to-end verification harness for single-binary axon (native Blood CLI + built-in axon daemon over 0600 Unix socket, pure-Blood CDP driver, and pure-Blood Linux AT-SPI2 native desktop driver) against real isolated headless Chromium and GTK3/Broadway/AT-SPI2 fixtures. Use whenever proving axon CLI/daemon/CDP/native behavior, reproducing automation bugs, or verifying changes before opening or merging a PR."
---

# Verify `axon`

Use this skill to drive the real compiled `dist/axon` binary (and its built-in `axon daemon`) against an isolated headless Chromium instance and local interactive fixture app, capture reproducible proof artifacts, and tear down all spawned processes without touching shared ports (like `9222`) or other agents' sessions.

Read [features/README.md](./features/README.md) before driving a feature, then follow the matching feature recipe under `features/`.

## Quick Full-Suite Verification (`run-suite`)

Run the complete one-command end-to-end verification suite across all 5 mapped features (`launch` -> `doctor` -> Journeys 1–5 -> PID-exact `cleanup` via `trap`, preserving all evidence):

```sh
RUN_ID=my-run .cursor/skills/verify-axon/scripts/verify-axon.sh run-suite
# or: .cursor/skills/verify-axon/scripts/verify-axon.sh run-suite [--run-id <id>] [--rebuild]
```

`run-suite` fails non-zero immediately if any assertion fails, cleans up all spawned PIDs (including the isolated auto-spawned daemon in Journey 5) on exit or failure, and preserves `transcript.log`, `summary.txt`, `modal-occluded.png`, `final-workbench.png`, and per-step `.txt` logs under `$HOME/.cache/axon-verify/$RUN_ID/evidence/`.

## Unified Native Desktop + Browser Verification (`run-native-suite`)

Run the isolated Linux AT-SPI2 native desktop (`@win:1`) + browser (`@tab:1`) verification suite against a single `dist/axon daemon` instance (private `dbus-daemon --session`, `at-spi2-registryd`, `broadwayd`, `native-gtk-fixture.py`, `fixture-server.py`, and headless Chromium, with PID-exact `EXIT`-trap cleanup and preserved evidence):

```sh
RUN_ID=my-native-run .cursor/skills/verify-axon/scripts/verify-axon.sh run-native-suite
# or: .cursor/skills/verify-axon/scripts/verify-axon.sh run-native-suite [--run-id <id>] [--rebuild]
```

See [features/native-desktop-windows.md](./features/native-desktop-windows.md) for the verified assertions (`targets`, `snap @win:1`, batched `fill`+`click`+`wait` Merkle delta, live `stale_gone`, `unsupported_native_step` on `goto`, and side-by-side `@tab:1` snapshot).

## Launch

Start a fresh, isolated verification stack (auto-builds `dist/axon` if missing or stale, allocates ephemeral free localhost ports for the fixture HTTP server and headless Chromium CDP, creates a disk-backed run directory under `$HOME/.cache/axon-verify/$RUN_ID`, and binds `axon daemon` to a `0600` Unix socket):

```sh
.cursor/skills/verify-axon/scripts/verify-axon.sh launch
```

Pass `--run-id <id>` to name a run explicitly, or `--rebuild` to force a fresh Blood build.

**Ready signal:** `launch` prints `READY verify-axon` along with `RUN_ID`, `EVIDENCE_DIR`, `AXON_SOCK (mode 600)`, `CDP_PORT`, `FIXTURE_URL`, and the exact PIDs (`fixture`, `chromium`, `axon-daemon`). It does not return until:
1. `fixture-server.py` answers `200 OK` on `/health`.
2. Headless Chromium exposes the fixture page on `http://127.0.0.1:<CDP_PORT>/json/list`.
3. `dist/axon daemon` binds `$RUN_DIR/axon.sock` with mode `0600` and answers `dist/axon --sock "$AXON_SOCK" --no-spawn ping`.

**Isolation:** Each run owns its own `RUN_ID`, ephemeral ports, Chromium `--user-data-dir`, and Unix socket path. Multiple verification runs can execute concurrently without colliding on port `9222` or `/tmp/axon.sock`.

## Doctor

Run the read-only health check before driving any feature (and whenever anything looks off):

```sh
.cursor/skills/verify-axon/scripts/verify-axon.sh doctor [--run-id <id>]
```

`doctor` verifies all 8 checks and exits `0` only if every check passes:
- Exact recorded PIDs for `fixture`, `chromium`, and `axon daemon` are alive.
- `$AXON_SOCK` exists and has octal permissions `600`.
- Fixture server returns HTTP `200` on `/health`.
- Chromium CDP `/json/list` lists our isolated fixture page target.
- `dist/axon --sock "$AXON_SOCK" ping` succeeds and reports `cdp=127.0.0.1:<CDP_PORT>`.

Never drive an instance if `doctor` fails.

## Drive

Drive the compiled `dist/axon` binary through the `cli` wrapper so every command, stdout, stderr, and exit code is recorded in `$EVIDENCE_DIR/transcript.log`:

```sh
.cursor/skills/verify-axon/scripts/verify-axon.sh cli [--run-id <id>] [--label <name>] -- <axon args...>
```

Core commands supported by `dist/axon`:
- `ping` — verify daemon liveness, bound CDP port, and active warm session count.
- `targets` — discover warm browser tabs (`@tab:1`, `@tab:2`, ...).
- `snap <target> [--budget N] [--collapse-nav] [--focus @ref] [--range start:end]` — capture a token-budgeted SoA semantic outline with guarded `@refs` (`@b1`, `@i1`, `@a1`, `@s1`, `@c1`, `@d1`, `@l1`).
- `do <target> <step1> [step2 ...]` — execute batched steps (`goto`, `click [--force]`, `fill`, `select`, `press`, `scroll`, `if @ref click`, `wait "<text>" [--timeout ms]`) and return the Merkle `+ / - / ~` delta plus passive telemetry (`! js.exception`, `! net.http`).
- `shot <target> [--out <path>] [--full-page] [--focus @ref]` — capture a real Chromium PNG screenshot via `axon daemon`.
- `eval <target> "<expr>"` — evaluate a JavaScript expression in the target tab.
- `watch <target> [--timeout <ms>] [--filter <pattern>]` — stream or poll passive telemetry events.
- `shutdown` — stop `axon daemon` cleanly (normally invoked by `cleanup`).

Optional direct CDP screenshot helper (bypasses `axon daemon` if debugging the daemon):

```sh
.cursor/skills/verify-axon/scripts/verify-axon.sh capture-cdp-shot [--run-id <id>] <filename.png>
```

Relative paths are saved under `$EVIDENCE_DIR/<filename.png>`.

## Evidence

Every verification run writes proof artifacts to `$HOME/.cache/axon-verify/$RUN_ID/evidence/`:
- `transcript.log` — append-only chronological log of every `verify-axon.sh cli` call with UTC timestamp, exact command, exit code, stdout, and stderr.
- `summary.txt` — high-level 5/5 journey summary written by `run-suite`.
- `<label>.txt` — optional per-step capture created whenever `--label <name>` is passed to `cli`.
- `<name>.png` — real headless Chromium screenshots captured via `axon shot` or `capture-cdp-shot` (e.g. `modal-occluded.png`, `final-workbench.png`).

**Proof standards:**
- Exercise the real compiled `dist/axon` binary (and `dist/axon daemon`) over the `0600` Unix socket against real headless Chromium — never claim runtime proof from `FakeDriver` unit tests alone.
- Capture both the action (`axon do ...`) and the resulting state (returned Merkle delta plus a follow-up `axon snap` or screenshot showing the updated page).
- Verify security/IPC side effects (`doctor` socket mode `600`) alongside user-visible output.
- Record the feature ID and entry point used alongside preserved artifact paths. If a mapped sub-feature is unimplemented or fails on current `main`, report the exact command and failure honestly rather than weakening the check.

## Cleanup

Always tear down the isolated run when finished (including after failed iterations):

```sh
.cursor/skills/verify-axon/scripts/verify-axon.sh cleanup [--run-id <id>]
```

`cleanup`:
1. Sends `axon shutdown` to the isolated `axon daemon` socket.
2. Terminates **only** the exact recorded PIDs (`axon-daemon`, `chromium`, `fixture`) via `SIGTERM` then `SIGKILL` — never `pkill` or `killall`.
3. Deletes scratch state (`chrome-profile/`, `logs/`, `pids/`, `axon.sock`).
4. **Preserves** `$HOME/.cache/axon-verify/$RUN_ID/evidence/` and `state.env` intact, printing the preserved evidence directory and its file listing.

Verify after cleanup that the recorded PIDs are dead and the evidence files remain readable at `$EVIDENCE_DIR`.

## Helpers

All scripts live under `.cursor/skills/verify-axon/scripts/` and are executable:

- [`scripts/verify-axon.sh`](./scripts/verify-axon.sh) — main harness entrypoint (`launch`, `doctor`, `cli`, `capture-cdp-shot`, `cleanup`, `run-suite`, `run-native-suite`).
- [`scripts/fixture-server.py`](./scripts/fixture-server.py) — zero-dependency Python 3 local HTTP server serving the multi-state `Axon Verification Workbench` fixture app (`/`, `/health`, `/api/fail`, `/api/slow`).
- [`scripts/native-gtk-fixture.py`](./scripts/native-gtk-fixture.py) — PyGObject GTK3 desktop fixture app (`Axon Native Verification Fixture`) run under `GDK_BACKEND=broadway` + AT-SPI2 with text entry, action button, status label, and remove-button trigger.
- [`scripts/cdp-shot.py`](./scripts/cdp-shot.py) — zero-dependency Python 3 RFC 6455 WebSocket helper calling CDP `Page.captureScreenshot` on the isolated Chromium port.

To keep the feature map honest as `axon` evolves, run `/maintain-verification-skill`.
