# opraying/reconciler

Host-agnostic, zero-FFI retained-tree reconciler for MoonBit (`native` and `js`), built on `opraying/reactive`. Given a `ReconcilerHost` contract, `LiveTree` diffs keyed `SpecNode` trees using an LIS move plan, skips unchanged properties, and binds reactive `dyn_props` to per-node `@Reactive.Owner` scopes.

- **Supported targets**: `native+js`
- **Dependencies**: `opraying/reactive`

## Packages

| Package | Role |
| --- | --- |
| `opraying/reconciler/Reconciler` | Retained-tree engine (`LiveTree`, `SpecNode`, `ReconcilerHost`, `MockHost`, `TreeStats`, `RowPosition`, `FlipQuietKind`), LIS keyed diffing, incremental prop diff, per-node `@Reactive.Owner` bindings, keep-alive subtrees, portals, slots, controlled-widget guards, and auto-blur on unmount |
| `opraying/reconciler/ReconcilerKernel` | Pure kernel primitives (`MovePlan`, `lis_tail_lower_bound`, `diff_case_code`, `lifecycle_next`, `quiet_frame_check`) |

## Usage

Add `opraying/reconciler` to your `moon.mod` (and import `"opraying/reconciler/Reconciler"` in `moon.pkg`):

```json
{
  "opraying/reconciler": "0.1.8"
}
```

Mount a `SpecNode` tree onto a `ReconcilerHost` (shown here with `MockHost`), reconcile updates with minimal moves, and dispose cleanly:

```moonbit
fn main {
  let mock : @Reconciler.MockHost[String, String, String] = @Reconciler.MockHost::new()
  let host = mock.to_reconciler_host()
  let item = fn(k : String, label : String) {
    @Reconciler.SpecNode::make("item", key=k, props=[("label", label)])
  }
  let tree = @Reconciler.LiveTree::mount(
    mock.root_id(),
    host,
    @Reconciler.SpecNode::make("list", children=[
      item("a", "A"),
      item("b", "B"),
    ]),
  )
  tree.reconcile(
    @Reconciler.SpecNode::make("list", children=[
      item("b", "B2"),
      item("a", "A"),
    ]),
  )
  tree.dispose()
}
```

### Runtime Notes

- **Reactive `dyn_props` lifecycle**: Each node with `dyn_props` owns a `@Reactive.Owner` bound to the passed `graph : @Reactive.Graph`; unmounting, replacing, or calling `tree.dispose()` automatically disposes those reactive slots.
- **Controlled inputs & virtualization**: Provide `is_controlled_prop` and `is_virtual` on `ReconcilerHost::make`, and route user edits through `LiveTree::notify_controlled_change` so rejected model updates echo back to the host.

## Changelog & License

See [CHANGELOG.md](CHANGELOG.md) for release history and [LICENSE](LICENSE) (Apache-2.0). Copyright the opraying contributors.
