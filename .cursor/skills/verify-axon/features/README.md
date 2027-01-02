# axon verification map

This directory is the maintained source for verifying the user-facing behavior of `axon` (single-binary CLI + built-in `axon daemon`, CDP browser driver, and Linux AT-SPI2 native desktop driver). Read this index before driving the app, then follow the matching feature file as the recipe.

## Baseline preconditions

- For a one-command full browser regression pass across all 5 browser features, run `RUN_ID=<id> .cursor/skills/verify-axon/scripts/verify-axon.sh run-suite`.
- For a one-command unified browser (`@tab:1`) + Linux native desktop (`@win:1`) regression pass, run `RUN_ID=<id> .cursor/skills/verify-axon/scripts/verify-axon.sh run-native-suite`.
- For manual step-by-step verification, launch an isolated verification stack with `.cursor/skills/verify-axon/scripts/verify-axon.sh launch`.
- Export or pass `--run-id <RUN_ID>` (or rely on `LATEST_RUN_ID` in single-run sessions) so concurrent runs never share ports, Chromium profiles, or Unix sockets.
- Run `.cursor/skills/verify-axon/scripts/verify-axon.sh doctor` and require all 8 checks to pass (all 3 PIDs alive, `axon.sock` mode `600`, fixture `/health` 200, CDP `/json/list` exposing `Axon Verification Workbench`, and `axon ping` matching `CDP_PORT`).
- Never drive a shared port `9222` browser or a daemon that was not started by this verification run.

## Driving conventions

- Start every recipe from the baseline `Axon Verification Workbench` page unless its preconditions say otherwise.
- Always obtain fresh `@refs` (`@b1`, `@i1`, `@s1`, etc.) from `axon snap @tab:1` rather than hardcoding ref numbers across DOM changes.
- Run all `axon` CLI commands through `verify-axon.sh cli [--label <name>] -- <axon args...>` so command, stdout, stderr, and exit code are appended to `$EVIDENCE_DIR/transcript.log`.
- Capture visual proof with `axon shot @tab:1 --out "$EVIDENCE_DIR/<name>.png"` (or `verify-axon.sh capture-cdp-shot <name.png>` when bypassing `axon daemon`).
- Run `verify-axon.sh cleanup` after every run (pass or fail). Cleanup kills only recorded PIDs and preserves `$EVIDENCE_DIR/`.

## Proof and skip reporting

- Capture both the action and the resulting state (the `axon do` Merkle delta plus a follow-up `axon snap` or CDP screenshot).
- CLI proof includes the exact command, stdout, stderr, and exit code in `transcript.log`.
- Security/IPC proof includes the `doctor` check verifying `axon.sock` has mode `0600`.
- Record the feature ID and entry point used with every artifact.
- Report any unimplemented or unreachable sub-feature with the exact attempted command and observed error; never weaken a journey or fake a pass.

## Feature entry contract

Each feature file starts with an H1 title and one paragraph describing the user-visible behavior. It then uses exactly four H2 sections in this order.

1. `Sub-features` lists short IDs with one line for each behavior.
2. `How to get to it (user POV)` lists every user entry point.
3. `Driving it with verify-axon` starts with `Preconditions:` and uses labeled bullets that pair each user action with an exact command and observable result.
4. `Gotchas` lists traps and current implementation gaps that can affect a verification run.

Keep internal implementation details out of the map. Name only user paths, stable handles, required state, commands, and observable proof.

## Features

- [Targets and snapshots](./targets-and-snapshots.md) covers `ping`, target discovery (`targets`), full and token-budgeted `snap`, `--collapse-nav`, and `--focus`/`--range` slicing.
- [Batched actions and deltas](./batched-actions-and-deltas.md) covers multi-step `axon do` flows (`fill`, `select`, `click`, `press`, `scroll`, `goto`, `if @ref click`) and compact `+ / - / ~` Merkle deltas.
- [Guarded refs and occlusion](./guarded-refs-and-occlusion.md) covers triple-guarded `@ref` validation, modal occlusion detection (`occluded ... blocked by`), dismissal recovery, and stale/unknown ref fail-fast rejection.
- [Passive telemetry and settle](./passive-telemetry-and-settle.md) covers automatic `! js.exception` and `! net.http` reporting, `axon watch`, and `wait "<text>" --timeout` quiescence settling.
- [Screenshots and eval](./screenshots-and-eval.md) covers native `axon shot`, `axon eval`, isolated daemon auto-spawn + `shutdown`, and the direct CDP screenshot helper.
- [Native desktop windows](./native-desktop-windows.md) covers Linux AT-SPI2 `@win:N` discovery alongside `@tab:N`, native `snap`, batched `fill`/`click`/`wait` Merkle deltas, live `stale_gone`, and `unsupported_native_step` rejection.
