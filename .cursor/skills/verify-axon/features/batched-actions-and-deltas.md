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
- A fresh `axon snap @tab:1` has been captured so `axond` holds the current snapshot generation and you know the exact `@ref` IDs for `Environment Name` (`<ENV_INPUT>`), `Create Token` (`<CREATE_BTN>`), and `Open Modal` (`<OPEN_MODAL_BTN>`).

- **Batch fill and submit.** Fill `Environment Name` with `staging` and click `Create Token` in one call. Run `.cursor/skills/verify-axon/scripts/verify-axon.sh cli --label do-create-token -- do @tab:1 'fill <ENV_INPUT> "staging"' 'click <CREATE_BTN>'`. Exit code `0` and stdout prints `ok do (2/2)` with a `+` / `~` delta showing `Token created: staging` and a new `staging` row.
- **Verify persisted DOM state.** Capture a follow-up snapshot to confirm the new row and status banner persist. Run `.cursor/skills/verify-axon/scripts/verify-axon.sh cli --label snap-after-create -- snap @tab:1 --collapse-nav`. Exit code `0` and stdout includes `Token created: staging` and `Revoke staging`.
- **Conditional guard when absent.** Run `if @b999 click` alongside a scroll step. Run `.cursor/skills/verify-axon/scripts/verify-axon.sh cli --label do-guard-scroll -- do @tab:1 'if @b999 click' 'scroll 300'`. Exit code `0` (`if @b999 click` does not error when absent).
- **Visual proof.** Capture the updated workbench showing the created token row. Run `.cursor/skills/verify-axon/scripts/verify-axon.sh capture-cdp-shot after-batch-create.png`. The PNG shows `Token created: staging` in the status banner and the `staging` row in the table.

## Gotchas

- `axon do` validates `@refs` against the cached snapshot from the last `axon snap` or `axon do`. Always read `@refs` from the most recent snapshot output instead of assuming fixed numbers like `@i1` or `@b1`.
- Currently `select <@ref> "<value>"` in `pkg/cdp/src/client.blood` clicks the element and calls `Input.insertText`; native HTML `<select>` dropdowns in headless Chromium may require keyboard navigation or direct value selection if `insertText` does not change `select.value`. Verify the resulting status banner after `select` rather than trusting exit code `0` alone.
- Quote step arguments with single quotes in bash when values contain double quotes (e.g. `'fill @i1 "staging"'`).
