# `mbt-reconciler` (`opraying/reconciler`)

Host-agnostic, zero-FFI retained-tree reconciler for MoonBit (`supported_targets = "native+js"`), designed to be shared across `opraying/ui` (`UiDom`), `opraying/ui-native`, and `holt` (`RingCore[D]` / `CoLayerSession[D]`).

Architecture & reference evaluation (`@effect/ui-native` Fabric, `NSH`, `Holt`, `Effect AppKit`, `incr.mbt`): see `mbt-platforms/mbt-reconciler/DESIGN.md`.

## Capabilities

- **Generic `[Node, Kind, Prop, Ev]` Mirror Tree** (`LiveTree`)
- **LIS Keyed Child Reconciliation** (via `opraying/reactive` `longest_increasing_subsequence` — minimal `insert_before` moves)
- **Zero-Clobber Static + Reactive Prop Diffing** (per-node `@Reactive.Owner` `dyn_props` never clobbered by static `reconcile`, disposed cleanly on unmount)
- **Coalesced Frame Patch Queue** (`auto_flush=false` + `flush_patches()` merges burst signal writes per `(node, prop_key)` into a single `begin_commit`..`end_commit` frame pass)
- **In-Place Container Elision** (`is_virtual` skips host node allocation for pure-layout wrappers and reparents live children in-place on `virtual <-> materialized` transitions without losing child identity or focus)
- **`keep_alive` Subtree Parking** (`Owner::park`/`unpark` pauses effects offscreen, auto-blurs focused descendants, detaches without `destroy`, revives with exact host node ID, and supports `evict_kept(key)`)
- **Controlled-Widget Guard** (`notify_controlled_change` with `wanted`/`actual`/`syncing` echo-back)
- **Focus Tracking & Auto-Blur on Unmount/Park** (`set_focused` + `blur_if_inside`)
- **Named Slots & Portal Overlays** (`SpecNode.slot` → `ReconcilerHost.insert_slot`; `SpecNode.portal_target` redirects physical mounting while preserving logical lifecycle — including nested portal detach/re-attach across `keep_alive` park/revive)
- **Imperative Ref Registry & Reactive Row Position** (`SpecNode.ref_name` → `LiveTree::node_by_ref`; `LiveTree::row_position` lazily provides batched `RowPosition` `index`/`count` signals)
- **Deterministic Focus Ring (`tab_index`) & Lifecycle Teardown (`on_mount`)** (`LiveTree::focus_order()` sorts positive ranks before `0`, skips negative/elided/parked nodes; `on_mount` runs bottom-up on materialization, survives `keep_alive` park/revive, and cleans up on unmount/elision/eviction/dispose)
- **Tree Diagnostics (`TreeStats`)** (`LiveTree::stats()` reports live, materialized, virtual, kept, refs, pending patches, and active reactive owners)
- **Stable Event Trampoline** (`LiveTree::dispatch_event` swaps handlers in O(1) without re-registering OS listeners when event names are unchanged)
- **Built-in `MockHost`** for deterministic, zero-FFI unit, 1,000-row scaling, & 200-step randomized stress testing on both `--target native` and `--target js` (`19/19` tests across 4 build matrices)
- **Optional `O(1)` Node Index (`node_id`) & Unified `begin_commit`/`end_commit` Framing** (keeps `Node : Eq` without `Hash`, enables `O(1)` host lookup when `node_id` is supplied, and wraps `auto_flush=true` `dyn_props` + controlled echo-back inside `begin_commit`/`end_commit`)
