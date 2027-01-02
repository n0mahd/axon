# Screenshots and eval

Screenshots and eval let an agent capture visual proof of the active browser tab, run targeted page JavaScript expressions, and verify isolated daemon auto-spawn and clean shutdown.

## Sub-features

- `cli-shot` captures a PNG screenshot directly through `axon shot <target> --out <out.png>`.
- `cli-eval` evaluates a JavaScript expression in the target tab through `axon eval <target> "<expr>"`.
- `cli-autospawn` self-spawns `axon daemon` on a fresh `0600` Unix socket when `axon ping` is run without an existing daemon, and tears down cleanly via `axon shutdown`.
- `cdp-harness-shot` captures a full PNG screenshot directly via CDP through `verify-axon.sh capture-cdp-shot` when bypassing `axon daemon`.

## How to get to it (user POV)

- Run `axon shot @tab:1 --out <out.png>` in a terminal to capture a PNG screenshot via `axon daemon`.
- Run `axon eval @tab:1 "<expr>"` in a terminal to evaluate a JS expression in the active tab.
- Run `AXON_CDP_PORT=<port> axon --sock <new.sock> ping` followed by `axon --sock <new.sock> shutdown` to exercise daemon self-spawn and clean teardown.
- Run `.cursor/skills/verify-axon/scripts/verify-axon.sh capture-cdp-shot <out.png>` if you need a direct CDP screenshot without `axon daemon`.

## Driving it with verify-axon

Preconditions:

- Isolated stack is healthy (`verify-axon.sh doctor` exits `0`).
- Headless Chromium is displaying `Axon Verification Workbench` at `@tab:1`.

- **Native CLI screenshot.** Capture a real PNG of the workbench through `axon shot`. Run `.cursor/skills/verify-axon/scripts/verify-axon.sh cli --label cli-shot -- shot @tab:1 --out "$EVIDENCE_DIR/final-workbench.png"`. Exit code `0`, stdout prints `ok shot <path> (<N> bytes)`, and the file starts with PNG magic bytes (`89 50 4E 47`) with non-trivial size (>10 KB).
- **Native CLI eval.** Evaluate `document.title` in `@tab:1`. Run `.cursor/skills/verify-axon/scripts/verify-axon.sh cli --label cli-eval -- eval @tab:1 "document.title"`. Exit code `0` and stdout prints `Axon Verification Workbench`.
- **Auto-spawn and shutdown.** Point `dist/axon` at a fresh socket path (`$RUN_DIR/autospawn.sock`) with `AXON_CDP_PORT=$CDP_PORT`, run `ping` (confirming `dist/axon` self-spawns `dist/axon daemon`), assert socket mode `600`, run `shutdown`, and verify the spawned `axon daemon` PID exits cleanly (automated inside `verify-axon.sh run-suite`).
- **Direct CDP screenshot helper (optional).** Run `.cursor/skills/verify-axon/scripts/verify-axon.sh capture-cdp-shot workbench-cdp.png` to capture directly over CDP into `$EVIDENCE_DIR/workbench-cdp.png`.

## Gotchas

- `axon shot` writes to `axon-shot.png` in the current working directory if `--out` is omitted; always pass `--out "$EVIDENCE_DIR/<name>.png"` so screenshots survive `cleanup`.
- Relative output paths passed to `verify-axon.sh capture-cdp-shot` are automatically placed inside `$EVIDENCE_DIR/` so they survive `cleanup`.
- When testing auto-spawn in an isolated run, always pass an ephemeral `--sock` path and `AXON_CDP_PORT` (and shut it down afterwards) so you never touch `/tmp/axon.sock` or port `9222`.
