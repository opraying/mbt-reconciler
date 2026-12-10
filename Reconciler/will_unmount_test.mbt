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

///|
test "B-P0-04: in-place elision consults will_unmount returning true and retires wrapper cleanly with zero leaks" {
  let g = @Reactive.Graph::new()
  let sig = g.signal("v0")
  let base_slots = g.topology().slots().0
  let host : @Reconciler.MockHost[String, String, Unit] = @Reconciler.MockHost::new()
  let will_unmount_calls : Array[(Int32, Int32)] = []
  let retired_id_ref : Ref[Int32] = { val: -1, }
  let rhost = host.to_reconciler_host(
    is_virtual=fn(kind, props, dyn_props, events) {
      kind == "box" &&
      props.is_empty() &&
      dyn_props.is_empty() &&
      events.is_empty()
    },
    will_unmount=fn(node_id) {
      let child_count = host.children_of(node_id).length()
      will_unmount_calls.push((node_id, child_count))
      node_id == retired_id_ref.val
    },
  )
  let cleanups : Array[String] = []
  let c1 = @Reconciler.SpecNode::make("input", key="c1", ref_name="c1")
  let c2 = @Reconciler.SpecNode::make("leaf", key="c2", ref_name="c2")
  let after = @Reconciler.SpecNode::make("leaf", key="after", ref_name="after")
  let tree = @Reconciler.LiveTree::mount(
    host.root_id(),
    rhost,
    @Reconciler.SpecNode::make("root", children=[
      @Reconciler.SpecNode::make(
        "box",
        key="w",
        ref_name="wrap",
        tab_index=0,
        props=[("bg", "card")],
        dyn_props=[("opacity", fn() { Some(sig.get()) })],
        events=[("click", fn(_) { () })],
        on_mount=fn(id) { fn() { cleanups.push("wrap:\{id}") } },
        children=[c1, c2],
      ),
      after,
    ]),
    graph=g,
  )
  let root_id = tree.root_node().unwrap()
  let wrap_id = tree.node_by_ref("wrap").unwrap()
  let c1_id = tree.node_by_ref("c1").unwrap()
  let c2_id = tree.node_by_ref("c2").unwrap()
  let after_id = tree.node_by_ref("after").unwrap()
  retired_id_ref.val = wrap_id
  tree.set_focused(Some(wrap_id))
  assert_eq(host.event_names_of(wrap_id), ["click"])
  assert_eq(tree.stats().materialized_nodes, 5)
  assert_eq(tree.stats().virtual_nodes, 0)
  assert_eq(tree.stats().active_dyn_owners, 1)

  // In-place elision: wrapper drops all props/dyn_props/events/metadata while keeping children.
  host.reset_counters()
  tree.reconcile(
    @Reconciler.SpecNode::make("root", children=[
      @Reconciler.SpecNode::make("box", key="w", children=[c1, c2]),
      after,
    ]),
  )

  // 1. will_unmount ran AFTER live children were reparented out of wrap_id (child_count == 0).
  assert_eq(will_unmount_calls, [(wrap_id, 0)])

  // 2. wrap_id was NOT synchronously removed or destroyed (host owns async retirement);
  //    live children c1 and c2 were reparented before wrap_id and preserved intact.
  assert_eq(host.destroyed_ids(), [])
  assert_eq(host.children_of(wrap_id), [])
  assert_eq(host.children_of(root_id), [c1_id, c2_id, wrap_id, after_id])

  // 3. All logical cleanup completed synchronously: mount cleanup, blur, ref, events, dyn_owner, stats.
  assert_eq(cleanups, ["wrap:\{wrap_id}"])
  assert_eq(host.blurred_ids(), [wrap_id])
  assert_eq(tree.focused(), None)
  assert_eq(tree.node_by_ref("wrap"), None)
  assert_eq(tree.node_by_ref("c1"), Some(c1_id))
  assert_eq(tree.node_by_ref("c2"), Some(c2_id))
  assert_eq(tree.focus_order(), [])
  assert_eq(host.event_names_of(wrap_id), [])
  assert_false(tree.dispatch_event(wrap_id, "click", ()))
  let s_elided = tree.stats()
  assert_eq(s_elided.total_live_nodes, 5)
  assert_eq(s_elided.materialized_nodes, 4)
  assert_eq(s_elided.virtual_nodes, 1)
  assert_eq(s_elided.active_dyn_owners, 0)
  assert_eq(s_elided.active_refs, 3)

  // 4. Signal updates after elision MUST NOT write to the retired wrap_id.
  host.reset_counters()
  ignore(sig.set("after_elide"))
  assert_eq(host.prop_writes(), 0)

  // 5. Re-materializing `w` later allocates a fresh wrapper without touching retired wrap_id.
  tree.reconcile(
    @Reconciler.SpecNode::make("root", children=[
      @Reconciler.SpecNode::make(
        "box",
        key="w",
        ref_name="wrap2",
        props=[("bg", "new")],
        children=[c1, c2],
      ),
      after,
    ]),
  )
  let wrap2_id = tree.node_by_ref("wrap2").unwrap()
  assert_true(wrap2_id != wrap_id)
  assert_eq(host.children_of(wrap2_id), [c1_id, c2_id])

  // 6. Dispose cleans up all live nodes (leaving host-owned retired wrap_id untouched) with 0 slot leaks.
  tree.dispose()
  assert_false(host.destroyed_ids().contains(wrap_id))
  assert_true(host.destroyed_ids().contains(wrap2_id))
  assert_true(host.destroyed_ids().contains(c1_id))
  assert_true(host.destroyed_ids().contains(c2_id))
  assert_eq(host.live_node_count(), 1) // only host-retired wrap_id remains
  let s_done = tree.stats()
  assert_eq(s_done.total_live_nodes, 0)
  assert_eq(s_done.materialized_nodes, 0)
  assert_eq(s_done.virtual_nodes, 0)
  assert_eq(s_done.active_refs, 0)
  assert_eq(s_done.active_dyn_owners, 0)
  assert_eq(g.topology().slots().0, base_slots)
}

///|
test "B-P0-04: in-place elision consults will_unmount returning false and removes/destroys synchronously" {
  let g = @Reactive.Graph::new()
  let sig = g.signal("v0")
  let base_slots = g.topology().slots().0
  let host : @Reconciler.MockHost[String, String, Unit] = @Reconciler.MockHost::new()
  let will_unmount_calls : Array[(Int32, Int32)] = []
  let rhost = host.to_reconciler_host(
    is_virtual=fn(kind, props, dyn_props, events) {
      kind == "box" &&
      props.is_empty() &&
      dyn_props.is_empty() &&
      events.is_empty()
    },
    will_unmount=fn(node_id) {
      will_unmount_calls.push((node_id, host.children_of(node_id).length()))
      false
    },
  )
  let c1 = @Reconciler.SpecNode::make("input", key="c1", ref_name="c1")
  let after = @Reconciler.SpecNode::make("leaf", key="after", ref_name="after")
  let tree = @Reconciler.LiveTree::mount(
    host.root_id(),
    rhost,
    @Reconciler.SpecNode::make("root", children=[
      @Reconciler.SpecNode::make(
        "box",
        key="w",
        props=[("bg", "card")],
        dyn_props=[("opacity", fn() { Some(sig.get()) })],
        children=[c1],
      ),
      after,
    ]),
    graph=g,
  )
  let root_id = tree.root_node().unwrap()
  let wrap_id = host.children_of(root_id)[0]
  let c1_id = tree.node_by_ref("c1").unwrap()
  let after_id = tree.node_by_ref("after").unwrap()
  // Focus child input (not wrapper): child focus must survive wrapper elision!
  tree.set_focused(Some(c1_id))

  tree.reconcile(
    @Reconciler.SpecNode::make("root", children=[
      @Reconciler.SpecNode::make("box", key="w", children=[c1]),
      after,
    ]),
  )
  assert_eq(will_unmount_calls, [(wrap_id, 0)])
  assert_eq(host.destroyed_ids(), [wrap_id])
  assert_eq(host.children_of(root_id), [c1_id, after_id])
  assert_eq(tree.focused(), Some(c1_id))
  assert_eq(host.blurred_ids(), [])
  assert_eq(tree.stats().virtual_nodes, 1)
  assert_eq(tree.stats().active_dyn_owners, 0)

  tree.dispose()
  assert_eq(host.live_node_count(), 0)
  assert_eq(tree.stats().total_live_nodes, 0)
  assert_eq(g.topology().slots().0, base_slots)
}

///|
test "B-P0-04: non-LIS move + in-place elision with will_unmount=true reparents children cleanly" {
  let host : @Reconciler.MockHost[String, String, Unit] = @Reconciler.MockHost::new()
  let retired_id_ref : Ref[Int32] = { val: -1, }
  let seen : Array[(Int32, Int32)] = []
  let rhost = host.to_reconciler_host(
    is_virtual=fn(kind, props, dyn_props, events) {
      kind == "box" &&
      props.is_empty() &&
      dyn_props.is_empty() &&
      events.is_empty()
    },
    will_unmount=fn(node_id) {
      seen.push((node_id, host.children_of(node_id).length()))
      node_id == retired_id_ref.val
    },
  )
  let c1 = @Reconciler.SpecNode::make("leaf", key="c1", ref_name="c1")
  let c2 = @Reconciler.SpecNode::make("leaf", key="c2", ref_name="c2")
  let b = @Reconciler.SpecNode::make("row", key="b", ref_name="b")
  let c = @Reconciler.SpecNode::make("row", key="c", ref_name="c")
  let tree = @Reconciler.LiveTree::mount(
    host.root_id(),
    rhost,
    @Reconciler.SpecNode::make("root", children=[
      @Reconciler.SpecNode::make("box", key="w", props=[("bg", "x")], children=[
        c1, c2,
      ]),
      b,
      c,
    ]),
  )
  let root_id = tree.root_node().unwrap()
  let wrap_id = host.children_of(root_id)[0]
  let c1_id = tree.node_by_ref("c1").unwrap()
  let c2_id = tree.node_by_ref("c2").unwrap()
  let b_id = tree.node_by_ref("b").unwrap()
  let c_id = tree.node_by_ref("c").unwrap()
  retired_id_ref.val = wrap_id

  // Move `w` to the end (!in_place, LIS is [b, c]) AND elide it with will_unmount=true.
  tree.reconcile(
    @Reconciler.SpecNode::make("root", children=[
      b,
      c,
      @Reconciler.SpecNode::make("box", key="w", children=[c1, c2]),
    ]),
  )
  assert_eq(seen, [(wrap_id, 0)])
  assert_eq(host.destroyed_ids(), [])
  // wrap_id remains retiring where it was while live children moved after [b, c].
  assert_eq(host.children_of(root_id), [wrap_id, b_id, c_id, c1_id, c2_id])
  assert_eq(tree.stats().virtual_nodes, 1)

  tree.dispose()
  assert_false(host.destroyed_ids().contains(wrap_id))
  assert_eq(host.live_node_count(), 1)
  assert_eq(tree.stats().total_live_nodes, 0)
}
