# Targets and snapshots

Targets and snapshots let an agent check daemon liveness, discover warm browser tabs, and pull compact, token-budgeted semantic outlines with guarded `@refs` instead of raw HTML or verbose accessibility dumps.

## Sub-features

- `daemon-ping` confirms `axon daemon` is reachable over its `0600` Unix socket and bound to the expected CDP port.
- `targets-list` enumerates open browser page targets with `@tab:N`, title, and URL.
- `snap-default` captures the semantic outline of `@tab:1` with guarded `@refs` (`@bN`, `@iN`, `@aN`, `@sN`, `@cN`).
- `snap-budget-collapse` honors `--budget <N>` and `--collapse-nav` to compress navigation chrome and large lists in document order.
- `snap-range-focus` slices a snapshot by `--range` or `--focus <@ref>` for deep inspection of large pages.

## How to get to it (user POV)

- Run `axon ping` in a terminal to check daemon status and CDP port.
- Run `axon targets` in a terminal to list warm browser tabs.
- Run `axon snap @tab:1` in a terminal to capture the default semantic outline.
- Run `axon snap @tab:1 --budget 300 --collapse-nav` in a terminal to capture a compressed outline.
- Run `axon snap @tab:1 --focus @l2 --range 1:3` in a terminal to slice a large list subtree.

## Driving it with verify-axon

Preconditions:

- Isolated stack launched via `.cursor/skills/verify-axon/scripts/verify-axon.sh launch`.
- `.cursor/skills/verify-axon/scripts/verify-axon.sh doctor` exits `0` with all 8 checks passing.
- Headless Chromium is loaded on `Axon Verification Workbench` at `@tab:1`.

- **Ping daemon.** Check daemon liveness and CDP binding. Run `.cursor/skills/verify-axon/scripts/verify-axon.sh cli --label ping -- ping`. Exit code `0` and stdout prints `pong axon/0.1.0 cdp=127.0.0.1:<CDP_PORT> sessions=<N>`.
- **Discover targets.** List warm browser tabs. Run `.cursor/skills/verify-axon/scripts/verify-axon.sh cli --label targets -- targets`. Exit code `0` and stdout lists `@tab:1 "Axon Verification Workbench" http://127.0.0.1:<FIXTURE_PORT>/`.
- **Default snapshot.** Capture the page outline. Run `.cursor/skills/verify-axon/scripts/verify-axon.sh cli --label snap-default -- snap @tab:1`. Exit code `0` and stdout contains the page title, `Environment Name` input `@ref`, `Access Scope` select `@ref`, `Create Token` button `@ref`, and `Catalog Items` entries.
- **Budgeted and collapsed snapshot.** Compress navigation and cap tokens. Run `.cursor/skills/verify-axon/scripts/verify-axon.sh cli --label snap-budget -- snap @tab:1 --budget 300 --collapse-nav`. Exit code `0`, output is shorter than `snap-default`, navigation links collapse to `[5 controls, snap @n1]`, and the 60-item catalog truncates cleanly with `... +N more`.
- **Focused range slice.** Slice rows `1..3` of the catalog list (`@l2`). Run `.cursor/skills/verify-axon/scripts/verify-axon.sh cli --label snap-focus-range -- snap @tab:1 --focus @l2 --range 1:3`. Exit code `0`, stdout prints `focus: main > region "Catalog Items" > list @l2` and `list @l2 (showing 1..3 of 60):` with `Catalog Item 02` and `Catalog Item 03` only.
- **Invalid target rejection.** Request a nonexistent tab. Run `.cursor/skills/verify-axon/scripts/verify-axon.sh cli --label invalid-target -- snap @tab:99`. Exit code `1` and stderr prints `err target_not_found: @tab:99`.

## Gotchas

- Immediately after headless Chromium opens a new tab, `/json/list` can briefly report an empty title (`""`) until the page finishes parsing. Wait until `document.readyState === "complete"` and `axon targets` shows `"Axon Verification Workbench"` (handled automatically by `verify-axon.sh run-suite`).
- Tab indices (`@tab:1`, `@tab:2`) reflect the order returned by Chromium `/json/list`. Always check `axon targets` first if multiple tabs are open.
- `--range start:end` uses 0-based half-open indexing (`1:3` returns the 2nd and 3rd items, i.e., `Catalog Item 02` and `Catalog Item 03`).
