# opraying/reconciler

A retained-tree reconciler for MoonBit, on `native` and `js`, with no FFI. The host supplies nodes. The reconciler diffs a keyed tree and applies the smallest set of inserts, moves, and removals.

The same tree runs under the built-in mock host, a native widget host, or the DOM.

## Scripts

`./scripts/ci.sh` is the gate: check, test, pack, and a consumer smoke test, on both `native` and `js`. Commands and invariants are in `AGENTS.md`.

## Design

Children are matched by key. A rotation moves the one node that is out of order and leaves the others in place. A prop that did not change is not written again. Each reactive effect belongs to a per-node owner from `opraying/reactive` and is disposed when the node is unmounted or replaced.

## Example

The tests mount a list and reconcile a new order. One move updates the host:

```moonbit
let mock = @Reconciler.MockHost::new()
let host = mock.to_reconciler_host()
let item = fn(k, label) {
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
    item("b", "B"),
    item("a", "A"),
  ]),
)
tree.dispose()
```

This fragment is the shape of `Reconciler/reconciler_test.mbt`.

## Host contract

A host creates a node, sets a prop, inserts a child, and removes one. It does not know why the tree changed. Virtual rows and portaled nodes are host flags on that same contract, so a long list does not materialize every row.

## License

Apache-2.0. Copyright the opraying contributors.
