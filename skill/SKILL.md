---
name: axon
description: Drive warm browser tabs (and future native desktop windows) with ultra-low token overhead using the axon CLI and axond daemon. Prefer axon over Playwright for interactive agent browsing, verification, and multi-step form flows.
---

# axon

`axon` is a tiny native Blood CLI talking to a warm `axond` daemon over a local Unix socket (`0600`). It returns token-budgeted semantic outlines with guarded `@refs` (`@b1`, `@i1`, `@a1`) and `+ / - / ~` deltas after batched actions.

If `axond` is not yet running, `axon` automatically spawns it detached in the background (looking up `AXON_DAEMON_BIN`, a sibling `axond` next to `axon`, or `axond` on `PATH`), forwarding `--sock` and `AXON_CDP_PORT`. Pass `--no-spawn` or set `AXON_NO_SPAWN=1` to disable auto-spawn (`axon shutdown` never auto-spawns).

## Core Commands

```sh
axon targets                                                                       # list warm tabs (@tab:1, @tab:2...)
axon snap @tab:1 [--budget 800] [--collapse-nav] [--focus @ref] [--range 0:20]    # pruned semantic outline + @refs
axon do @tab:1 'fill @i1 "staging"' 'click @b3'                                    # batched steps -> returns Merkle delta
axon shot @tab:1 [--out page.png] [--full-page] [--focus @ref]                     # capture PNG screenshot
axon eval @tab:1 "document.title"                                                  # evaluate JS expression in target
axon watch @tab:1 [--timeout 5000] [--filter <pattern>]                            # wait for passive events/deltas
axon ping                                                                          # check axond status + CDP port
axon shutdown                                                                      # stop axond cleanly
```

Global flags: `--socket <path>` (alias `--sock <path>`, env `AXON_SOCKET` / `AXON_SOCK`), `--no-spawn` (env `AXON_NO_SPAWN=1`).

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

## Workflow Rules

1. Run `axon targets` once, then `axon snap @tab:N` to get initial `@refs` (use `--focus @ref` to inspect a subtree and `--range start:end` to paginate long lists).
2. Batch form fills + submit into a single `axon do` call. Read the `+ / - / ~` delta and any `! js.exception` / `! net.fail` lines returned automatically.
3. Use `axon shot`, `axon eval`, or `axon watch` only when visual proof, custom JS inspection, or passive event waiting is actually needed.
4. Never retry a `stale_shifted` or `occluded` error blindly—either dismiss the named blocker `@ref` or run a fresh `axon snap @tab:N --collapse-nav`.
5. For end-to-end verification against a real isolated headless Chromium browser and fixture app, use the repo's `verify-axon` skill (`.cursor/skills/verify-axon/scripts/verify-axon.sh launch` -> `doctor` -> `cli` -> `cleanup`).
