# axon

Blazing-fast, agent-native browser & GUI driver written in [Blood](https://github.com/anomalyco/blood).

Playwright and traditional GUI drivers were built for human-authored test scripts—not AI agents. They dump 20k+ tokens of noisy DOM/AX trees, burn 5–10 LLM round-trips per simple flow, and spawn 500 MB–1.5 GB Chromium processes per session.

`axon` rebuilds browser and desktop automation from first principles for agents:

- **Two-binary architecture:** a microscopic native CLI (`axon`, `<1 ms` startup) talking over a local Unix socket (`0600`) to a persistent Blood daemon (`axond`, ~5–15 MB RSS) attached to your warm browser/desktop. `axon` auto-spawns `axond` detached on demand if it isn't already running (disable with `--no-spawn` or `AXON_NO_SPAWN=1`).
- **Cache-resident SoA snapshots + Merkle diffing:** every page/window snapshot lives in flat Structure-of-Arrays columns with a single contiguous UTF-8 string slab and bottom-up 64-bit Merkle hashes. Diffing two 5,000-node trees skips unchanged subtrees in O(1).
- **Delta-first, token-budgeted output:** actions wait for event-driven quiescence and return only `+ / - / ~` changes plus passive console/network errors—never the whole page again.
- **Triple-guarded `@refs`:** every `@b1`/`@i2` handle binds to `(gen, backend_id, structural fingerprint)` so shifted list rows fail fast instead of clicking the wrong button.
- **Batched `do` steps:** collapse multi-step form fills and guards (`if @btn:"Accept" click`) into a single CLI call and a single LLM turn.
- **Unified `Driver` effect:** pure Blood CDP driver (`pkg/cdp`) for browser tabs (`@tab:N`) and pure Blood Linux AT-SPI2 / D-Bus driver (`pkg/native`) for native desktop windows (`@win:N`) plug into the exact same core tree, differ, ref guard, and CLI (macOS AX planned).

## CLI Commands

Global options: `--socket <path>` (or `--sock <path>`, env `AXON_SOCKET` / `AXON_SOCK`), `--no-spawn` (env `AXON_NO_SPAWN=1`).

```sh
axon ping                                                                       # verify axond liveness + CDP port
axon targets                                                                    # list warm browser tabs (@tab:N) + Linux desktop windows (@win:N)
axon snap @tab:1 [--budget 800] [--collapse-nav] [--focus @ref] [--range 0:20] # pruned semantic outline + @refs
axon snap @win:1 [--budget 800]                                                 # pruned semantic outline for a Linux native desktop window
axon do @tab:1 'fill @i1 "staging"' 'click @b3'                                 # batched browser steps -> Merkle delta
axon do @win:1 'fill @i1 "hello"' 'click @b1' 'wait "Saved"'                    # batched Linux native desktop steps -> Merkle delta
axon shot @tab:1 [--out page.png] [--full-page] [--focus @ref]                  # capture PNG screenshot
axon eval @tab:1 "document.title"                                               # evaluate JS in target
axon watch @tab:1 [--timeout 5000] [--filter <pattern>]                         # watch passive events/deltas
axon shutdown                                                                   # stop axond cleanly (never auto-spawns)
```

## Workspace layout

| Path | Role | Capabilities |
|---|---|---|
| `pkg/core` | SoA snapshot arena, Merkle tree diff, guarded refs, priority token pruner, batch DSL, settle state machine, shared IPC codecs, unified `Driver` service | `caps: []` (100% pure Blood) |
| `pkg/cdp` | Pure Blood CDP wire protocol (pipe + multiplexed WebSocket) and 1-RTT isolated-world collector | `.Net`, `.Process`, `.Clock`, `.Random`, `.Scheduler` |
| `pkg/native` | Pure Blood Linux AT-SPI2 / D-Bus driver for native desktop windows (`@win:N`; macOS AX planned) | `.Net`, `.Clock`, `.Env`, `.Scheduler` |
| `apps/axond` | Persistent daemon managing warm sessions, snapshot generations, and Unix socket IPC | Host |
| `apps/axon` | Minimal native CLI client talking to `axond` (with detached auto-spawn) | Minimal socket/stdio/proc |
| `skill/SKILL.md` | Agent skill teaching the `axon` workflow | — |

## Quick check & build

```sh
export PATH="$HOME/.blood/bin:$PATH"
blood load .
blood check
blood lint
blood test
blood build axon.cli.main -o dist/axon
blood build axon.daemon.main -o dist/axond
```

## End-to-end verification (`verify-axon`)

Run the isolated real-browser and Linux native-desktop verification harness (ephemeral ports, `0600` socket, headless Chromium + local fixture app, isolated D-Bus/AT-SPI2/GTK3 Broadway fixture, preserved evidence):

```sh
# Full real-browser E2E suite (5/5 journeys + PID-exact cleanup)
.cursor/skills/verify-axon/scripts/verify-axon.sh run-suite

# Unified browser (@tab:1) + Linux native desktop (@win:1) E2E suite
.cursor/skills/verify-axon/scripts/verify-axon.sh run-native-suite

# Manual step-by-step browser harness
.cursor/skills/verify-axon/scripts/verify-axon.sh launch
.cursor/skills/verify-axon/scripts/verify-axon.sh doctor
.cursor/skills/verify-axon/scripts/verify-axon.sh cli -- ping
.cursor/skills/verify-axon/scripts/verify-axon.sh cleanup
```
