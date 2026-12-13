# opraying/reconciler — Consumer Guide

## Architecture

`opraying/reconciler` separates declarative `SpecNode` descriptions from imperative host mutations via `ReconcilerHost`. `LiveTree` maintains retained host node handles, computes LIS-minimal child reorderings over keys, diffs static `props` per node, runs `dyn_props` inside per-node `@Reactive.Owner` scopes, and supports portals, named slots, keep-alive subtrees, and focus tracking.

## Packages

- `opraying/reconciler/Reconciler` — `LiveTree`, `SpecNode`, `ReconcilerHost`, `MockHost`, `TreeStats`, `RowPosition`, `FlipQuietKind`, `classify_flip_quiet`, `classify_spec_flip_quiet`, `is_quiet_frame`
- `opraying/reconciler/ReconcilerKernel` — Low-level LIS and lifecycle math (`MovePlan`, `lis_tail_lower_bound`, `diff_case_code`, `lifecycle_next`, `quiet_frame_check`)

## Common Usage Patterns

```moonbit
// 1. Keyed diffing + disposal with ReconcilerHost / MockHost
let mock : @Reconciler.MockHost[String, String, Unit] = @Reconciler.MockHost::new()
let tree = @Reconciler.LiveTree::mount(
  mock.root_id(),
  mock.to_reconciler_host(),
  @Reconciler.SpecNode::make("list", children=[
    @Reconciler.SpecNode::make("row", key="1", props=[("text", "First")]),
    @Reconciler.SpecNode::make("row", key="2", props=[("text", "Second")]),
  ]),
)
tree.reconcile(
  @Reconciler.SpecNode::make("list", children=[
    @Reconciler.SpecNode::make("row", key="2", props=[("text", "Second")]),
    @Reconciler.SpecNode::make("row", key="1", props=[("text", "First")]),
  ]),
)
tree.dispose()

// 2. Fine-grained reactive props without full tree reconciliation
let g = @Reactive.Graph::new()
let sig = g.signal("init")
let reactive_tree = @Reconciler.LiveTree::mount(
  mock.root_id(),
  mock.to_reconciler_host(),
  @Reconciler.SpecNode::make("label", dyn_props=[("text", fn() { Some(sig.get()) })]),
  graph=g,
)
ignore(sig.set("updated"))
reactive_tree.dispose()
```

## Consumer Invariants & Pitfalls

- **Always call `tree.dispose()`**: Retained nodes, `on_mount` cleanups, and `@Reactive.Owner` slots remain alive in `LiveTree` and `@Reactive.Graph` until `dispose()` runs.
- **Key dynamic sibling lists**: Unkeyed siblings are matched positionally; omitting `key` on reordered lists causes prop thrashing or node recreation instead of minimal LIS moves.
- **Flush deferred patches when `auto_flush=false`**: If you mount with `LiveTree::mount(..., auto_flush=false)`, signal writes queue patches until you call `tree.flush_patches()`.
- **Guard controlled props**: For controlled widgets (e.g. text inputs), implement `is_controlled_prop` on `ReconcilerHost::make` and dispatch host edits via `tree.notify_controlled_change(node, prop, candidate, update_model)` so rejected edits restore the authoritative prop.
