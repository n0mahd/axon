# Passive telemetry and settle

Passive telemetry and settle automatically surface uncaught JavaScript exceptions (`! js.exception`) and failed HTTP requests (`! net.fail`) in action output, and wait for asynchronous UI updates (`wait "<text>" --timeout <ms>`) to quiesce before returning a delta.

## Sub-features

- `telemetry-js-exception` captures an uncaught page error and appends `! js.exception` to the `axon do` response.
- `telemetry-net-fail` captures an HTTP 5xx/failed fetch (`/api/fail`) and appends `! net.fail` to the `axon do` response.
- `settle-wait-text` waits for delayed async text (`Async payload ready`, 400 ms delay) within `--timeout 3000` and includes it in the post-action delta.
- `settle-wait-timeout` fails fast with a one-line timeout error when waited text never appears.

## How to get to it (user POV)

- Run `axon do @tab:1 'click <@async_btn>' 'wait "Async payload ready" --timeout 3000'` in a terminal.
- Run `axon do @tab:1 'click <@js_err_btn>'` or `axon do @tab:1 'click <@net_err_btn>'` in a terminal and inspect the `!` telemetry lines in stdout.

## Driving it with verify-axon

Preconditions:

- Isolated stack is healthy (`verify-axon.sh doctor` exits `0`).
- Fresh `axon snap @tab:1` has been captured to obtain `<ASYNC_BTN>` (`Trigger Async Reveal`), `<JS_ERR_BTN>` (`Trigger JS Error`), and `<NET_ERR_BTN>` (`Trigger Failing Request`).

- **Async wait reveal.** Click `Trigger Async Reveal` and wait for the 400 ms delayed text. Run `.cursor/skills/verify-axon/scripts/verify-axon.sh cli --label async-wait -- do @tab:1 'click <ASYNC_BTN>' 'wait "Async payload ready" --timeout 3000'`. Exit code `0` and the returned delta contains `Async payload ready` (not only `Loading async payload...`).
- **JS exception telemetry.** Click `Trigger JS Error`. Run `.cursor/skills/verify-axon/scripts/verify-axon.sh cli --label telemetry-js -- do @tab:1 'click <JS_ERR_BTN>'`. Exit code `0` and stdout includes a `! js.exception` line mentioning `axon-verify-js-error`.
- **Network failure telemetry.** Click `Trigger Failing Request` (which fetches `/api/fail` returning HTTP 500). Run `.cursor/skills/verify-axon/scripts/verify-axon.sh cli --label telemetry-net -- do @tab:1 'click <NET_ERR_BTN>'`. Exit code `0` and stdout includes a `! net.fail` line mentioning `/api/fail` or status `500`.
- **Wait timeout.** Wait for text that never appears with a short timeout. Run `.cursor/skills/verify-axon/scripts/verify-axon.sh cli --label wait-timeout -- do @tab:1 'wait "Never Appears" --timeout 500'`. Exit code `1` with an actionable one-line timeout error within ~1 second.

## Gotchas

- **Current implementation gap on `main`:** In `pkg/cdp/src/client.blood`, `Runtime.enable` and `Network.enable` are not yet sent on CDP session connect, and `.WaitText` is currently a no-op stub. Until those CDP hooks and settle loops are wired, `async-wait`, `telemetry-js`, `telemetry-net`, and `wait-timeout` will not emit the expected wait/telemetry behavior. Report the exact observed output honestly rather than weakening assertions.
- The fixture's `Trigger JS Error` fires inside a 10 ms `setTimeout` so it triggers an uncaught exception event rather than synchronously failing the click handler.
