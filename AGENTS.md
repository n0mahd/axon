# axon — Agent & Contributor Guide

## Architecture Invariants

1. **`pkg/core` stays 100% pure (`caps: []`).** Never add filesystem, network, process, or FFI dependencies to `pkg/core`. All browser/OS I/O enters through the `axon.core.Driver` service so every optimization (SoA layout, Merkle diffing, ref validation, token budgeting, batch execution, settle state machine) stays deterministically testable in milliseconds with `FakeDriver`.
2. **SoA + flat slab discipline:** Snapshot trees live in contiguous columnar `Vec`s with integer node indices (`u32`, `NONE = 0xFFFF_FFFF`) and a single contiguous UTF-8 byte slab. Avoid pointer-heavy recursive AST allocations on the hot path.
3. **Token-minimal output:** Never emit verbose JSON when the compact indented outline or `+ / - / ~` delta suffices. Keep `--budget` respected cleanly in document order.
4. **Fail fast with diagnostics:** Stale refs, occluded elements, missing iframes, and quiescence timeouts must return actionable one-line errors rather than hanging.
5. **Single binary + thin CLI fast path:** `apps/axon` builds one `axon` binary with an isolated `daemon` module (`apps/axon/src/daemon.blood`) for `axon daemon`. Normal CLI commands (`ping`, `targets`, `snap`, `do`, `shot`, `eval`, `watch`, `shutdown`) must never initialize CDP, D-Bus, or daemon state, and `apps/axon` must never pull in image libraries.

## Blood Toolchain Commands

```sh
export PATH="$HOME/.blood/bin:$PATH"
blood load .          # bind checkout once
blood test            # fast incremental tests
blood check           # full type + ownership check
blood lint            # static checks
blood build axon.main -o dist/axon
```
