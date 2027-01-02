# Guarded refs and occlusion

Guarded refs protect agents from clicking the wrong control when a page shifts or a modal covers the target, returning fast, actionable one-line errors (`unknown_ref`, `stale_shifted`, `occluded`) instead of silently mis-clicking or hanging.

## Sub-features

- `ref-unknown` fails fast when an `@ref` does not exist in the current snapshot generation.
- `ref-occluded` detects when a modal or overlay covers an interactive control and refuses to click unless `--force` is passed or the blocker is dismissed.
- `ref-dismiss-and-retry` clears a blocking modal (`Dismiss Modal`) and then completes the previously blocked action cleanly.
- `ref-stale-shifted` rejects a click when a table row shifts out from under a previously captured `@ref`.

## How to get to it (user POV)

- Run `axon do @tab:1 'click <@ref>'` against a missing, occluded, or shifted `@ref`.
- Dismiss the blocking modal via `axon do @tab:1 'click <@dismiss_ref>'` or override occlusion via `axon do @tab:1 'click <@ref> --force'`.

## Driving it with verify-axon

Preconditions:

- Isolated stack is healthy (`verify-axon.sh doctor` exits `0`).
- Initial `axon snap @tab:1` has been captured to obtain `<OPEN_MODAL_BTN>`, `<CREATE_BTN>`, `<PREPEND_BTN>`, and `<REVOKE_PROD_BTN>`.

- **Trigger modal occlusion.** Open the blocking modal overlay. Run `.cursor/skills/verify-axon/scripts/verify-axon.sh cli --label open-modal -- do @tab:1 'click <OPEN_MODAL_BTN>'` followed by `.cursor/skills/verify-axon/scripts/verify-axon.sh cli --label snap-modal -- snap @tab:1 --budget 300 --collapse-nav`. The snapshot shows `dialog @d1 "Blocking Confirmation Modal"`, `Dismiss Modal` (`<DISMISS_BTN>`), and marks `Create Token` with `[occluded]`.
- **Visual proof of occlusion.** Capture the modal overlay with native `axon shot`. Run `.cursor/skills/verify-axon/scripts/verify-axon.sh cli --label shot-modal -- shot @tab:1 --out "$EVIDENCE_DIR/modal-occluded.png"`. A valid PNG (>10 KB) is saved showing `Blocking Modal Active` over the dimmed workbench.
- **Occluded click blocked.** Attempt to click the occluded `Create Token` button without `--force`. Run `.cursor/skills/verify-axon/scripts/verify-axon.sh cli --label click-occluded -- do @tab:1 'click <CREATE_BTN>'`. Exit code `1` and stderr prints `err occluded <CREATE_BTN> blocked by @d1 "Blocking Confirmation Modal" (dismiss @d1 or pass --force)`.
- **Dismiss modal and recover.** Click `Dismiss Modal` and confirm the overlay disappears. Run `.cursor/skills/verify-axon/scripts/verify-axon.sh cli --label dismiss-modal -- do @tab:1 'click <DISMISS_BTN>'`. Exit code `0` and delta shows `Modal dismissed`; a follow-up `snap @tab:1 --collapse-nav` confirms `[occluded]` is cleared from `Create Token`.
- **Stale and unknown ref rejection.** Attempt to click the dismissed modal's `<DISMISS_BTN>` and a nonexistent ref `@b9999`. Both commands exit `1` immediately with `err step 1/1 (unknown_ref): ref <@ref> not found in snapshot gen:<N>`.

## Gotchas

- `axon daemon` refreshes its cached snapshot after every successful `axon do` and matches shifted table rows by stable row keys when still present in the DOM; removing a control (such as dismissing the modal) invalidates its `@ref` immediately so reuse fails fast with `unknown_ref`.
- Do not blindly pass `--force` to bypass occlusion; prefer dismissing the named blocker ref (`@d1`) first so the user-visible flow matches real interaction.
