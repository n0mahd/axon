# Native desktop windows

Native desktop windows let an agent discover, snapshot, and drive Linux desktop applications (`@win:N`) over AT-SPI2 / D-Bus through the exact same `axon daemon`, SoA snapshot outline, Merkle diff, and triple-guarded `@ref` pipeline used for browser tabs (`@tab:N`).

## Sub-features

- `native-targets` enumerates accessible Linux desktop windows (`@win:1`, `@win:2`, ...) alongside warm browser tabs (`@tab:1`, ...) in a single `axon targets` call.
- `native-snap` captures a token-budgeted semantic outline of `@win:1` with guarded `@refs` (`@iN`, `@bN`, text labels).
- `native-do-batch` executes batched native steps (`fill`, `click`, `if @ref click`, `wait "<text>"`) and returns compact `+ / - / ~` Merkle deltas.
- `native-stale-gone` fails fast with `stale_gone` when a guarded `@ref` disappears mid-batch before a subsequent step acts on it.
- `native-unsupported-verb` fails fast with `unsupported_native_step` when a browser-only verb (`goto`, `select`, `press`, `scroll`) is sent to a `@win:N` target.
- `unified-tab-and-win` proves a single `axon daemon` instance serves both `@tab:1` (Chromium CDP) and `@win:1` (Linux AT-SPI2) side by side without restarting or colliding.

## How to get to it (user POV)

- Run `axon targets` in a terminal to see both warm browser tabs (`@tab:N`) and Linux native desktop windows (`@win:N`).
- Run `axon snap @win:1` in a terminal to capture a native window's semantic outline and `@refs`.
- Run `axon do @win:1 'fill @i1 "hello"' 'click @b1' 'wait "Applied: hello"'` in a terminal to execute batched native desktop actions and receive a Merkle delta.
- Run `RUN_ID=<id> .cursor/skills/verify-axon/scripts/verify-axon.sh run-native-suite` to run the isolated end-to-end native + browser verification stack automatically.

## Driving it with verify-axon

Preconditions:

- Isolated unified native + browser stack launched by `.cursor/skills/verify-axon/scripts/verify-axon.sh run-native-suite` (private `dbus-daemon --session`, `at-spi2-registryd`, `broadwayd`, `native-gtk-fixture.py`, `fixture-server.py`, headless Chromium, and one `dist/axon daemon` on a `0600` Unix socket).
- `AT_SPI_BUS_ADDRESS` points at the isolated session bus socket so host desktop sessions are untouched.

- **Unified target discovery.** List both browser and native desktop targets from one `axon daemon` instance. Run `.cursor/skills/verify-axon/scripts/verify-axon.sh cli --label n1-targets -- targets`. Exit code `0` and stdout contains both `@tab:1` (`Axon Verification Workbench`) and `@win:1` (`Axon Native Verification Fixture`, `atspi://...`).
- **Native window snapshot.** Capture the GTK3 fixture window outline. Run `.cursor/skills/verify-axon/scripts/verify-axon.sh cli --label n2-snap-win -- snap @win:1`. Exit code `0` and stdout includes the text input (`@iN`), `Apply Note` button (`@bN`), `Remove Action` button (`@bN`), and initial `Status: ready` label.
- **Batched native fill, click, and wait.** Fill the entry, click `Apply Note`, and wait for the updated label in one batch. Run `.cursor/skills/verify-axon/scripts/verify-axon.sh cli --label n3-do-batch -- do @win:1 'fill <@iN> "hello native"' 'click <@bApply>' 'wait "Applied: hello native" --timeout 3000'`. Exit code `0`, stdout prints `ok do (3/3)` and a Merkle delta containing `Applied: hello native`.
- **Live `stale_gone` guard.** Remove the action button and immediately attempt to click its now-gone `@ref` in the same batch. Run `.cursor/skills/verify-axon/scripts/verify-axon.sh cli --label n4-stale-gone -- do @win:1 'click <@bRemove>' 'click <@bApply>'`. Exit code `1` and stderr prints `stale_gone`.
- **Unsupported browser-only verb rejection.** Attempt `goto` on `@win:1`. Run `.cursor/skills/verify-axon/scripts/verify-axon.sh cli --label n5-unsupported-goto -- do @win:1 'goto http://127.0.0.1/'`. Exit code `1` and stderr prints `unsupported_native_step`.
- **Side-by-side browser snapshot.** Confirm the same `axon daemon` instance still drives Chromium cleanly. Run `.cursor/skills/verify-axon/scripts/verify-axon.sh cli --label n6-snap-tab -- snap @tab:1 --collapse-nav`. Exit code `0` and stdout contains `Axon Verification Workbench`.

## Gotchas

- Headless hosts without a running X11/Wayland compositor require `GDK_BACKEND=broadway` (`broadwayd`) plus an isolated `dbus-daemon --session` and `/usr/lib/at-spi2-registryd` with `GTK_A11Y=atspi` and `NO_AT_BRIDGE=0`; `verify-axon.sh run-native-suite` wires this up automatically and tears down every PID in an `EXIT` trap.
- `stale_gone` is triggered when a widget disappears between the snapshot that minted the `@ref` and the live verification before executing a step (for example, step 1 removes a button and step 2 in the same batch clicks that removed button). After a fresh `axon snap @win:1`, the removed button's old `@ref` returns `unknown_ref`.
- Native `@win:N` targets currently support `click`, `fill`, `if @ref click`, and `wait` on Linux via AT-SPI2 / D-Bus; `goto`, `select`, `press`, and `scroll` return `unsupported_native_step`, and macOS AX support is planned.
