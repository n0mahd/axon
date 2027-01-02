---
name: axon
description: Drive warm browser tabs (@tab:N) and Linux native desktop windows (@win:N via AT-SPI2) with ultra-low token overhead using the single-binary axon CLI (with built-in auto-starting axon daemon). Prefer axon over Playwright for interactive agent browsing, desktop GUI flows, verification, and multi-step form flows.
---

# axon

`axon` is a single ~1.1 MB native Blood binary combining a `<1 ms` CLI fast path with a built-in warm daemon (`axon daemon`) over a local Unix socket (`0600`). It returns token-budgeted semantic outlines with guarded `@refs` (`@b1`, `@i1`, `@a1`) and `+ / - / ~` deltas after batched actions.

If `axon daemon` is not yet running, `axon` automatically self-spawns itself (`axon daemon --socket ...`) detached in the background (using `AXON_BIN`, `/proc/self/exe`, `argv[0]`, or `axon` on `PATH`), forwarding `--socket`, `--cdp-port` (`AXON_CDP_PORT`), and `--cdp-host` (`AXON_CDP_HOST`). Pass `--no-spawn` or set `AXON_NO_SPAWN=1` to disable auto-spawn (`axon shutdown` and `axon daemon` never auto-spawn).

## Core Commands

```sh
axon daemon [--socket <path>] [--cdp-port 9222] [--cdp-host 127.0.0.1]            # run daemon explicitly (optional; auto-starts on demand)
axon targets                                                                       # list warm tabs (@tab:1...) and Linux native windows (@win:1...)
axon snap @tab:1 [--budget 800] [--collapse-nav] [--focus @ref] [--range 0:20]    # pruned semantic outline + @refs (browser)
axon snap @win:1 [--budget 800] [--focus @ref] [--range 0:20]                      # pruned semantic outline + @refs (Linux native window)
axon do @tab:1 'fill @i1 "staging"' 'click @b3'                                    # batched browser steps -> returns Merkle delta
axon do @win:1 'fill @i1 "hello"' 'click @b1' 'wait "Saved"'                       # batched Linux native steps -> returns Merkle delta
axon shot @tab:1 [--out page.png] [--full-page] [--focus @ref]                     # capture PNG screenshot
axon eval @tab:1 "document.title"                                                  # evaluate JS expression in target
axon watch @tab:1 [--timeout 5000] [--filter <pattern>]                            # wait for passive events/deltas
axon ping                                                                          # check daemon status + CDP port
axon shutdown                                                                      # stop daemon cleanly
```

Global flags: `--socket <path>` (alias `--sock <path>`, env `AXON_SOCKET` / `AXON_SOCK`), `--cdp-port <port>` (env `AXON_CDP_PORT`), `--cdp-host <host>` (env `AXON_CDP_HOST`), `--no-spawn` (env `AXON_NO_SPAWN=1`).

## Batch `do` Verbs

Collapse deterministic multi-step flows into **one** `axon do` call to save LLM turns:

- `goto <url>`
- `click <@ref> [--force]`
- `fill <@ref> "<value>"`
- `select <@ref> "<value>"`
- `press <Key>` (e.g. `Enter`, `Escape`, `Tab`)
- `scroll <dy>` (pixels, e.g. `400` or `-400`)
- `if <@ref> click` (optional guard, e.g. dismiss cookie banner if present)
- `wait "<text>" [--timeout 3000]`

On Linux native `@win:N` targets (AT-SPI2 / D-Bus), `axon do` supports `click`, `fill`, `if @ref click`, and `wait`. Browser-only verbs (`goto`, `select`, `press`, `scroll`) fail fast with `unsupported_native_step`.

## Workflow Rules

1. Run `axon targets` once, then `axon snap @tab:N` (or `axon snap @win:N` for a Linux native desktop window) to get initial `@refs` (use `--focus @ref` to inspect a subtree and `--range start:end` to paginate long lists).
2. Batch form fills + submit into a single `axon do` call. Read the `+ / - / ~` delta and any `! js.exception` / `! net.fail` lines returned automatically.
3. Use `axon shot`, `axon eval`, or `axon watch` only when visual proof, custom JS inspection, or passive event waiting is actually needed.
4. Never retry a `stale_shifted`, `stale_gone`, or `occluded` error blindly—either dismiss the named blocker `@ref` or run a fresh `axon snap @tab:N --collapse-nav` / `axon snap @win:N`.
5. For end-to-end verification against real isolated headless Chromium and Linux GTK3/AT-SPI2 desktop targets, use the repo's `verify-axon` skill (`.cursor/skills/verify-axon/scripts/verify-axon.sh run-suite` and `run-native-suite`).
