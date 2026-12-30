# Targets and snapshots

Targets and snapshots let an agent check daemon liveness, discover warm browser tabs, and pull compact, token-budgeted semantic outlines with guarded `@refs` instead of raw HTML or verbose accessibility dumps.

## Sub-features

- `daemon-ping` confirms `axond` is reachable over its `0600` Unix socket and bound to the expected CDP port.
- `targets-list` enumerates open browser page targets with `@tab:N`, title, and URL.
- `snap-default` captures the semantic outline of `@tab:1` with guarded `@refs` (`@bN`, `@iN`, `@aN`, `@sN`, `@cN`).
- `snap-budget-collapse` honors `--budget <N>` and `--collapse-nav` to compress navigation chrome and large lists in document order.
- `snap-range-focus` slices a snapshot by `--range` or `--focus <@ref>` for deep inspection of large pages.

## How to get to it (user POV)

- Run `axon ping` in a terminal to check daemon status and CDP port.
- Run `axon targets` in a terminal to list warm browser tabs.
- Run `axon snap @tab:1` in a terminal to capture the default semantic outline.
- Run `axon snap @tab:1 --budget 400 --collapse-nav` in a terminal to capture a compressed outline.

## Driving it with verify-axon

Preconditions:

- Isolated stack launched via `.cursor/skills/verify-axon/scripts/verify-axon.sh launch`.
- `.cursor/skills/verify-axon/scripts/verify-axon.sh doctor` exits `0` with all 8 checks passing.
- Headless Chromium is loaded on `Axon Verification Workbench` at `@tab:1`.

- **Ping daemon.** Check daemon liveness and CDP binding. Run `.cursor/skills/verify-axon/scripts/verify-axon.sh cli --label ping -- ping`. Exit code `0` and stdout prints `pong axond/0.1.0 cdp=127.0.0.1:<CDP_PORT>`.
- **Discover targets.** List warm browser tabs. Run `.cursor/skills/verify-axon/scripts/verify-axon.sh cli --label targets -- targets`. Exit code `0` and stdout lists `@tab:1 "Axon Verification Workbench" http://127.0.0.1:<FIXTURE_PORT>/`.
- **Default snapshot.** Capture the page outline. Run `.cursor/skills/verify-axon/scripts/verify-axon.sh cli --label snap-default -- snap @tab:1`. Exit code `0` and stdout contains the page title, `Environment Name` input `@ref`, `Access Scope` select `@ref`, `Create Token` button `@ref`, and `Catalog Items` entries.
- **Budgeted and collapsed snapshot.** Compress navigation and cap tokens. Run `.cursor/skills/verify-axon/scripts/verify-axon.sh cli --label snap-budget -- snap @tab:1 --budget 400 --collapse-nav`. Exit code `0`, output is shorter than `snap-default`, navigation links are collapsed, and large catalog rows are truncated cleanly within budget.
- **Visual proof.** Capture the rendered page for comparison with the outline. Run `.cursor/skills/verify-axon/scripts/verify-axon.sh capture-cdp-shot targets-and-snapshots.png`. A non-empty PNG is saved under `$EVIDENCE_DIR/targets-and-snapshots.png`.

## Gotchas

- **Known `main` CDP HTTP keep-alive bug:** On initial `main`, `pkg/cdp/src/client.blood` (`discover_local_targets`) loops `recv_upto` waiting for TCP EOF on `GET /json/list HTTP/1.1`, while Chromium keeps the HTTP/1.1 connection open after sending `Content-Length` bytes. Until `pkg/cdp` parses `Content-Length` (or uses `HTTP/1.0`), `axon targets`, `axon snap`, and `axon do` will hit `verify-axon.sh cli`'s `--timeout` (exit `124`) against real Chromium. `axon ping` and `capture-cdp-shot` succeed immediately.
- `--range` and `--focus` flags are planned CLI surface (`snap-range-focus`) and are not yet parsed by `apps/axon/src/main.blood`; passing them is currently ignored by the CLI arg parser. Report `snap-range-focus` as unimplemented until wired.
- Tab indices (`@tab:1`, `@tab:2`) reflect the order returned by Chromium `/json/list`. Always check `axon targets` first if multiple tabs are open.
- Passing an invalid target ID (e.g. `@tab:99`) must fail fast with exit code `1` and `err target_not_found: @tab:99`, never hang.
