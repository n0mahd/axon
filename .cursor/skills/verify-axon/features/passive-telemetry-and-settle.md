# Passive telemetry and settle

Passive telemetry and settle automatically surface uncaught JavaScript exceptions (`! js.exception`) and failed HTTP responses (`! net.http`) in action and `watch` output, and wait for asynchronous UI updates (`wait "<text>" --timeout <ms>`) to quiesce before returning a delta.

## Sub-features

- `telemetry-js-exception` captures an uncaught page error and appends `! js.exception` to the `axon do` response.
- `telemetry-net-http` captures an HTTP 5xx fetch (`/api/fail`) and appends `! net.http: 500 ...` to the `axon do` response.
- `telemetry-watch` streams or polls passive telemetry events with `axon watch <target> --timeout <ms>`.
- `settle-wait-text` waits for delayed async text (`Async payload ready`, 400 ms delay) within `--timeout 3000` and includes it in the post-action delta.
- `settle-wait-timeout` fails fast with `wait_timeout` when waited text never appears.

## How to get to it (user POV)

- Run `axon do @tab:1 'click <@async_btn>' 'wait "Async payload ready" --timeout 3000'` in a terminal.
- Run `axon do @tab:1 'click <@js_err_btn>'` or `axon do @tab:1 'click <@net_err_btn>'` in a terminal and inspect the `!` telemetry lines in stdout.
- Run `axon watch @tab:1 --timeout 300` in a terminal to observe passive telemetry without issuing an action.

## Driving it with verify-axon

Preconditions:

- Isolated stack is healthy (`verify-axon.sh doctor` exits `0`).
- Fresh `axon snap @tab:1 --collapse-nav` has been captured to obtain `<ASYNC_BTN>` (`Trigger Async Reveal`), `<JS_ERR_BTN>` (`Trigger JS Error`), and `<NET_ERR_BTN>` (`Trigger Failing Request`).

- **Async wait reveal.** Click `Trigger Async Reveal` and wait for the 400 ms delayed text. Run `.cursor/skills/verify-axon/scripts/verify-axon.sh cli --label async-wait -- do @tab:1 'click <ASYNC_BTN>' 'wait "Async payload ready" --timeout 3000'`. Exit code `0` and the returned delta contains `~ alert @m2 "Async payload ready"`.
- **Wait timeout.** Wait for text that never appears with a short timeout. Run `.cursor/skills/verify-axon/scripts/verify-axon.sh cli --label wait-timeout -- do @tab:1 'wait "Never appears" --timeout 200'`. Exit code `1` with `err step 1/1 (wait_timeout): timed out after 200ms waiting for text "Never appears"`.
- **JS exception telemetry.** Click `Trigger JS Error`. Run `.cursor/skills/verify-axon/scripts/verify-axon.sh cli --label telemetry-js -- do @tab:1 'click <JS_ERR_BTN>'`. Exit code `0` and stdout includes `! js.exception: Error: axon-verify-js-error`.
- **Network failure telemetry.** Click `Trigger Failing Request` (which fetches `/api/fail` returning HTTP 500). Run `.cursor/skills/verify-axon/scripts/verify-axon.sh cli --label telemetry-net -- do @tab:1 'click <NET_ERR_BTN>'`. Exit code `0` and stdout includes `~ alert @m2 "Network status: 500"` and `! net.http: 500 http://127.0.0.1:<FIXTURE_PORT>/api/fail`.
- **Watch telemetry.** Poll for queued/live telemetry events. Run `.cursor/skills/verify-axon/scripts/verify-axon.sh cli --label watch -- watch @tab:1 --timeout 300`. Exit code `0` and stdout prints any matching `!` events or `= no events (300ms)`.

## Gotchas

- The fixture's `Trigger JS Error` fires inside a 10 ms `setTimeout` so it triggers an uncaught exception event rather than synchronously failing the click handler.
- Telemetry events drained by `axon do` are cleared from the warm session queue, so a subsequent `axon watch` only prints new events that arrive during its `--timeout` window (or `= no events (<ms>ms)`).
