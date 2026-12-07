///|
test "will_unmount: retired subtree skips remove/destroy but completes all logical cleanup with zero leaks" {
  let g = @Reactive.Graph::new()
  let sig = g.signal("initial")
  let host : @Reconciler.MockHost[String, String, Unit] = @Reconciler.MockHost::new()
  let will_unmount_calls : Array[(Int32, Int32)] = []
  let retired_id_ref : Ref[Int32] = { val: -1, }
  let rhost = host.to_reconciler_host(will_unmount=fn(node_id) {
    // Capture child count at hook time to verify will_unmount runs BEFORE recursing on children.
    let child_count = host.children_of(node_id).length()
    will_unmount_calls.push((node_id, child_count))
    node_id == retired_id_ref.val
  })
  let cleanups : Array[String] = []
  let make_modal = fn() -> @Reconciler.SpecNode[Int32, String, String, Unit] {
    @Reconciler.SpecNode::make(
      "modal",
      key="m",
      ref_name="modal_root",
      on_mount=fn(_) { fn() { cleanups.push("modal") } },
      events=[("click", fn(_) { () })],
      dyn_props=[("label", fn() { Some(sig.get()) })],
      children=[
        @Reconciler.SpecNode::make(
          "input",
          key="i",
          ref_name="modal_input",
          tab_index=0,
          on_mount=fn(_) { fn() { cleanups.push("input") } },
          events=[("keydown", fn(_) { () })],
          dyn_props=[("value", fn() { Some(sig.get()) })],
        ),
      ],
    )
  }
  let initial_spec = @Reconciler.SpecNode::make("root", children=[make_modal()])
  let tree = @Reconciler.LiveTree::mount(
    host.root_id(),
    rhost,
    initial_spec,
    graph=g,
  )
  let modal_id = tree.node_by_ref("modal_root").unwrap()
  let input_id = tree.node_by_ref("modal_input").unwrap()
  retired_id_ref.val = modal_id
  // Focus the descendant input inside the soon-to-be-retired modal.
  tree.set_focused(Some(input_id))
  assert_eq(tree.focused(), Some(input_id))
  assert_eq(host.event_names_of(modal_id), ["click"])
  assert_eq(host.event_names_of(input_id), ["keydown"])
  let stats_before = tree.stats()
  assert_eq(stats_before.active_dyn_owners, 2)
  assert_eq(stats_before.active_refs, 2)

  // Unmount the modal by reconciling root with empty children.
  host.reset_counters()
  tree.reconcile(@Reconciler.SpecNode::make("root", children=[]))

  // 1. will_unmount was called on modal_id ONLY (not on its retired child input_id),
  //    and saw modal_id's native children still intact.
  assert_eq(will_unmount_calls, [(modal_id, 1)])

  // 2. Host nodes in the retired subtree were NOT removed or destroyed.
  assert_eq(host.destroyed_ids(), [])
  let root_id = host.children_of(host.root_id())[0]
  assert_eq(host.children_of(root_id), [modal_id])
  assert_eq(host.children_of(modal_id), [input_id])

  // 3. All logical cleanup ran immediately: mount cleanups, refs, focus/blur, listeners, dyn owners.
  assert_eq(cleanups, ["modal", "input"])
  assert_eq(tree.node_by_ref("modal_root"), None)
  assert_eq(tree.node_by_ref("modal_input"), None)
  assert_eq(tree.focused(), None)
  assert_eq(host.blurred_ids(), [input_id])
  assert_eq(host.event_names_of(modal_id), [])
  assert_eq(host.event_names_of(input_id), [])
  assert_false(tree.dispatch_event(modal_id, "click", ()))
  assert_false(tree.dispatch_event(input_id, "keydown", ()))
  let stats_after = tree.stats()
  assert_eq(stats_after.active_dyn_owners, 0)
  assert_eq(stats_after.active_refs, 0)
  assert_eq(stats_after.total_live_nodes, 1)

  // 4. Zero reactive leaks: updating signal after retire must NOT write props to retired nodes.
  host.reset_counters()
  ignore(sig.set("after_retire"))
  assert_eq(host.prop_writes(), 0)
}

///|
test "will_unmount: returning false falls back to normal child-first remove/destroy" {
  let host : @Reconciler.MockHost[String, String, Unit] = @Reconciler.MockHost::new()
  let seen : Array[Int32] = []
  let rhost = host.to_reconciler_host(will_unmount=fn(id) {
    seen.push(id)
    false
  })
  let spec = @Reconciler.SpecNode::make("root", children=[
    @Reconciler.SpecNode::make("box", ref_name="box", children=[
      @Reconciler.SpecNode::make("leaf", ref_name="leaf"),
    ]),
  ])
  let tree = @Reconciler.LiveTree::mount(host.root_id(), rhost, spec)
  let box_id = tree.node_by_ref("box").unwrap()
  let leaf_id = tree.node_by_ref("leaf").unwrap()
  tree.reconcile(@Reconciler.SpecNode::make("root", children=[]))
  // Hook called parent-first, then child; destruction still happens child-first.
  assert_eq(seen, [box_id, leaf_id])
  assert_eq(host.destroyed_ids(), [leaf_id, box_id])
}

///|
test "will_unmount: portal descendant inside retired subtree is still cleaned up" {
  let host : @Reconciler.MockHost[String, String, Unit] = @Reconciler.MockHost::new()
  let overlay = host.alloc_container()
  let retired_id_ref : Ref[Int32] = { val: -1, }
  let rhost = host.to_reconciler_host(will_unmount=fn(id) {
    id == retired_id_ref.val
  })
  let spec = @Reconciler.SpecNode::make("root", children=[
    @Reconciler.SpecNode::make("card", ref_name="card", children=[
      @Reconciler.SpecNode::make(
        "tooltip",
        ref_name="tooltip",
        portal_target=overlay,
      ),
    ]),
  ])
  let tree = @Reconciler.LiveTree::mount(host.root_id(), rhost, spec)
  let card_id = tree.node_by_ref("card").unwrap()
  let tip_id = tree.node_by_ref("tooltip").unwrap()
  retired_id_ref.val = card_id
  assert_eq(host.children_of(overlay), [tip_id])

  tree.reconcile(@Reconciler.SpecNode::make("root", children=[]))
  // Card is retired (not destroyed), but its portal child in `overlay` IS removed and destroyed.
  assert_eq(host.destroyed_ids(), [tip_id])
  assert_eq(host.children_of(overlay), [])
}
