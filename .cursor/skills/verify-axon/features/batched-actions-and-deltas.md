# Batched actions and deltas

Batched actions let an agent collapse multi-step browser interactions (filling inputs, selecting options, clicking submit, pressing keys, scrolling, and conditional guards) into a single `axon do` CLI call and receive only the compact `+ / - / ~` Merkle delta of what changed.

## Sub-features

- `do-fill-click` fills a text input and clicks a submit button in one `axon do` call, returning a compact delta.
- `do-select-press` updates a `<select>` control and dispatches keyboard events (`press Enter` / `press Escape`).
- `do-scroll` scrolls the viewport vertically (`scroll 400` / `scroll -400`) and reports updated scroll position.
- `do-conditional-guard` runs `if @ref click` to click an element only when present without failing if absent.
- `do-goto` navigates the active tab to a new URL.

## How to get to it (user POV)

- Run `axon do @tab:1 '<step1>' '<step2>' ...` in a terminal after obtaining `@refs` from `axon snap @tab:1`.

## Driving it with verify-axon

Preconditions:

- Isolated stack is healthy (`verify-axon.sh doctor` exits `0`).
- A fresh `axon snap @tab:1 --collapse-nav` has been captured so `axon daemon` holds the current snapshot generation and you know the exact `@ref` IDs for `Environment Name` (`<ENV_INPUT>`), `Access Scope` (`<SCOPE_SELECT>`), and `Create Token` (`<CREATE_BTN>`).

- **Batch fill, select, and submit.** Fill `Environment Name` with `staging`, select `write`, and click `Create Token` in one call. Run `.cursor/skills/verify-axon/scripts/verify-axon.sh cli --label do-create-token -- do @tab:1 'fill <ENV_INPUT> "staging"' 'select <SCOPE_SELECT> "write"' 'click <CREATE_BTN>'`. Exit code `0` and stdout prints `ok do (3/3) (...) -> gen:<N>` with `~` and `+` Merkle delta lines showing `Token created: staging (write, audit=off)` and `+ btn @b... "Revoke staging"`.
- **Verify persisted DOM state.** Capture a follow-up snapshot to confirm the new row and status banner persist. Run `.cursor/skills/verify-axon/scripts/verify-axon.sh cli --label snap-after-create -- snap @tab:1 --collapse-nav`. Exit code `0` and stdout includes `Token created: staging (write, audit=off)` and `Revoke staging`.
- **Conditional guard when absent.** Run `if @b999 click` alongside a scroll step. Run `.cursor/skills/verify-axon/scripts/verify-axon.sh cli --label do-guard-scroll -- do @tab:1 'if @b999 click' 'scroll 200'`. Exit code `0` (`ok do (2/2)`); `if @b999 click` skips cleanly without error when absent.

## Gotchas

- `axon do` validates `@refs` against the cached snapshot from the last `axon snap` or `axon do`. Always read `@refs` from the most recent snapshot output instead of assuming fixed numbers like `@i1` or `@b1` (inserting a table row shifts subsequent `@bN` button numbers).
- Quote step arguments with single quotes in bash when values contain double quotes (e.g. `'fill @i1 "staging"'`).
