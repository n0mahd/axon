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

- **Unknown ref rejection.** Attempt to click a nonexistent ref. Run `.cursor/skills/verify-axon/scripts/verify-axon.sh cli --label ref-unknown -- do @tab:1 'click @b9999'`. Exit code `1` and stderr prints `err step 1/1 (unknown_ref): ref @b9999 not found in snapshot gen:<N>`.
- **Trigger modal occlusion.** Open the blocking modal overlay. Run `.cursor/skills/verify-axon/scripts/verify-axon.sh cli --label open-modal -- do @tab:1 'click <OPEN_MODAL_BTN>'` followed by `.cursor/skills/verify-axon/scripts/verify-axon.sh cli --label snap-modal -- snap @tab:1 --collapse-nav`. The snapshot shows `Blocking Confirmation Modal`, `Dismiss Modal` (`<DISMISS_BTN>`), and flags `Create Token` as occluded.
- **Occluded click blocked.** Attempt to click the occluded `Create Token` button without `--force`. Run `.cursor/skills/verify-axon/scripts/verify-axon.sh cli --label click-occluded -- do @tab:1 'click <CREATE_BTN_UNDER_MODAL>'`. Exit code `1` and stderr reports a `ref_guard` occlusion error rather than submitting the form.
- **Dismiss modal and recover.** Click `Dismiss Modal` and confirm the overlay disappears. Run `.cursor/skills/verify-axon/scripts/verify-axon.sh cli --label dismiss-modal -- do @tab:1 'click <DISMISS_BTN>'`. Exit code `0` and delta shows `Modal dismissed`.
- **Row-shift check.** Prepend a row (`click <PREPEND_BTN>`) so `Revoke production` shifts down in the table, then inspect the updated snapshot (`snap @tab:1 --collapse-nav`) to verify row keys (`row-shifted-1`, `row-prod`) and guarded ref behavior.
- **Visual proof.** Capture a screenshot while the modal is open (`verify-axon.sh capture-cdp-shot modal-occluded.png`) and after dismissal (`verify-axon.sh capture-cdp-shot modal-dismissed.png`).

## Gotchas

- `axond` currently updates its cached snapshot after every successful `axon do`. To test `stale_shifted` across an external DOM mutation, trigger the mutation via the page (or a separate step) before `axond` refreshes the snapshot, and verify whether `exec_step` re-validates against live DOM coordinates vs the cached snapshot.
- Do not blindly pass `--force` to bypass occlusion; prefer dismissing the named blocker ref first so the user-visible flow matches real interaction.
