///|
/// Dedicated regression tests for `B-P0-03`: host `is_virtual` must never elide
/// a node carrying `ref_name`, `tab_index`, `on_mount`, `slot`, or `portal_target`
/// across initial `mount_node`, `patch_node` transitions, and `revive_kept_node`.

///|
fn is_virtual_box_or_always(
  kind : String,
  props : ArrayView[(String, String)],
  dyn_props : ArrayView[(String, () -> String?)],
  events : ArrayView[(String, (Unit) -> Unit)],
) -> Bool {
  kind == "always_virt" ||
  (
    kind == "box" &&
    props.is_empty() &&
    dyn_props.is_empty() &&
    events.is_empty()
  )
}

///|
test "B-P0-03: mount_node forces materialization for ref_name, tab_index, on_mount, slot, and portal_target" {
  let mock : @Reconciler.MockHost[String, String, Unit] = @Reconciler.MockHost::new()
  let overlay = mock.alloc_container()
  let mount_log : Array[String] = []
  let tree = @Reconciler.LiveTree::mount(
    mock.root_id(),
    mock.to_reconciler_host(is_virtual=is_virtual_box_or_always),
    @Reconciler.SpecNode::make("root", children=[
      // 0. Plain virtual node: no metadata -> MUST be elided.
      @Reconciler.SpecNode::make("box", key="plain", children=[
        @Reconciler.SpecNode::make("leaf", key="plain-leaf", ref_name="pl"),
      ]),
      // 1. ref_name forces materialization even on `always_virt`.
      @Reconciler.SpecNode::make(
        "always_virt",
        key="with-ref",
        ref_name="box-ref",
      ),
      // 2. tab_index >= 0 forces materialization and enters focus_order().
      @Reconciler.SpecNode::make("box", key="with-tab0", tab_index=0),
      // 3. tab_index = -1 still forces materialization (programmatically focusable).
      @Reconciler.SpecNode::make("box", key="with-tab-neg", tab_index=-1),
      // 4. on_mount forces materialization and runs mount + cleanup hooks.
      @Reconciler.SpecNode::make("box", key="with-mount", on_mount=fn(id) {
        mount_log.push("mount:\{id}")
        fn() { mount_log.push("cleanup:\{id}") }
      }),
      // 5. slot forces materialization and routes through insert_slot.
      @Reconciler.SpecNode::make("box", key="with-slot", slot="toolbar"),
      // 6. portal_target forces materialization inside the portal container.
      @Reconciler.SpecNode::make(
        "box",
        key="with-portal",
        portal_target=overlay,
      ),
    ]),
  )
  let root_id = tree.root_node().unwrap()
  let pl_id = tree.node_by_ref("pl").unwrap()
  let ref_id = tree.node_by_ref("box-ref").unwrap()
  assert_eq(mock.kind_of(ref_id), Some("always_virt"))

  let root_kids = mock.children_of(root_id)
  // Expect 6 direct children under root: pl (through elided plain box),
  // with-ref, with-tab0, with-tab-neg, with-mount, with-slot.
  assert_eq(root_kids.length(), 6)
  assert_eq(root_kids[0], pl_id)
  assert_eq(root_kids[1], ref_id)
  let tab0_id = root_kids[2]
  let tab_neg_id = root_kids[3]
  let mount_id = root_kids[4]
  let slot_id = root_kids[5]
  assert_eq(mock.kind_of(tab0_id), Some("box"))
  assert_eq(mock.kind_of(tab_neg_id), Some("box"))
  assert_eq(mock.kind_of(mount_id), Some("box"))
  assert_eq(mock.kind_of(slot_id), Some("box"))
  assert_eq(mock.slot_of(slot_id), Some("toolbar"))

  // focus_order contains tab0_id (rank 0), excludes tab_neg_id (-1).
  assert_eq(tree.focus_order(), [tab0_id])

  // on_mount fired with materialized mount_id.
  assert_eq(mount_log, ["mount:\{mount_id}"])

  // portal_target materialized directly inside `overlay`.
  let portal_kids = mock.children_of(overlay)
  assert_eq(portal_kids.length(), 1)
  assert_eq(mock.kind_of(portal_kids[0]), Some("box"))

  // TreeStats: root + plain(virt) + pl + 6 materialized boxes = 9 live (8 mat, 1 virt).
  let s = tree.stats()
  assert_eq(s.total_live_nodes, 9)
  assert_eq(s.materialized_nodes, 8)
  assert_eq(s.virtual_nodes, 1)
  assert_eq(s.active_refs, 2)
  assert_eq(s.active_dyn_owners, 0)
  assert_eq(s.active_pos_owners, 0)
  assert_eq(mock.live_node_count(), 8)

  tree.dispose()
  assert_eq(mount_log, ["mount:\{mount_id}", "cleanup:\{mount_id}"])
  assert_eq(mock.children_of(overlay), [])
  assert_eq(mock.live_node_count(), 0)
  let s_after = tree.stats()
  assert_eq(s_after.total_live_nodes, 0)
  assert_eq(s_after.materialized_nodes, 0)
  assert_eq(s_after.virtual_nodes, 0)
  assert_eq(s_after.active_refs, 0)
}

///|
test "B-P0-03: patch_node dynamically materializes and elides for all 5 metadata fields" {
  let mock : @Reconciler.MockHost[String, String, Unit] = @Reconciler.MockHost::new()
  let overlay = mock.alloc_container()
  let mount_events : Array[String] = []
  let leaf_spec = fn() {
    @Reconciler.SpecNode::make("leaf", key="l", ref_name="leaf")
  }
  let wrap_plain = fn() {
    @Reconciler.SpecNode::make("root", children=[
      @Reconciler.SpecNode::make("box", key="w", children=[leaf_spec()]),
    ])
  }
  let tree = @Reconciler.LiveTree::mount(
    mock.root_id(),
    mock.to_reconciler_host(is_virtual=is_virtual_box_or_always),
    wrap_plain(),
  )
  let root_id = tree.root_node().unwrap()
  let leaf_id = tree.node_by_ref("leaf").unwrap()
  assert_eq(mock.children_of(root_id), [leaf_id])
  assert_eq(tree.stats().virtual_nodes, 1)

  // 1. ref_name: virtual -> materialized (in-place, preserving leaf_id) -> virtual.
  tree.reconcile(
    @Reconciler.SpecNode::make("root", children=[
      @Reconciler.SpecNode::make("box", key="w", ref_name="wref", children=[
        leaf_spec(),
      ]),
    ]),
  )
  let w_ref_id = tree.node_by_ref("wref").unwrap()
  assert_eq(mock.children_of(root_id), [w_ref_id])
  assert_eq(mock.children_of(w_ref_id), [leaf_id])
  assert_eq(tree.stats().virtual_nodes, 0)
  tree.reconcile(wrap_plain())
  assert_eq(tree.node_by_ref("wref"), None)
  assert_eq(mock.children_of(root_id), [leaf_id])
  assert_eq(tree.stats().virtual_nodes, 1)

  // 2. tab_index: virtual -> materialized (in-place, preserving leaf_id) -> virtual.
  tree.reconcile(
    @Reconciler.SpecNode::make("root", children=[
      @Reconciler.SpecNode::make("box", key="w", tab_index=2, children=[
        leaf_spec(),
      ]),
    ]),
  )
  let w_tab_id = mock.children_of(root_id)[0]
  assert_eq(mock.kind_of(w_tab_id), Some("box"))
  assert_eq(mock.children_of(w_tab_id), [leaf_id])
  assert_eq(tree.focus_order(), [w_tab_id])
  tree.reconcile(wrap_plain())
  assert_eq(tree.focus_order(), [])
  assert_eq(mock.children_of(root_id), [leaf_id])
  assert_eq(tree.stats().virtual_nodes, 1)

  // 3. on_mount: virtual -> materialized (in-place, preserving leaf_id) -> virtual.
  tree.reconcile(
    @Reconciler.SpecNode::make("root", children=[
      @Reconciler.SpecNode::make(
        "box",
        key="w",
        on_mount=fn(id) {
          mount_events.push("m:\{id}")
          fn() { mount_events.push("c:\{id}") }
        },
        children=[leaf_spec()],
      ),
    ]),
  )
  let w_mount_id = mock.children_of(root_id)[0]
  assert_eq(mock.children_of(w_mount_id), [leaf_id])
  assert_eq(mount_events, ["m:\{w_mount_id}"])
  tree.reconcile(wrap_plain())
  assert_eq(mount_events, ["m:\{w_mount_id}", "c:\{w_mount_id}"])
  assert_eq(mock.children_of(root_id), [leaf_id])
  assert_eq(tree.stats().virtual_nodes, 1)

  // 4. slot: virtual -> materialized in named slot -> virtual.
  tree.reconcile(
    @Reconciler.SpecNode::make("root", children=[
      @Reconciler.SpecNode::make("box", key="w", slot="aside", children=[
        leaf_spec(),
      ]),
    ]),
  )
  let w_slot_id = mock.children_of(root_id)[0]
  assert_eq(mock.kind_of(w_slot_id), Some("box"))
  assert_eq(mock.slot_of(w_slot_id), Some("aside"))
  assert_eq(tree.stats().virtual_nodes, 0)
  tree.reconcile(wrap_plain())
  assert_eq(tree.stats().virtual_nodes, 1)

  // 5. portal_target: virtual -> materialized in overlay -> virtual.
  tree.reconcile(
    @Reconciler.SpecNode::make("root", children=[
      @Reconciler.SpecNode::make("box", key="w", portal_target=overlay, children=[
        leaf_spec(),
      ]),
    ]),
  )
  assert_eq(mock.children_of(root_id), [])
  let overlay_kids = mock.children_of(overlay)
  assert_eq(overlay_kids.length(), 1)
  assert_eq(mock.kind_of(overlay_kids[0]), Some("box"))
  assert_eq(tree.stats().virtual_nodes, 0)
  tree.reconcile(wrap_plain())
  assert_eq(mock.children_of(overlay), [])
  assert_eq(tree.stats().virtual_nodes, 1)

  tree.dispose()
  assert_eq(mock.live_node_count(), 0)
  assert_eq(tree.stats().total_live_nodes, 0)
  assert_eq(tree.stats().active_refs, 0)
}

///|
test "B-P0-03: revive_kept_node enforces all 5 metadata fields across park and revive" {
  let mock : @Reconciler.MockHost[String, String, Unit] = @Reconciler.MockHost::new()
  let overlay = mock.alloc_container()
  let mount_log : Array[String] = []
  let make_leaf = fn(k : String) {
    @Reconciler.SpecNode::make("leaf", key=k, ref_name=k)
  }

  // Mount 5 keep_alive boxes:
  // - k_ref, k_tab, k_mount start virtual (will revive with metadata -> materialize!)
  // - k_stay starts materialized via ref_name+tab_index+on_mount (will revive keeping them -> stay materialized!)
  // - k_slot_portal starts virtual (will revive with slot / portal_target -> remount materialized!)
  // - k_drop starts materialized via ref_name (will revive without metadata -> elide, then re-materialize via reused SpecNode!)
  let drop_mat_spec = @Reconciler.SpecNode::make(
    "box",
    key="k_drop",
    keep_alive=true,
    ref_name="drop-ref",
    children=[make_leaf("ldrop")],
  )
  let tree = @Reconciler.LiveTree::mount(
    mock.root_id(),
    mock.to_reconciler_host(is_virtual=is_virtual_box_or_always),
    @Reconciler.SpecNode::make("root", children=[
      @Reconciler.SpecNode::make("box", key="k_ref", keep_alive=true, children=[
        make_leaf("lref"),
      ]),
      @Reconciler.SpecNode::make("box", key="k_tab", keep_alive=true, children=[
        make_leaf("ltab"),
      ]),
      @Reconciler.SpecNode::make("box", key="k_mount", keep_alive=true, children=[
        make_leaf("lmount"),
      ]),
      @Reconciler.SpecNode::make(
        "box",
        key="k_stay",
        keep_alive=true,
        ref_name="stay-ref",
        tab_index=1,
        on_mount=fn(id) {
          mount_log.push("stay-mount:\{id}")
          fn() { mount_log.push("stay-cleanup:\{id}") }
        },
        children=[make_leaf("lstay")],
      ),
      @Reconciler.SpecNode::make("box", key="k_slot", keep_alive=true, children=[
        make_leaf("lslot"),
      ]),
      @Reconciler.SpecNode::make("box", key="k_portal", keep_alive=true, children=[
        make_leaf("lportal"),
      ]),
      drop_mat_spec,
    ]),
  )
  let root_id = tree.root_node().unwrap()
  let lref_id = tree.node_by_ref("lref").unwrap()
  let ltab_id = tree.node_by_ref("ltab").unwrap()
  let lmount_id = tree.node_by_ref("lmount").unwrap()
  let stay_id = tree.node_by_ref("stay-ref").unwrap()
  let drop_id = tree.node_by_ref("drop-ref").unwrap()
  let ldrop_id = tree.node_by_ref("ldrop").unwrap()
  assert_eq(tree.stats().virtual_nodes, 5)
  assert_eq(tree.focus_order(), [stay_id])

  // Park all 7 keep_alive subtrees.
  tree.reconcile(@Reconciler.SpecNode::make("root", children=[]))
  assert_eq(tree.kept_count(), 7)
  assert_eq(tree.focus_order(), [])
  assert_eq(tree.node_by_ref("stay-ref"), None)
  assert_eq(tree.node_by_ref("drop-ref"), None)
  // stay's cleanup must NOT have run on park.
  assert_eq(mount_log, ["stay-mount:\{stay_id}"])

  // Revive all 7 with metadata transitions!
  tree.reconcile(
    @Reconciler.SpecNode::make("root", children=[
      // Virtual -> Materialized via ref_name (preserves lref_id!)
      @Reconciler.SpecNode::make(
        "box",
        key="k_ref",
        keep_alive=true,
        ref_name="rev-ref",
        children=[make_leaf("lref")],
      ),
      // Virtual -> Materialized via tab_index (preserves ltab_id!)
      @Reconciler.SpecNode::make(
        "box",
        key="k_tab",
        keep_alive=true,
        tab_index=2,
        children=[make_leaf("ltab")],
      ),
      // Virtual -> Materialized via on_mount (preserves lmount_id!)
      @Reconciler.SpecNode::make(
        "box",
        key="k_mount",
        keep_alive=true,
        on_mount=fn(id) {
          mount_log.push("rev-mount:\{id}")
          fn() { mount_log.push("rev-cleanup:\{id}") }
        },
        children=[make_leaf("lmount")],
      ),
      // Materialized -> Stays materialized with EXACT same host ID!
      @Reconciler.SpecNode::make(
        "box",
        key="k_stay",
        keep_alive=true,
        ref_name="stay-ref",
        tab_index=1,
        on_mount=fn(id) {
          mount_log.push("unexpected-stay:\{id}")
          fn() { () }
        },
        children=[make_leaf("lstay")],
      ),
      // Virtual -> Materialized via slot
      @Reconciler.SpecNode::make(
        "box",
        key="k_slot",
        keep_alive=true,
        slot="footer",
        children=[make_leaf("lslot")],
      ),
      // Virtual -> Materialized via portal_target
      @Reconciler.SpecNode::make(
        "box",
        key="k_portal",
        keep_alive=true,
        portal_target=overlay,
        children=[make_leaf("lportal")],
      ),
      // Materialized -> Elides on revive because ref_name dropped (preserves ldrop_id!)
      @Reconciler.SpecNode::make("box", key="k_drop", keep_alive=true, children=[
        make_leaf("ldrop"),
      ]),
    ]),
  )
  assert_eq(tree.kept_count(), 0)
  let rev_ref_id = tree.node_by_ref("rev-ref").unwrap()
  assert_eq(mock.children_of(rev_ref_id), [lref_id])
  assert_eq(tree.node_by_ref("stay-ref"), Some(stay_id))
  assert_eq(tree.node_by_ref("drop-ref"), None)
  assert_true(mock.destroyed_ids().contains(drop_id))

  let kids = mock.children_of(root_id)
  // [rev_ref_id, rev_tab_id, rev_mount_id, stay_id, rev_slot_id, ldrop_id]
  assert_eq(kids.length(), 6)
  assert_eq(kids[0], rev_ref_id)
  let rev_tab_id = kids[1]
  let rev_mount_id = kids[2]
  assert_eq(mock.children_of(rev_tab_id), [ltab_id])
  assert_eq(mock.children_of(rev_mount_id), [lmount_id])
  assert_eq(kids[3], stay_id)
  assert_eq(mock.slot_of(kids[4]), Some("footer"))
  assert_eq(kids[5], ldrop_id)
  assert_eq(tree.focus_order(), [stay_id, rev_tab_id])
  assert_eq(mount_log, ["stay-mount:\{stay_id}", "rev-mount:\{rev_mount_id}"])
  assert_eq(mock.children_of(overlay).length(), 1)
  assert_eq(tree.stats().virtual_nodes, 1)

  // Reusing the exact pre-park `drop_mat_spec` object must re-materialize `k_drop`
  // (verifies `revive_kept_node` updated `last_spec` on elision).
  tree.reconcile(@Reconciler.SpecNode::make("root", children=[drop_mat_spec]))
  let remat_drop_id = tree.node_by_ref("drop-ref").unwrap()
  assert_eq(mock.children_of(remat_drop_id), [ldrop_id])

  tree.dispose()
  assert_eq(mock.live_node_count(), 0)
  assert_eq(mock.children_of(overlay), [])
  let s_final = tree.stats()
  assert_eq(s_final.total_live_nodes, 0)
  assert_eq(s_final.materialized_nodes, 0)
  assert_eq(s_final.virtual_nodes, 0)
  assert_eq(s_final.kept_subtrees, 0)
  assert_eq(s_final.active_refs, 0)
}

///|
test "revive_kept_node: stale pre-park ref_name never clobbers another live sibling's ref" {
  let mock : @Reconciler.MockHost[String, String, Unit] = @Reconciler.MockHost::new()
  // Mount tab A with ref_name="shared" (keep_alive=true).
  let tree = @Reconciler.LiveTree::mount(
    mock.root_id(),
    mock.to_reconciler_host(),
    @Reconciler.SpecNode::make("root", children=[
      @Reconciler.SpecNode::make(
        "tab",
        key="a",
        keep_alive=true,
        ref_name="shared",
      ),
    ]),
  )
  let a_id = tree.node_by_ref("shared").unwrap()

  // Park tab A, and mount tab B taking ref_name="shared".
  tree.reconcile(
    @Reconciler.SpecNode::make("root", children=[
      @Reconciler.SpecNode::make("tab", key="b", ref_name="shared"),
    ]),
  )
  let b_id = tree.node_by_ref("shared").unwrap()
  assert_true(a_id != b_id)
  assert_eq(tree.kept_count(), 1)

  // Revive tab A WITHOUT ref_name while tab B keeps ref_name="shared".
  // Tab A's stale pre-park ref_name MUST NOT overwrite and then delete tab B's "shared" ref!
  tree.reconcile(
    @Reconciler.SpecNode::make("root", children=[
      @Reconciler.SpecNode::make("tab", key="b", ref_name="shared"),
      @Reconciler.SpecNode::make("tab", key="a", keep_alive=true),
    ]),
  )
  assert_eq(tree.node_by_ref("shared"), Some(b_id))
  assert_eq(tree.stats().active_refs, 1)

  tree.dispose()
  assert_eq(mock.live_node_count(), 0)
}
