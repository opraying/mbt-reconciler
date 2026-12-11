///|
test "keep_alive revive with reused SpecNode object unparks dyn_props owner" {
  let g = @Reactive.Graph::new()
  let tick = g.signal("t0")
  let mock : @Reconciler.MockHost[String, String, Unit] = @Reconciler.MockHost::new()
  // The exact same SpecNode object is reused across park/revive (memoised
  // VDOM, e.g. a hoisted tab spec). `physical_equal` fast paths must not
  // leave the subtree's dyn-prop owners parked forever.
  let tab_a = @Reconciler.SpecNode::make(
    "tab",
    key="a",
    keep_alive=true,
    dyn_props=[("tick", fn() { Some(tick.get()) })],
    children=[
      @Reconciler.SpecNode::make("leaf", key="leaf", dyn_props=[
        ("tick", fn() { Some(tick.get()) }),
      ]),
    ],
  )
  let tab_b = @Reconciler.SpecNode::make("tab", key="b", props=[("name", "B")])
  let tree = @Reconciler.LiveTree::mount(
    mock.root_id(),
    mock.to_reconciler_host(),
    @Reconciler.SpecNode::make("tabs", children=[tab_a]),
    graph=g,
  )
  let tabs_id = tree.root_node().unwrap()
  let tab_a_id = mock.children_of(tabs_id)[0]
  let leaf_id = mock.children_of(tab_a_id)[0]
  assert_eq(mock.prop_of(tab_a_id, "tick"), Some("t0"))
  assert_eq(mock.prop_of(leaf_id, "tick"), Some("t0"))

  // Park tab A, then change the signal while parked.
  tree.reconcile(@Reconciler.SpecNode::make("tabs", children=[tab_b]))
  assert_eq(tree.kept_count(), 1)
  ignore(tick.set("t1"))
  assert_eq(mock.prop_of(tab_a_id, "tick"), Some("t0"))

  // Revive with the reused spec object: parked updates must flush to BOTH
  // the revived node and its (also reused, physically-equal) child.
  tree.reconcile(@Reconciler.SpecNode::make("tabs", children=[tab_a]))
  assert_eq(mock.children_of(tabs_id), [tab_a_id])
  assert_eq(mock.children_of(tab_a_id), [leaf_id])
  assert_eq(mock.prop_of(tab_a_id, "tick"), Some("t1"))
  assert_eq(mock.prop_of(leaf_id, "tick"), Some("t1"))

  // And dyn_props must stay live after revive (not parked forever).
  ignore(tick.set("t2"))
  assert_eq(mock.prop_of(tab_a_id, "tick"), Some("t2"))
  assert_eq(mock.prop_of(leaf_id, "tick"), Some("t2"))
  tree.dispose()
  assert_eq(mock.live_node_count(), 0)
}

///|
test "evict_kept finds nested parked keep_alive inside a parked subtree" {
  let g = @Reactive.Graph::new()
  let mock : @Reconciler.MockHost[String, String, Unit] = @Reconciler.MockHost::new()
  let inner = @Reconciler.SpecNode::make(
    "inner",
    key="inner",
    keep_alive=true,
    props=[("x", "1")],
  )
  let outer = @Reconciler.SpecNode::make(
    "outer",
    key="outer",
    keep_alive=true,
    children=[inner],
  )
  let tree = @Reconciler.LiveTree::mount(
    mock.root_id(),
    mock.to_reconciler_host(),
    @Reconciler.SpecNode::make("tabs", children=[outer]),
    graph=g,
  )
  let tabs_id = tree.root_node().unwrap()
  let outer_id = mock.children_of(tabs_id)[0]
  let inner_id = mock.children_of(outer_id)[0]

  // Park inner inside outer, then park outer itself.
  tree.reconcile(
    @Reconciler.SpecNode::make("tabs", children=[
      @Reconciler.SpecNode::make("outer", key="outer", keep_alive=true),
    ]),
  )
  assert_eq(tree.kept_count(), 1)
  tree.reconcile(@Reconciler.SpecNode::make("tabs"))
  assert_eq(tree.kept_count(), 2)

  // The nested parked subtree is counted by kept_count, so evict_kept must
  // be able to find and destroy it anywhere in the tree.
  assert_eq(tree.evict_kept("inner"), 1)
  assert_eq(tree.kept_count(), 1)
  assert_true(mock.destroyed_ids().contains(inner_id))
  assert_false(mock.destroyed_ids().contains(outer_id))

  assert_eq(tree.evict_kept("outer"), 1)
  assert_eq(tree.kept_count(), 0)
  assert_true(mock.destroyed_ids().contains(outer_id))
  tree.dispose()
  assert_eq(mock.live_node_count(), 0)
}
