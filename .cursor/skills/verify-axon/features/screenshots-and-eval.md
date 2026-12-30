# Screenshots and eval

Screenshots and eval let an agent capture visual proof of the active browser tab and run targeted read-only page expressions when semantic outlines alone are insufficient.

## Sub-features

- `cdp-harness-shot` captures a full PNG screenshot of the isolated fixture tab through `verify-axon.sh capture-cdp-shot`.
- `cli-shot` captures a PNG screenshot directly through `axon shot <target> <out.png>` once wired in the CLI and daemon.
- `cli-eval` evaluates a JavaScript expression in the target tab through `axon eval <target> "<expr>"` once wired in the CLI and daemon.

## How to get to it (user POV)

- Run `.cursor/skills/verify-axon/scripts/verify-axon.sh capture-cdp-shot <out.png>` during verification runs to capture a real Chromium PNG via CDP.
- Run `axon shot @tab:1 <out.png>` or `axon eval @tab:1 "<expr>"` in a terminal (planned CLI commands).

## Driving it with verify-axon

Preconditions:

- Isolated stack is healthy (`verify-axon.sh doctor` exits `0`).
- Headless Chromium is displaying `Axon Verification Workbench` at `@tab:1`.

- **Harness CDP screenshot.** Capture a real PNG of the fixture workbench. Run `.cursor/skills/verify-axon/scripts/verify-axon.sh capture-cdp-shot workbench.png`. Exit code `0`, stdout prints the path under `$EVIDENCE_DIR/workbench.png` and a non-zero byte size, and the file starts with PNG magic bytes (`89 50 4E 47`).
- **CLI shot check.** Check native CLI screenshot support. Run `.cursor/skills/verify-axon/scripts/verify-axon.sh cli --label cli-shot -- shot @tab:1 cli-shot.png`. Once implemented, exit code `0` and `cli-shot.png` is written; on current `main`, exit code `2` (`axon: unknown command 'shot'`).
- **CLI eval check.** Check native CLI eval support. Run `.cursor/skills/verify-axon/scripts/verify-axon.sh cli --label cli-eval -- eval @tab:1 "document.title"`. Once implemented, exit code `0` and stdout prints `Axon Verification Workbench`; on current `main`, exit code `2` (`axon: unknown command 'eval'`).

## Gotchas

- **Current implementation gap on `main`:** `apps/axon/src/main.blood` currently exposes `ping`, `targets`, `snap`, `do`, and `shutdown`. Native `axon shot` and `axon eval` are not yet wired; use `verify-axon.sh capture-cdp-shot <out.png>` for real Chromium visual proof in the meantime, and report `cli-shot`/`cli-eval` as unimplemented until added.
- Relative output paths passed to `verify-axon.sh capture-cdp-shot` are automatically placed inside `$EVIDENCE_DIR/` so they survive `cleanup`.
