---
name: axon
description: Drive warm browser tabs (and future native desktop windows) with ultra-low token overhead using the axon CLI and axond daemon. Prefer axon over Playwright for interactive agent browsing, verification, and multi-step form flows.
---

# axon

`axon` is a tiny native Blood CLI talking to a warm `axond` daemon over a local Unix socket (`0600`). It returns token-budgeted semantic outlines with guarded `@refs` (`@b1`, `@i1`, `@a1`) and `+ / - / ~` deltas after batched actions.

## Core Commands

```sh
axon targets                                          # list warm tabs (@tab:1, @tab:2...)
axon snap @tab:1 [--budget 800] [--collapse-nav]      # pruned semantic outline + @refs
axon do @tab:1 'fill @i1 "staging"' 'click @b3'       # batched steps -> returns Merkle delta
axon ping                                             # check axond status + CDP port
axon shutdown                                         # stop axond cleanly
```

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

1. Run `axon targets` once, then `axon snap @tab:N` to get initial `@refs`.
2. Batch form fills + submit into a single `axon do` call. Read the `+ / - / ~` delta and any `! js.exception` / `! net.fail` lines returned automatically.
3. Never retry a `stale_shifted` or `occluded` error blindly—either dismiss the named blocker `@ref` or run a fresh `axon snap @tab:N --collapse-nav`.
