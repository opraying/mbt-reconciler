///|
test "LIS keyed diff performs minimal moves and incremental prop diff skips unchanged props" {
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
      item("c", "C"),
      item("d", "D"),
    ]),
  )
  let list_id = tree.root_node().unwrap()
  let initial_ids = mock.children_of(list_id)
  assert_eq(initial_ids.length(), 4)
  assert_eq(mock.commits(), 1)

  // Rotate [a, b, c, d] -> [d, a, b, c]: LIS is [a, b, c], so ONLY `d` moves (1 insert_before)!
  mock.reset_counters()
  tree.reconcile(
    @Reconciler.SpecNode::make("list", children=[
      item("d", "D"),
      item("a", "A"),
      item("b", "B2"),
      item("c", "C"),
    ]),
  )
  assert_eq(mock.commits(), 1)
  assert_eq(mock.moves(), 1)
  assert_eq(mock.prop_writes(), 1)
  assert_eq(mock.children_of(list_id), [
    initial_ids[3],
    initial_ids[0],
    initial_ids[1],
    initial_ids[2],
  ])
  assert_eq(mock.prop_of(initial_ids[1], "label"), Some("B2"))
  tree.dispose()
}

///|
test "per-node Reactive Owner binds dyn_props O(1) and disposes cleanly with zero leaked slots" {
  let g = @Reactive.Graph::new()
  let sig = g.signal("init")
  let base_slots = g.topology().slots().0
  let mock : @Reconciler.MockHost[String, String, Unit] = @Reconciler.MockHost::new()
  let tree = @Reconciler.LiveTree::mount(
    mock.root_id(),
    mock.to_reconciler_host(),
    @Reconciler.SpecNode::make("label", dyn_props=[
      ("text", fn() { Some(sig.get()) }),
    ]),
    graph=g,
  )
  let id = tree.root_node().unwrap()
  assert_eq(mock.prop_of(id, "text"), Some("init"))
  mock.reset_counters()
  // Updating the signal patches the host prop directly without re-running reconcile!
  ignore(sig.set("live-60fps"))
  assert_eq(mock.prop_of(id, "text"), Some("live-60fps"))
  assert_eq(mock.prop_writes(), 1)
  assert_eq(mock.commits(), 1)
  // Dispose reclaims all reactive slots.
  tree.dispose()
  assert_eq(g.topology().slots().0, base_slots)
}

///|
test "controlled-widget guard echoes wanted value on rejected edit and auto-blurs on unmount" {
  let mock : @Reconciler.MockHost[String, String, String] = @Reconciler.MockHost::new()
  let host = mock.to_reconciler_host(is_controlled_prop=fn(kind, key) {
    kind == "input" && key == "value"
  })
  let state = Ref("hello")
  let view = fn(show_input : Bool) {
    let kids = if show_input {
      [
        @Reconciler.SpecNode::make("input", key="in", props=[
          ("value", state.val),
        ]),
      ]
    } else {
      []
    }
    @Reconciler.SpecNode::make("box", children=kids)
  }
  let tree = @Reconciler.LiveTree::mount(mock.root_id(), host, view(true))
  let box_id = tree.root_node().unwrap()
  let input_id = mock.children_of(box_id)[0]
  tree.set_focused(Some(input_id))

  // Reject edit containing space -> reconciler echoes "hello" back to host.
  tree.notify_controlled_change(input_id, "value", "hello world", fn() {
    // Model rejects edit (state stays "hello"), no reconcile needed.
    ()
  })
  assert_eq(mock.prop_of(input_id, "value"), Some("hello"))

  // Accept valid edit -> model updates and reconciles.
  tree.notify_controlled_change(input_id, "value", "moon", fn() {
    state.val = "moon"
    tree.reconcile(view(true))
  })
  assert_eq(mock.prop_of(input_id, "value"), Some("moon"))

  // Unmount input while focused -> auto-blur fires BEFORE destroy!
  tree.reconcile(view(false))
  assert_eq(mock.blurred_ids(), [input_id])
  assert_eq(tree.focused(), None)
  assert_true(mock.destroyed_ids().contains(input_id))
  tree.dispose()
}

///|
test "container elision skips virtual wrapper allocation and materializes on demand" {
  let mock : @Reconciler.MockHost[String, String, Unit] = @Reconciler.MockHost::new()
  let host = mock.to_reconciler_host(is_virtual=fn(
    kind,
    props,
    dyn_props,
    evs,
  ) {
    kind == "group" &&
    props.is_empty() &&
    dyn_props.is_empty() &&
    evs.is_empty()
  })
  let tree = @Reconciler.LiveTree::mount(
    mock.root_id(),
    host,
    @Reconciler.SpecNode::make("root", children=[
      @Reconciler.SpecNode::make("group", key="g", children=[
        @Reconciler.SpecNode::make("leaf", key="l1", props=[("t", "one")]),
        @Reconciler.SpecNode::make("leaf", key="l2", props=[("t", "two")]),
      ]),
    ]),
  )
  let root_id = tree.root_node().unwrap()
  // Pure-layout `group` was elided: its two leaves mounted directly under `root`!
  let kids1 = mock.children_of(root_id)
  assert_eq(kids1.length(), 2)
  assert_eq(mock.kind_of(kids1[0]), Some("leaf"))
  assert_eq(mock.kind_of(kids1[1]), Some("leaf"))

  // Adding a visual prop to `group` materializes it on-demand!
  tree.reconcile(
    @Reconciler.SpecNode::make("root", children=[
      @Reconciler.SpecNode::make("group", key="g", props=[("bg", "card")], children=[
        @Reconciler.SpecNode::make("leaf", key="l1", props=[("t", "one")]),
        @Reconciler.SpecNode::make("leaf", key="l2", props=[("t", "two")]),
      ]),
    ]),
  )
  let kids2 = mock.children_of(root_id)
  assert_eq(kids2.length(), 1)
  assert_eq(mock.kind_of(kids2[0]), Some("group"))
  assert_eq(mock.children_of(kids2[0]).length(), 2)
  tree.dispose()
}

///|
test "named slots, portal overlays with auto-blur, and coalesced frame patch queue" {
  let g = @Reactive.Graph::new()
  let sig = g.signal("v0")
  let mock : @Reconciler.MockHost[String, String, Unit] = @Reconciler.MockHost::new()
  let overlay_id = mock.alloc_container()
  let host = mock.to_reconciler_host()

  let view = fn(show_modal : Bool) {
    let kids : Array[@Reconciler.SpecNode[Int32, String, String, Unit]] = [
      @Reconciler.SpecNode::make("bar", key="hdr", slot="header", props=[
        ("title", "Top"),
      ]),
      @Reconciler.SpecNode::make("body", key="main", dyn_props=[
        ("text", fn() { Some(sig.get()) }),
      ]),
    ]
    if show_modal {
      kids.push(
        @Reconciler.SpecNode::make(
          "dialog",
          key="dlg",
          portal_target=overlay_id,
          props=[("role", "dialog")],
        ),
      )
    }
    @Reconciler.SpecNode::make("window", children=kids)
  }

  let tree = @Reconciler.LiveTree::mount(
    mock.root_id(),
    host,
    view(true),
    graph=g,
    auto_flush=false,
  )
  let win_id = tree.root_node().unwrap()
  let win_kids = mock.children_of(win_id)
  // Window has 2 direct children (header + body); portal dialog lives in `overlay_id`!
  assert_eq(win_kids.length(), 2)
  assert_eq(mock.slot_of(win_kids[0]), Some("header"))
  let overlay_kids = mock.children_of(overlay_id)
  assert_eq(overlay_kids.length(), 1)
  let dlg_id = overlay_kids[0]
  assert_eq(mock.kind_of(dlg_id), Some("dialog"))

  // Coalesced patch queue: 3 rapid signal updates -> 0 writes until flush_patches(), then 1 write + 1 commit!
  mock.reset_counters()
  ignore(sig.set("v1"))
  ignore(sig.set("v2"))
  ignore(sig.set("v3"))
  assert_true(tree.has_pending_patches())
  assert_eq(mock.prop_writes(), 0)
  assert_eq(mock.commits(), 0)
  assert_eq(tree.flush_patches(), 1)
  assert_eq(mock.prop_writes(), 1)
  assert_eq(mock.commits(), 1)
  assert_eq(mock.prop_of(win_kids[1], "text"), Some("v3"))

  // Focus inside portal dialog -> closing modal auto-blurs and removes from `overlay_id`!
  tree.set_focused(Some(dlg_id))
  tree.reconcile(view(false))
  assert_eq(mock.blurred_ids(), [dlg_id])
  assert_eq(mock.children_of(overlay_id).length(), 0)
  tree.dispose()
}

///|
test "dyn_props never clobbered on static reconcile and stable event trampoline avoids re-binding" {
  let g = @Reactive.Graph::new()
  let sig = g.signal("live")
  let mock : @Reconciler.MockHost[String, String, Int32] = @Reconciler.MockHost::new()
  let log : Array[Int32] = []
  let make_spec = fn(tag : String, mult : Int32) {
    @Reconciler.SpecNode::make(
      "btn",
      props=[("tag", tag)],
      dyn_props=[("label", fn() { Some(sig.get()) })],
      events=[("click", fn(x) { log.push(x * mult) })],
    )
  }
  let tree = @Reconciler.LiveTree::mount(
    mock.root_id(),
    mock.to_reconciler_host(),
    make_spec("v1", 2),
    graph=g,
  )
  let id = tree.root_node().unwrap()
  assert_eq(mock.prop_of(id, "label"), Some("live"))
  assert_eq(mock.event_binds(), 1)

  // Reconcile static prop + new closure: dyn_prop `"label"` MUST NOT be removed or rewritten,
  // and `set_events` MUST NOT be called again because event names ["click"] are unchanged!
  mock.reset_counters()
  tree.reconcile(make_spec("v2", 10))
  assert_eq(mock.prop_removals(), 0)
  assert_eq(mock.prop_writes(), 1) // only `"tag"` changed
  assert_eq(mock.event_binds(), 0)
  assert_eq(mock.prop_of(id, "label"), Some("live"))
  assert_true(tree.dispatch_event(id, "click", 3))
  assert_eq(log, [30])
  tree.dispose()
}

///|
test "in-place container elision materialization and re-elision preserve child host nodes and focus" {
  let mock : @Reconciler.MockHost[String, String, Unit] = @Reconciler.MockHost::new()
  let host = mock.to_reconciler_host(is_virtual=fn(
    kind,
    props,
    dyn_props,
    evs,
  ) {
    kind == "group" &&
    props.is_empty() &&
    dyn_props.is_empty() &&
    evs.is_empty()
  })
  let leaf1 = @Reconciler.SpecNode::make("input", key="l1", props=[("v", "a")])
  let leaf2 = @Reconciler.SpecNode::make("leaf", key="l2", props=[("v", "b")])
  let tree = @Reconciler.LiveTree::mount(
    mock.root_id(),
    host,
    @Reconciler.SpecNode::make("root", children=[
      @Reconciler.SpecNode::make("group", key="g", children=[leaf1, leaf2]),
    ]),
  )
  let root_id = tree.root_node().unwrap()
  let orig_kids = mock.children_of(root_id)
  let input_id = orig_kids[0]
  let leaf2_id = orig_kids[1]
  tree.set_focused(Some(input_id))

  // Virtual -> Materialized: child IDs and focus MUST be preserved (0 child destroys, 0 blurs)!
  tree.reconcile(
    @Reconciler.SpecNode::make("root", children=[
      @Reconciler.SpecNode::make("group", key="g", props=[("bg", "hover")], children=[
        leaf1, leaf2,
      ]),
    ]),
  )
  let grp_id = mock.children_of(root_id)[0]
  assert_eq(mock.kind_of(grp_id), Some("group"))
  assert_eq(mock.children_of(grp_id), [input_id, leaf2_id])
  assert_eq(tree.focused(), Some(input_id))
  assert_eq(mock.blurred_ids().length(), 0)
  assert_eq(mock.destroyed_ids().length(), 0)

  // Materialized -> Virtual: children reparented back to root, IDs and focus STILL preserved!
  tree.reconcile(
    @Reconciler.SpecNode::make("root", children=[
      @Reconciler.SpecNode::make("group", key="g", children=[leaf1, leaf2]),
    ]),
  )
  assert_eq(mock.children_of(root_id), [input_id, leaf2_id])
  assert_eq(tree.focused(), Some(input_id))
  assert_eq(mock.destroyed_ids(), [grp_id])
  tree.dispose()
}

///|
test "keep_alive parks owners and host nodes offscreen, auto-blurs, revives intact, and evicts cleanly" {
  let g = @Reactive.Graph::new()
  let tick = g.signal("t0")
  let base_slots = g.topology().slots().0
  let hits = Ref(0)
  let mock : @Reconciler.MockHost[String, String, Unit] = @Reconciler.MockHost::new()
  let tab_a = fn() {
    @Reconciler.SpecNode::make("tab", key="a", keep_alive=true, dyn_props=[
      (
        "tick",
        fn() {
          hits.val += 1
          Some(tick.get())
        },
      ),
    ])
  }
  let tab_b = fn() {
    @Reconciler.SpecNode::make("tab", key="b", props=[("name", "B")])
  }
  let tree = @Reconciler.LiveTree::mount(
    mock.root_id(),
    mock.to_reconciler_host(),
    @Reconciler.SpecNode::make("tabs", children=[tab_a()]),
    graph=g,
  )
  let tabs_id = tree.root_node().unwrap()
  let tab_a_id = mock.children_of(tabs_id)[0]
  assert_eq(hits.val, 1)
  tree.set_focused(Some(tab_a_id))

  // Switch to tab B -> tab A parks (auto-blurred, detached, NOT destroyed, owner parked)!
  tree.reconcile(@Reconciler.SpecNode::make("tabs", children=[tab_b()]))
  assert_eq(mock.blurred_ids(), [tab_a_id])
  assert_eq(tree.kept_count(), 1)
  assert_false(mock.destroyed_ids().contains(tab_a_id))

  // Signal updates while tab A is parked do NOT wake tab A's effect!
  ignore(tick.set("t1"))
  assert_eq(hits.val, 1)

  // Switch back to tab A -> exact same host node ID revived, owner unparks and flushes `"t1"`!
  tree.reconcile(@Reconciler.SpecNode::make("tabs", children=[tab_a()]))
  assert_eq(tree.kept_count(), 0)
  assert_eq(mock.children_of(tabs_id), [tab_a_id])
  assert_eq(mock.prop_of(tab_a_id, "tick"), Some("t1"))
  assert_true(hits.val >= 2)

  // Park tab A again, then explicitly evict -> destroyed & zero leaked graph slots after dispose!
  tree.reconcile(@Reconciler.SpecNode::make("tabs", children=[tab_b()]))
  assert_eq(tree.evict_kept("a"), 1)
  assert_eq(tree.kept_count(), 0)
  assert_true(mock.destroyed_ids().contains(tab_a_id))
  tree.dispose()
  assert_eq(mock.live_node_count(), 0)
  assert_eq(g.topology().slots().0, base_slots)
}

///|
test "200-step deterministic randomized stress test preserves tree invariants with zero leaks" {
  let g = @Reactive.Graph::new()
  let sig = g.signal("s0")
  let base_slots = g.topology().slots().0
  let mock : @Reconciler.MockHost[String, String, Unit] = @Reconciler.MockHost::new()
  let overlay_id = mock.alloc_container()
  let host = mock.to_reconciler_host(is_virtual=fn(
    kind,
    props,
    dyn_props,
    evs,
  ) {
    kind == "vwrap" &&
    props.is_empty() &&
    dyn_props.is_empty() &&
    evs.is_empty()
  })
  let mut seed : Int64 = 0x5DEECE66DL
  let next_rand = fn(bound : Int32) -> Int32 {
    seed = (seed * 1103515245L + 12345L) & 0x7FFFFFFFL
    (seed % bound.to_int64()).to_int()
  }
  let pool = ["k0", "k1", "k2", "k3", "k4", "k5", "k6", "k7"]
  let build_step = fn(
    step : Int32,
  ) -> (@Reconciler.SpecNode[Int32, String, String, Unit], Array[String], Int32) {
    // Pick a random permutation/subset of keys, some wrapped in virtual containers, some portals.
    let chosen : Array[String] = []
    let used : Map[String, Bool] = Map([])
    let n = next_rand(7)
    for _i = 0; _i < n; _i = _i + 1 {
      let k = pool[next_rand(pool.length())]
      if !used.contains(k) {
        used[k] = true
        chosen.push(k)
      }
    }
    let kids : Array[@Reconciler.SpecNode[Int32, String, String, Unit]] = []
    let expected_direct : Array[String] = []
    let mut expected_portals = 0
    for k in chosen {
      let mode = next_rand(4)
      let keep = next_rand(2) == 1
      if mode == 0 {
        // Virtual wrapper (elided) containing 1 leaf
        kids.push(
          @Reconciler.SpecNode::make("vwrap", key="w-" + k, keep_alive=keep, children=[
            @Reconciler.SpecNode::make("leaf", key=k, props=[
              ("id", k),
              ("step", step.to_string()),
            ]),
          ]),
        )
        expected_direct.push(k)
      } else if mode == 1 {
        // Materialized wrapper (has prop)
        kids.push(
          @Reconciler.SpecNode::make(
            "vwrap",
            key="w-" + k,
            keep_alive=keep,
            props=[("bg", "on")],
            children=[
              @Reconciler.SpecNode::make("leaf", key=k, props=[("id", k)]),
            ],
          ),
        )
        expected_direct.push("w-" + k)
      } else if mode == 2 {
        // Portal node into overlay_id
        kids.push(
          @Reconciler.SpecNode::make(
            "portal",
            key="p-" + k,
            portal_target=overlay_id,
            props=[("id", k)],
          ),
        )
        expected_portals += 1
      } else {
        // Direct leaf with reactive dyn_prop
        kids.push(
          @Reconciler.SpecNode::make(
            "leaf",
            key=k,
            keep_alive=keep,
            props=[("id", k)],
            dyn_props=[("sig", fn() { Some(sig.get()) })],
          ),
        )
        expected_direct.push(k)
      }
    }
    (
      @Reconciler.SpecNode::make("root", children=kids),
      expected_direct,
      expected_portals,
    )
  }

  let (init_spec, init_dir, init_portals) = build_step(0)
  let tree = @Reconciler.LiveTree::mount(
    mock.root_id(),
    host,
    init_spec,
    graph=g,
    auto_flush=false,
  )
  let root_id = tree.root_node().unwrap()
  assert_eq(mock.children_of(root_id).length(), init_dir.length())
  assert_eq(mock.children_of(overlay_id).length(), init_portals)

  for step = 1; step <= 200; step = step + 1 {
    if step % 5 == 0 {
      ignore(sig.set("s" + step.to_string()))
    }
    if step % 7 == 0 {
      ignore(tree.flush_patches())
    }
    let (spec, exp_dir, exp_portals) = build_step(step)
    tree.reconcile(spec)
    let actual_kids = mock.children_of(root_id)
    assert_eq(actual_kids.length(), exp_dir.length())
    assert_eq(mock.children_of(overlay_id).length(), exp_portals)
    // Verify exact order of direct materialized children!
    for i = 0; i < exp_dir.length(); i = i + 1 {
      let exp = exp_dir[i]
      if exp.has_prefix("w-") {
        assert_eq(mock.kind_of(actual_kids[i]), Some("vwrap"))
      } else {
        assert_eq(mock.prop_of(actual_kids[i], "id"), Some(exp))
      }
    }
    // Randomly focus a child to stress auto-blur on unmount/park.
    if !actual_kids.is_empty() && step % 3 == 0 {
      tree.set_focused(Some(actual_kids[next_rand(actual_kids.length())]))
    }
  }

  tree.dispose()
  assert_eq(mock.live_node_count(), 0)
  assert_eq(mock.children_of(overlay_id).length(), 0)
  assert_eq(tree.kept_count(), 0)
  assert_eq(g.topology().slots().0, base_slots)
}

///|
test "ref_name registry tracks mount, rename, elision, park/revive, and unmount" {
  let mock : @Reconciler.MockHost[String, String, Unit] = @Reconciler.MockHost::new()
  let host = mock.to_reconciler_host(is_virtual=fn(
    kind,
    props,
    dyn_props,
    evs,
  ) {
    kind == "vwrap" &&
    props.is_empty() &&
    dyn_props.is_empty() &&
    evs.is_empty()
  })
  let tree = @Reconciler.LiveTree::mount(
    mock.root_id(),
    host,
    @Reconciler.SpecNode::make("root", children=[
      @Reconciler.SpecNode::make(
        "vwrap",
        key="w",
        ref_name="box",
        keep_alive=true,
        props=[("bg", "1")],
        children=[
          @Reconciler.SpecNode::make("input", key="in", ref_name="search"),
        ],
      ),
    ]),
  )
  let box_id = tree.node_by_ref("box").unwrap()
  let search_id = tree.node_by_ref("search").unwrap()
  assert_eq(mock.kind_of(box_id), Some("vwrap"))
  assert_eq(mock.kind_of(search_id), Some("input"))

  // Dropping props while keeping `ref_name` keeps `vwrap` materialized (B-P0-03).
  tree.reconcile(
    @Reconciler.SpecNode::make("root", children=[
      @Reconciler.SpecNode::make(
        "vwrap",
        key="w",
        ref_name="box",
        keep_alive=true,
        children=[
          @Reconciler.SpecNode::make("input", key="in", ref_name="search"),
        ],
      ),
    ]),
  )
  assert_eq(tree.node_by_ref("box"), Some(box_id))
  assert_eq(tree.node_by_ref("search"), Some(search_id))

  // Rename ref on materialized `vwrap`.
  tree.reconcile(
    @Reconciler.SpecNode::make("root", children=[
      @Reconciler.SpecNode::make(
        "vwrap",
        key="w",
        ref_name="box2",
        keep_alive=true,
        children=[
          @Reconciler.SpecNode::make("input", key="in", ref_name="search"),
        ],
      ),
    ]),
  )
  assert_eq(tree.node_by_ref("box"), None)
  assert_eq(tree.node_by_ref("box2"), Some(box_id))

  // Dropping `ref_name` allows `vwrap` to elide -> "box2" ref disappears, child "search" ref stays intact!
  tree.reconcile(
    @Reconciler.SpecNode::make("root", children=[
      @Reconciler.SpecNode::make("vwrap", key="w", keep_alive=true, children=[
        @Reconciler.SpecNode::make("input", key="in", ref_name="search"),
      ]),
    ]),
  )
  assert_eq(tree.node_by_ref("box2"), None)
  assert_eq(tree.node_by_ref("search"), Some(search_id))

  // Park `vwrap` -> child "search" ref is unregistered while offscreen!
  tree.reconcile(@Reconciler.SpecNode::make("root", children=[]))
  assert_eq(tree.node_by_ref("search"), None)

  // Revive -> child "search" ref returns with exact same host node ID!
  tree.reconcile(
    @Reconciler.SpecNode::make("root", children=[
      @Reconciler.SpecNode::make("vwrap", key="w", keep_alive=true, children=[
        @Reconciler.SpecNode::make("input", key="in", ref_name="search"),
      ]),
    ]),
  )
  assert_eq(tree.node_by_ref("search"), Some(search_id))
  tree.dispose()
  assert_eq(tree.node_by_ref("search"), None)
}

///|
test "portal inside keep_alive tab detaches on park and re-attaches on revive" {
  let mock : @Reconciler.MockHost[String, String, Unit] = @Reconciler.MockHost::new()
  let overlay_id = mock.alloc_container()
  let tab_with_modal = fn() {
    @Reconciler.SpecNode::make("tab", key="t1", keep_alive=true, children=[
      @Reconciler.SpecNode::make("text", key="lbl", props=[("v", "Tab1")]),
      @Reconciler.SpecNode::make(
        "dialog",
        key="modal",
        portal_target=overlay_id,
        props=[("title", "Confirm")],
      ),
    ])
  }
  let tree = @Reconciler.LiveTree::mount(
    mock.root_id(),
    mock.to_reconciler_host(),
    @Reconciler.SpecNode::make("tabs", children=[tab_with_modal()]),
  )
  assert_eq(mock.children_of(overlay_id).length(), 1)
  let modal_id = mock.children_of(overlay_id)[0]

  // Switch away -> nested portal detaches from overlay_id (does NOT stay floating!).
  tree.reconcile(
    @Reconciler.SpecNode::make("tabs", children=[
      @Reconciler.SpecNode::make("tab", key="t2"),
    ]),
  )
  assert_eq(mock.children_of(overlay_id).length(), 0)
  assert_false(mock.destroyed_ids().contains(modal_id))

  // Switch back -> exact same modal_id re-attaches into overlay_id!
  tree.reconcile(
    @Reconciler.SpecNode::make("tabs", children=[tab_with_modal()]),
  )
  assert_eq(mock.children_of(overlay_id), [modal_id])
  tree.dispose()
  assert_eq(mock.live_node_count(), 0)
}

///|
test "RowPosition signals update in a single batch on splice and clean up on dispose" {
  let g = @Reactive.Graph::new()
  let base_slots = g.topology().slots().0
  let mock : @Reconciler.MockHost[String, String, Unit] = @Reconciler.MockHost::new()
  let row = fn(k : String) { @Reconciler.SpecNode::make("row", key=k) }
  let tree = @Reconciler.LiveTree::mount(
    mock.root_id(),
    mock.to_reconciler_host(),
    @Reconciler.SpecNode::make("list", children=[row("a"), row("b"), row("c")]),
    graph=g,
  )
  let list_id = tree.root_node().unwrap()
  let b_id = mock.children_of(list_id)[1]
  let pos_b = tree.row_position(b_id).unwrap()
  assert_eq(pos_b.index(), 1)
  assert_eq(pos_b.count(), 3)

  let runs = Ref(0)
  let (obs_owner, _) = g.root(fn() {
    ignore(
      g.effect(fn() {
        let _ = pos_b.index()
        let _ = pos_b.count()
        runs.val += 1
      }),
    )
  })
  assert_eq(runs.val, 1)

  // Prepend "z" -> `b` moves from index 1 -> 2 and count 3 -> 4 in ONE batched effect run!
  tree.reconcile(
    @Reconciler.SpecNode::make("list", children=[
      row("z"),
      row("a"),
      row("b"),
      row("c"),
    ]),
  )
  assert_eq(pos_b.index(), 2)
  assert_eq(pos_b.count(), 4)
  assert_eq(runs.val, 2)

  obs_owner.dispose()
  tree.dispose()
  assert_eq(g.topology().slots().0, base_slots)
}

///|
test "1000-row keyed list prepend and swap perform O(1) host moves with zero leaks" {
  let mock : @Reconciler.MockHost[String, String, Unit] = @Reconciler.MockHost::new()
  let make_rows = fn(keys : Array[String]) {
    let kids : Array[@Reconciler.SpecNode[Int32, String, String, Unit]] = []
    for k in keys {
      kids.push(@Reconciler.SpecNode::make("row", key=k, props=[("k", k)]))
    }
    @Reconciler.SpecNode::make("list", children=kids)
  }
  let keys : Array[String] = []
  for i = 0; i < 1000; i = i + 1 {
    keys.push("r" + i.to_string())
  }
  let tree = @Reconciler.LiveTree::mount(
    mock.root_id(),
    mock.to_reconciler_host(),
    make_rows(keys),
  )
  let list_id = tree.root_node().unwrap()
  assert_eq(mock.children_of(list_id).length(), 1000)

  // Prepend 1 row to 1,000 existing rows -> LIS keeps all 1,000 in place, ONLY 1 insert_before!
  mock.reset_counters()
  let prepended : Array[String] = ["new-top"]
  for k in keys {
    prepended.push(k)
  }
  tree.reconcile(make_rows(prepended))
  assert_eq(mock.children_of(list_id).length(), 1001)
  assert_eq(mock.moves(), 1)
  assert_eq(mock.prop_writes(), 1)

  // Swap first and last of 1,001 rows -> <= 2 host moves!
  mock.reset_counters()
  let last_idx = prepended.length() - 1
  let tmp = prepended[0]
  prepended[0] = prepended[last_idx]
  prepended[last_idx] = tmp
  tree.reconcile(make_rows(prepended))
  assert_true(mock.moves() <= 2)
  assert_eq(mock.prop_writes(), 0)

  tree.dispose()
  assert_eq(mock.live_node_count(), 0)
}

///|
test "on_mount runs on materialization, survives keep_alive park, cleans up on elision/evict/dispose" {
  let mock : @Reconciler.MockHost[String, String, Unit] = @Reconciler.MockHost::new()
  let is_virtual_box = fn(
    kind : String,
    props : ArrayView[(String, String)],
    dyn_props : ArrayView[(String, () -> String?)],
    events : ArrayView[(String, (Unit) -> Unit)],
  ) {
    kind == "box" &&
    props.is_empty() &&
    dyn_props.is_empty() &&
    events.is_empty()
  }
  let log : Array[String] = []
  let mount_hook = fn(label : String) {
    fn(id : Int32) {
      log.push("mount:" + label + ":" + id.to_string())
      fn() { log.push("cleanup:" + label + ":" + id.to_string()) }
    }
  }
  let make_tab = fn(k : String, materialized : Bool) {
    let props : Array[(String, String)] = if materialized {
      [("bg", "blue")]
    } else {
      []
    }
    let on_mount : ((Int32) -> () -> Unit)? = if materialized {
      Some(mount_hook(k))
    } else {
      None
    }
    @Reconciler.SpecNode::make(
      "box",
      key=k,
      keep_alive=true,
      props~,
      on_mount?,
      children=[
        @Reconciler.SpecNode::make(
          "leaf",
          key=k + "-leaf",
          on_mount=mount_hook(k + "-leaf"),
        ),
      ],
    )
  }
  let tree = @Reconciler.LiveTree::mount(
    mock.root_id(),
    mock.to_reconciler_host(is_virtual=is_virtual_box),
    @Reconciler.SpecNode::make("tabs", children=[make_tab("t1", true)]),
  )
  let tabs_id = tree.root_node().unwrap()
  let t1_id = mock.children_of(tabs_id)[0]
  let leaf_id = mock.children_of(t1_id)[0]
  // Bottom-up mount order: child mounts before parent (matching React useEffect / AppKit).
  assert_eq(log, [
    "mount:t1-leaf:" + leaf_id.to_string(),
    "mount:t1:" + t1_id.to_string(),
  ])

  // Switch away -> keep_alive parks t1: NO cleanup, NO re-mount!
  log.clear()
  tree.reconcile(
    @Reconciler.SpecNode::make("tabs", children=[make_tab("t2", false)]),
  )
  let t2_leaf_id = mock.children_of(tabs_id)[0]
  // t2 is virtual (no props), so only t2-leaf mounts; t1 is parked (not cleaned up).
  assert_eq(log, ["mount:t2-leaf:" + t2_leaf_id.to_string()])

  // Switch back to t1 (now virtual: with_bg=false) -> t1 revives AND elides in-place -> t1 cleans up, t1-leaf stays alive!
  log.clear()
  tree.reconcile(
    @Reconciler.SpecNode::make("tabs", children=[make_tab("t1", false)]),
  )
  assert_eq(log, ["cleanup:t1:" + t1_id.to_string()])

  // Re-materialize t1 (with_bg=true) -> t1 runs on_mount with new host id; t1-leaf untouched!
  log.clear()
  tree.reconcile(
    @Reconciler.SpecNode::make("tabs", children=[make_tab("t1", true)]),
  )
  let t1_new_id = mock.children_of(tabs_id)[0]
  assert_eq(log, ["mount:t1:" + t1_new_id.to_string()])

  // Evict parked t2 -> t2-leaf cleans up!
  log.clear()
  assert_eq(tree.evict_kept("t2"), 1)
  assert_eq(log, ["cleanup:t2-leaf:" + t2_leaf_id.to_string()])

  // Dispose tree -> remaining t1 and t1-leaf clean up.
  log.clear()
  tree.dispose()
  assert_true(log.contains("cleanup:t1:" + t1_new_id.to_string()))
  assert_true(log.contains("cleanup:t1-leaf:" + leaf_id.to_string()))
  assert_eq(mock.live_node_count(), 0)
}

///|
test "tab_index focus_order sorts positive ranks before 0, skips negative, elided, and parked" {
  let mock : @Reconciler.MockHost[String, String, Unit] = @Reconciler.MockHost::new()
  let tree = @Reconciler.LiveTree::mount(
    mock.root_id(),
    mock.to_reconciler_host(is_virtual=fn(kind, props, dyn_props, events) {
      kind == "box" &&
      props.is_empty() &&
      dyn_props.is_empty() &&
      events.is_empty()
    }),
    @Reconciler.SpecNode::make("form", children=[
      @Reconciler.SpecNode::make("input", key="a", ref_name="a", tab_index=0),
      @Reconciler.SpecNode::make(
        "input",
        key="neg",
        ref_name="neg",
        tab_index=-1,
      ),
      @Reconciler.SpecNode::make(
        "box",
        key="vwrap", // virtual container without tab_index is elided, must not appear
        children=[
          @Reconciler.SpecNode::make(
            "input",
            key="p2",
            ref_name="p2",
            tab_index=2,
          ),
          @Reconciler.SpecNode::make(
            "input",
            key="p1a",
            ref_name="p1a",
            tab_index=1,
          ),
        ],
      ),
      @Reconciler.SpecNode::make(
        "input",
        key="p1b",
        ref_name="p1b",
        tab_index=1,
      ),
      @Reconciler.SpecNode::make(
        "input",
        key="b",
        ref_name="b",
        keep_alive=true,
        tab_index=0,
      ),
    ]),
  )
  let id_a = tree.node_by_ref("a").unwrap()
  let id_p2 = tree.node_by_ref("p2").unwrap()
  let id_p1a = tree.node_by_ref("p1a").unwrap()
  let id_p1b = tree.node_by_ref("p1b").unwrap()
  let id_b = tree.node_by_ref("b").unwrap()
  // Expected order: rank 1 (p1a, p1b), rank 2 (p2), rank 0 (a, b). neg & elided vwrap excluded.
  assert_eq(tree.focus_order(), [id_p1a, id_p1b, id_p2, id_a, id_b])

  // Park `b` via keep_alive -> disappears from focus_order.
  tree.reconcile(
    @Reconciler.SpecNode::make("form", children=[
      @Reconciler.SpecNode::make("input", key="a", ref_name="a", tab_index=0),
      @Reconciler.SpecNode::make(
        "input",
        key="p1b",
        ref_name="p1b",
        tab_index=1,
      ),
    ]),
  )
  assert_eq(tree.focus_order(), [id_p1b, id_a])
  tree.dispose()
  assert_eq(tree.focus_order(), [])
  assert_eq(mock.live_node_count(), 0)
}

///|
test "TreeStats accurately tracks materialized, virtual, kept, refs, patches, and owners" {
  let g = @Reactive.Graph::new()
  let sig = g.signal("v1")
  let mock : @Reconciler.MockHost[String, String, Unit] = @Reconciler.MockHost::new()
  let tree = @Reconciler.LiveTree::mount(
    mock.root_id(),
    mock.to_reconciler_host(is_virtual=fn(kind, props, dyn_props, events) {
      kind == "box" &&
      props.is_empty() &&
      dyn_props.is_empty() &&
      events.is_empty()
    }),
    @Reconciler.SpecNode::make("root", children=[
      @Reconciler.SpecNode::make("box", key="v1", children=[
        @Reconciler.SpecNode::make("text", key="t1", ref_name="txt", dyn_props=[
          ("value", fn() { Some(sig.get()) }),
        ]),
      ]),
      @Reconciler.SpecNode::make("panel", key="k1", keep_alive=true),
    ]),
    graph=g,
    auto_flush=false,
  )
  // Mutating a signal with auto_flush=false queues a pending patch until flush_patches().
  ignore(sig.set("v2"))
  assert_eq(tree.stats().pending_patches, 1)
  assert_eq(tree.flush_patches(), 1)

  let txt_id = tree.node_by_ref("txt").unwrap()
  let _ = tree.row_position(txt_id)
  let s1 = tree.stats()
  assert_eq(s1.total_live_nodes, 4) // root, v1(virtual), t1, k1
  assert_eq(s1.materialized_nodes, 3)
  assert_eq(s1.virtual_nodes, 1)
  assert_eq(s1.kept_subtrees, 0)
  assert_eq(s1.active_refs, 1)
  assert_eq(s1.pending_patches, 0)
  assert_eq(s1.active_dyn_owners, 1)
  assert_eq(s1.active_pos_owners, 1)

  // Park k1 -> total_live_nodes drops to 3, kept_subtrees becomes 1
  tree.reconcile(
    @Reconciler.SpecNode::make("root", children=[
      @Reconciler.SpecNode::make("box", key="v1", children=[
        @Reconciler.SpecNode::make("text", key="t1", ref_name="txt", dyn_props=[
          ("value", fn() { Some(sig.get()) }),
        ]),
      ]),
    ]),
  )
  let _ = tree.flush_patches()
  let s2 = tree.stats()
  assert_eq(s2.total_live_nodes, 3)
  assert_eq(s2.kept_subtrees, 1)

  tree.dispose()
  let s3 = tree.stats()
  assert_eq(s3.total_live_nodes, 0)
  assert_eq(s3.materialized_nodes, 0)
  assert_eq(s3.active_refs, 0)
  assert_eq(s3.active_dyn_owners, 0)
  assert_eq(s3.active_pos_owners, 0)
  assert_eq(mock.live_node_count(), 0)
}

///|
test "duplicate keys reconcile safely without crashing or leaking host nodes" {
  let mock : @Reconciler.MockHost[String, String, Unit] = @Reconciler.MockHost::new()
  let tree = @Reconciler.LiveTree::mount(
    mock.root_id(),
    mock.to_reconciler_host(),
    @Reconciler.SpecNode::make("list", children=[
      @Reconciler.SpecNode::make("row", key="dup", props=[("v", "1")]),
      @Reconciler.SpecNode::make("row", key="dup", props=[("v", "2")]),
      @Reconciler.SpecNode::make("row", key="ok", props=[("v", "3")]),
    ]),
  )
  let list_id = tree.root_node().unwrap()
  assert_eq(mock.children_of(list_id).length(), 3)

  // Reconcile to a different duplicate/unique mix
  tree.reconcile(
    @Reconciler.SpecNode::make("list", children=[
      @Reconciler.SpecNode::make("row", key="ok", props=[("v", "3")]),
      @Reconciler.SpecNode::make("row", key="dup", props=[("v", "4")]),
    ]),
  )
  let kids = mock.children_of(list_id)
  assert_eq(kids.length(), 2)
  assert_eq(mock.prop_of(kids[0], "v"), Some("3"))
  assert_eq(mock.prop_of(kids[1], "v"), Some("4"))

  tree.dispose()
  assert_eq(mock.live_node_count(), 0)
}

///|
test "3-level nested virtual container reordering keeps flat host order exact" {
  let mock : @Reconciler.MockHost[String, String, Unit] = @Reconciler.MockHost::new()
  let leaf = fn(k : String) {
    @Reconciler.SpecNode::make("leaf", key=k, props=[("k", k)])
  }
  let group = fn(gk : String, items : Array[String]) {
    let inner : Array[@Reconciler.SpecNode[Int32, String, String, Unit]] = []
    for k in items {
      inner.push(
        @Reconciler.SpecNode::make("box", key="w-" + k, children=[leaf(k)]),
      )
    }
    @Reconciler.SpecNode::make("box", key=gk, children=[
      @Reconciler.SpecNode::make("box", key=gk + "-mid", children=inner),
    ])
  }
  let tree = @Reconciler.LiveTree::mount(
    mock.root_id(),
    mock.to_reconciler_host(is_virtual=fn(kind, props, dyn_props, events) {
      kind == "box" &&
      props.is_empty() &&
      dyn_props.is_empty() &&
      events.is_empty()
    }),
    @Reconciler.SpecNode::make("root", children=[
      group("g1", ["a", "b"]),
      group("g2", ["c", "d"]),
    ]),
  )
  let root_id = tree.root_node().unwrap()
  let read_keys = fn() {
    mock.children_of(root_id).map(fn(id) { mock.prop_of(id, "k").unwrap() })
  }
  assert_eq(read_keys(), ["a", "b", "c", "d"])

  // Reverse groups AND reverse inner items inside 3 levels of virtual boxes!
  tree.reconcile(
    @Reconciler.SpecNode::make("root", children=[
      group("g2", ["d", "e", "c"]),
      group("g1", ["b", "a"]),
    ]),
  )
  assert_eq(read_keys(), ["d", "e", "c", "b", "a"])

  tree.dispose()
  assert_eq(mock.live_node_count(), 0)
}

///|
test "auto_flush dyn_props and controlled echo-back wrap mutations in begin_commit/end_commit" {
  let g = @Reactive.Graph::new()
  let label_sig = g.signal("init")
  let mock : @Reconciler.MockHost[String, String, String] = @Reconciler.MockHost::new()
  let tree = @Reconciler.LiveTree::mount(
    mock.root_id(),
    mock.to_reconciler_host(is_controlled_prop=fn(kind, key) {
      kind == "input" && key == "value"
    }),
    @Reconciler.SpecNode::make("form", children=[
      @Reconciler.SpecNode::make("text", key="lbl", dyn_props=[
        ("text", fn() { Some(label_sig.get()) }),
      ]),
      @Reconciler.SpecNode::make("input", key="inp", props=[("value", "locked")]),
      @Reconciler.SpecNode::make("text", key="twin", dyn_props=[
        ("text", fn() { Some(label_sig.get() + "!") }),
      ]),
    ]),
    graph=g,
    auto_flush=true,
  )
  let form_id = tree.root_node().unwrap()
  let input_id = mock.children_of(form_id)[1]
  mock.reset_counters()

  // Reactive dyn_props update under auto_flush=true runs inside begin_commit..end_commit.
  // All that one change touches is one commit.
  ignore(label_sig.set("updated"))
  assert_eq(mock.commits(), 1)
  assert_eq(mock.prop_writes(), 2)

  // Controlled-widget echo-back also runs inside begin_commit..end_commit.
  mock.reset_counters()
  tree.notify_controlled_change(input_id, "value", "rejected", fn() { () })
  assert_eq(mock.commits(), 1)
  assert_eq(mock.prop_writes(), 1)
  assert_eq(mock.prop_of(input_id, "value"), Some("locked"))

  tree.dispose()
  assert_eq(mock.live_node_count(), 0)
}

///|
test "Fix 1: keep_alive park overwrite destroys displaced parked subtree without leaks" {
  let g = @Reactive.Graph::new()
  let sig = g.signal("v0")
  let base_slots = g.topology().slots().0
  let cleanups = Ref(0)
  let mock : @Reconciler.MockHost[String, String, Unit] = @Reconciler.MockHost::new()
  let make_dup = fn(tag : String) {
    @Reconciler.SpecNode::make(
      "tab",
      key="dup",
      keep_alive=true,
      props=[("tag", tag)],
      dyn_props=[("s", fn() { Some(sig.get()) })],
      on_mount=fn(_) { fn() { cleanups.val += 1 } },
    )
  }
  let tree = @Reconciler.LiveTree::mount(
    mock.root_id(),
    mock.to_reconciler_host(),
    @Reconciler.SpecNode::make("tabs", children=[make_dup("1"), make_dup("2")]),
    graph=g,
  )
  let root_id = tree.root_node().unwrap()
  let ids = mock.children_of(root_id)
  assert_eq(ids.length(), 2)

  // Removing both duplicate keep_alive nodes parks the first, then overwrites it with the second:
  // the overwritten first subtree must be destroyed immediately (zero host or reactive leak).
  tree.reconcile(@Reconciler.SpecNode::make("tabs", children=[]))
  assert_eq(tree.kept_count(), 1)
  assert_eq(cleanups.val, 1)
  assert_true(mock.destroyed_ids().contains(ids[0]))
  assert_false(mock.destroyed_ids().contains(ids[1]))
  // Only root + 1 parked node remain live in the host.
  assert_eq(mock.live_node_count(), 2)

  tree.dispose()
  assert_eq(cleanups.val, 2)
  assert_eq(mock.live_node_count(), 0)
  assert_eq(g.topology().slots().0, base_slots)
}

///|
test "Fix 2: duplicate keys preserve FIFO order without unmount/remount churn" {
  let mock : @Reconciler.MockHost[String, String, Unit] = @Reconciler.MockHost::new()
  let tree = @Reconciler.LiveTree::mount(
    mock.root_id(),
    mock.to_reconciler_host(),
    @Reconciler.SpecNode::make("list", children=[
      @Reconciler.SpecNode::make("row", key="dup", props=[("v", "a")]),
      @Reconciler.SpecNode::make("row", key="dup", props=[("v", "b")]),
      @Reconciler.SpecNode::make("row", key="ok", props=[("v", "c")]),
    ]),
  )
  let list_id = tree.root_node().unwrap()
  let init = mock.children_of(list_id)
  assert_eq(init.length(), 3)

  // Steady-state with duplicate keys: exact 1-to-1 match, zero moves, zero destroys.
  mock.reset_counters()
  tree.reconcile(
    @Reconciler.SpecNode::make("list", children=[
      @Reconciler.SpecNode::make("row", key="dup", props=[("v", "a2")]),
      @Reconciler.SpecNode::make("row", key="dup", props=[("v", "b2")]),
      @Reconciler.SpecNode::make("row", key="ok", props=[("v", "c")]),
    ]),
  )
  assert_eq(mock.children_of(list_id), init)
  assert_eq(mock.moves(), 0)
  assert_eq(mock.destroyed_ids().length(), 0)

  // Reorder around duplicate keys: both dups stay alive in original FIFO order [init[0], init[1]].
  mock.reset_counters()
  tree.reconcile(
    @Reconciler.SpecNode::make("list", children=[
      @Reconciler.SpecNode::make("row", key="ok", props=[("v", "c")]),
      @Reconciler.SpecNode::make("row", key="dup", props=[("v", "a3")]),
      @Reconciler.SpecNode::make("row", key="dup", props=[("v", "b3")]),
    ]),
  )
  assert_eq(mock.children_of(list_id), [init[2], init[0], init[1]])
  assert_eq(mock.destroyed_ids().length(), 0)

  // Drop one duplicate: first old dup (init[0]) survives, second old dup (init[1]) unmounts.
  tree.reconcile(
    @Reconciler.SpecNode::make("list", children=[
      @Reconciler.SpecNode::make("row", key="ok", props=[("v", "c")]),
      @Reconciler.SpecNode::make("row", key="dup", props=[("v", "a4")]),
    ]),
  )
  assert_eq(mock.children_of(list_id), [init[2], init[0]])
  assert_eq(mock.destroyed_ids(), [init[1]])

  tree.dispose()
  assert_eq(mock.live_node_count(), 0)
}

///|
test "Fix 3: commit and syncing guards stay balanced under re-entrant host callbacks" {
  let begins = Ref(0)
  let ends = Ref(0)
  let prop_writes = Ref(0)
  let reentrant_calls = Ref(0)
  let next_id = Ref(1)
  let tree_ref : Ref[@Reconciler.LiveTree[Int32, String, String, Unit]?] = Ref(
    None,
  )
  let host = @Reconciler.ReconcilerHost::make(
    create=fn(_) {
      let id = next_id.val
      next_id.val += 1
      id
    },
    insert_before=fn(_, _, _) { () },
    remove=fn(_, _) { () },
    destroy=fn(_) { () },
    set_prop=fn(node, key, val) {
      prop_writes.val += 1
      // Re-entrant controlled notification while `live.syncing` is active must be suppressed.
      match tree_ref.val {
        Some(t) =>
          t.notify_controlled_change(node, key, val, fn() {
            reentrant_calls.val += 1
          })
        None => ()
      }
    },
    remove_prop=fn(_, _) { () },
    begin_commit=fn() { begins.val += 1 },
    end_commit=fn() { ends.val += 1 },
    is_controlled_prop=fn(k, p) { k == "input" && p == "value" },
    node_id=fn(id) { id },
  )
  let tree = @Reconciler.LiveTree::mount(
    0,
    host,
    @Reconciler.SpecNode::make("input", props=[("value", "init")]),
  )
  tree_ref.val = Some(tree)
  let input_id = tree.root_node().unwrap()
  assert_eq(begins.val, ends.val)

  // Echo-back sets `live.syncing = true`; re-entrant `notify_controlled_change` inside `set_prop`
  // must be suppressed, and `live.syncing` must be cleared via `defer` so subsequent edits still work.
  let user_events = Ref(0)
  tree.notify_controlled_change(input_id, "value", "bad1", fn() {
    user_events.val += 1
  })
  assert_eq(user_events.val, 1)
  assert_eq(reentrant_calls.val, 0)
  assert_eq(begins.val, ends.val)

  // Subsequent controlled change still fires (syncing was properly cleared).
  tree.notify_controlled_change(input_id, "value", "bad2", fn() {
    user_events.val += 1
  })
  assert_eq(user_events.val, 2)
  assert_eq(reentrant_calls.val, 0)
  assert_eq(begins.val, ends.val)

  tree.dispose()
  assert_eq(begins.val, ends.val)
}

///|
test "Fix 4: keep_alive skips stale dyn_props flush, parks pos_owner & nested kept, handles incompatible and virtual revival" {
  let g = @Reactive.Graph::new()
  let sig = g.signal("v0")
  let base_slots = g.topology().slots().0
  let stale_hits = Ref(0)
  let fresh_hits = Ref(0)
  let inner_events = Ref(0)
  let mock : @Reconciler.MockHost[String, String, Unit] = @Reconciler.MockHost::new()
  let host = mock.to_reconciler_host(is_virtual=fn(
    kind,
    props,
    dyn_props,
    evs,
  ) {
    kind == "group" &&
    props.is_empty() &&
    dyn_props.is_empty() &&
    evs.is_empty()
  })

  // Mount outer keep_alive tab containing an active child and a nested keep_alive child.
  let tree = @Reconciler.LiveTree::mount(
    mock.root_id(),
    host,
    @Reconciler.SpecNode::make("root", children=[
      @Reconciler.SpecNode::make(
        "tab",
        key="outer",
        keep_alive=true,
        dyn_props=[
          (
            "t",
            fn() {
              stale_hits.val += 1
              Some(sig.get())
            },
          ),
        ],
        children=[
          @Reconciler.SpecNode::make("inner", key="nested", keep_alive=true, events=[
            ("click", fn(_) { inner_events.val += 1 }),
          ]),
        ],
      ),
      @Reconciler.SpecNode::make(
        "group",
        key="elide_me",
        keep_alive=true,
        props=[("bg", "card")],
        children=[@Reconciler.SpecNode::make("leaf", key="lf")],
      ),
      @Reconciler.SpecNode::make("box", key="mismatch", keep_alive=true),
    ]),
    graph=g,
  )
  let root_id = tree.root_node().unwrap()
  let top_ids = mock.children_of(root_id)
  let outer_id = top_ids[0]
  let nested_id = mock.children_of(outer_id)[0]
  let elide_group_id = top_ids[1]
  let elide_leaf_id = mock.children_of(elide_group_id)[0]
  let mismatch_id = top_ids[2]
  // Lazily create RowPosition on `outer` so `pos_owner` exists before parking.
  let pos = tree.row_position(outer_id).unwrap()
  assert_eq(pos.index(), 0)
  assert_eq(stale_hits.val, 1)

  // Park nested tab inside outer first.
  tree.reconcile(
    @Reconciler.SpecNode::make("root", children=[
      @Reconciler.SpecNode::make("tab", key="outer", keep_alive=true, dyn_props=[
        (
          "t",
          fn() {
            stale_hits.val += 1
            Some(sig.get())
          },
        ),
      ]),
      @Reconciler.SpecNode::make(
        "group",
        key="elide_me",
        keep_alive=true,
        props=[("bg", "card")],
        children=[@Reconciler.SpecNode::make("leaf", key="lf")],
      ),
      @Reconciler.SpecNode::make("box", key="mismatch", keep_alive=true),
    ]),
  )
  assert_eq(tree.kept_count(), 1)
  assert_false(tree.dispatch_event(nested_id, "click", ()))
  let stale_before_park = stale_hits.val

  // Now park all 3 top-level keep_alive subtrees (including outer's pos_owner and nested kept).
  tree.reconcile(@Reconciler.SpecNode::make("root", children=[]))
  assert_eq(tree.kept_count(), 4)
  assert_true(g.topology().parked_count() >= 2)
  ignore(sig.set("v1"))
  assert_eq(stale_hits.val, stale_before_park)

  // Revive:
  // 1. `outer` with a NEW dyn_props closure -> stale pre-park closure MUST NOT run!
  //    Nested `nested` remains parked inside `outer.kept` so dispatch_event still returns false.
  // 2. `elide_me` as virtual (`props=[]`) -> elides directly without attaching `elide_group_id`!
  // 3. `mismatch` with incompatible kind `"label"` -> destroyed & freshly mounted with 1 move!
  mock.reset_counters()
  tree.reconcile(
    @Reconciler.SpecNode::make("root", children=[
      @Reconciler.SpecNode::make("tab", key="outer", keep_alive=true, dyn_props=[
        (
          "t",
          fn() {
            fresh_hits.val += 1
            Some("fresh:" + sig.get())
          },
        ),
      ]),
      @Reconciler.SpecNode::make("group", key="elide_me", keep_alive=true, children=[
        @Reconciler.SpecNode::make("leaf", key="lf"),
      ]),
      @Reconciler.SpecNode::make("label", key="mismatch", keep_alive=true),
    ]),
  )
  // Stale closure never flushed on revival; fresh closure ran once with "v1".
  assert_eq(stale_hits.val, stale_before_park)
  assert_eq(fresh_hits.val, 1)
  assert_eq(mock.prop_of(outer_id, "t"), Some("fresh:v1"))
  // Nested kept subtree stayed parked (still 1 kept subtree, events suppressed).
  assert_eq(tree.kept_count(), 1)
  assert_false(tree.dispatch_event(nested_id, "click", ()))
  assert_eq(inner_events.val, 0)
  // `elide_me` destroyed its wrapper without attaching it, keeping `elide_leaf_id` intact!
  assert_true(mock.destroyed_ids().contains(elide_group_id))
  assert_false(mock.destroyed_ids().contains(elide_leaf_id))
  // `mismatch` destroyed old `"box"` and mounted fresh `"label"`.
  assert_true(mock.destroyed_ids().contains(mismatch_id))
  let after_ids = mock.children_of(root_id)
  assert_eq(after_ids.length(), 3)
  assert_eq(after_ids[0], outer_id)
  assert_eq(after_ids[1], elide_leaf_id)
  assert_eq(mock.kind_of(after_ids[2]), Some("label"))
  // Exact 3 moves: 1 attach outer, 1 reparent elide_leaf, 1 mount new mismatch label!
  assert_eq(mock.moves(), 3)

  tree.dispose()
  assert_eq(mock.live_node_count(), 0)
  assert_eq(g.topology().slots().0, base_slots)
}

///|
test "Fix 5: replacement blurs old before next.on_mount and non-LIS elision/replacement avoid double moves" {
  let mock : @Reconciler.MockHost[String, String, Unit] = @Reconciler.MockHost::new()
  let host = mock.to_reconciler_host(is_virtual=fn(
    kind,
    props,
    dyn_props,
    evs,
  ) {
    kind == "group" &&
    props.is_empty() &&
    dyn_props.is_empty() &&
    evs.is_empty()
  })
  let tree = @Reconciler.LiveTree::mount(
    mock.root_id(),
    host,
    @Reconciler.SpecNode::make("root", children=[
      @Reconciler.SpecNode::make("input", key="a"),
      @Reconciler.SpecNode::make("row", key="b"),
      @Reconciler.SpecNode::make("row", key="c"),
    ]),
  )
  let root_id = tree.root_node().unwrap()
  let ids0 = mock.children_of(root_id)
  let old_a = ids0[0]
  let b_id = ids0[1]
  let c_id = ids0[2]
  tree.set_focused(Some(old_a))

  // Replace `a` ("input" -> "textarea") AND move it to the end (LIS is [b, c], so `a` is !in_place),
  // while `next.on_mount` immediately focuses the new node.
  mock.reset_counters()
  tree.reconcile(
    @Reconciler.SpecNode::make("root", children=[
      @Reconciler.SpecNode::make("row", key="b"),
      @Reconciler.SpecNode::make("row", key="c"),
      @Reconciler.SpecNode::make("textarea", key="a", on_mount=fn(hnode) {
        tree.set_focused(Some(hnode))
        fn() { () }
      }),
    ]),
  )
  let ids1 = mock.children_of(root_id)
  assert_eq(ids1[0], b_id)
  assert_eq(ids1[1], c_id)
  assert_eq(mock.kind_of(ids1[2]), Some("textarea"))
  // Old `a` was blurred BEFORE `next.on_mount` focused the new node!
  assert_eq(mock.blurred_ids(), [old_a])
  assert_eq(tree.focused(), Some(ids1[2]))
  // Single insert directly at tail anchor (no redundant `move_live_before`)!
  assert_eq(mock.moves(), 1)

  // Now test non-LIS virtual -> materialized and materialized -> virtual direct placement.
  tree.reconcile(
    @Reconciler.SpecNode::make("root", children=[
      @Reconciler.SpecNode::make("group", key="g", children=[
        @Reconciler.SpecNode::make("leaf", key="l1"),
        @Reconciler.SpecNode::make("leaf", key="l2"),
      ]),
      @Reconciler.SpecNode::make("row", key="b"),
      @Reconciler.SpecNode::make("row", key="c"),
    ]),
  )
  let kids_v = mock.children_of(root_id)
  let l1 = kids_v[0]
  let l2 = kids_v[1]
  assert_eq(kids_v[2], b_id)
  assert_eq(kids_v[3], c_id)

  // Move virtual `g` to end (LIS is [b, c], so `g` is !in_place) AND materialize it:
  // 1 insert for `g` at tail + 2 reparents (`l1`, `l2`) into `g` = 3 moves (not 4!).
  mock.reset_counters()
  tree.reconcile(
    @Reconciler.SpecNode::make("root", children=[
      @Reconciler.SpecNode::make("row", key="b"),
      @Reconciler.SpecNode::make("row", key="c"),
      @Reconciler.SpecNode::make("group", key="g", props=[("bg", "x")], children=[
        @Reconciler.SpecNode::make("leaf", key="l1"),
        @Reconciler.SpecNode::make("leaf", key="l2"),
      ]),
    ]),
  )
  let kids_m = mock.children_of(root_id)
  assert_eq(kids_m.length(), 3)
  assert_eq(kids_m[0], b_id)
  assert_eq(kids_m[1], c_id)
  assert_eq(mock.children_of(kids_m[2]), [l1, l2])
  assert_eq(mock.moves(), 3)

  // Move materialized `g` back to front (LIS is [b, c], so `g` is !in_place) AND elide it:
  // 2 reparents (`l1`, `l2`) directly before `b_id` = 2 moves (not 4!).
  mock.reset_counters()
  tree.reconcile(
    @Reconciler.SpecNode::make("root", children=[
      @Reconciler.SpecNode::make("group", key="g", children=[
        @Reconciler.SpecNode::make("leaf", key="l1"),
        @Reconciler.SpecNode::make("leaf", key="l2"),
      ]),
      @Reconciler.SpecNode::make("row", key="b"),
      @Reconciler.SpecNode::make("row", key="c"),
    ]),
  )
  assert_eq(mock.children_of(root_id), [l1, l2, b_id, c_id])
  assert_eq(mock.moves(), 2)

  tree.dispose()
  assert_eq(mock.live_node_count(), 0)
}

///|
test "Fix 6: RowPosition is initialized before mount_node on_mount and initial dyn_props" {
  let g = @Reactive.Graph::new()
  let mock : @Reconciler.MockHost[String, String, Unit] = @Reconciler.MockHost::new()
  let tree = @Reconciler.LiveTree::mount(
    mock.root_id(),
    mock.to_reconciler_host(),
    @Reconciler.SpecNode::make("list"),
    graph=g,
  )
  let mount_positions : Array[(Int32, Int32)] = []
  let dyn_positions : Array[(Int32, Int32)] = []
  let make_row = fn(k : String, kind : String) {
    let id_ref : Ref[Int32] = Ref(-1)
    @Reconciler.SpecNode::make(
      kind,
      key=k,
      dyn_props=[
        (
          "pos",
          fn() {
            if id_ref.val >= 0 {
              match tree.row_position(id_ref.val) {
                Some(p) =>
                  Some(p.index().to_string() + "/" + p.count().to_string())
                None => None
              }
            } else {
              None
            }
          },
        ),
      ],
      on_mount=fn(hnode) {
        id_ref.val = hnode
        let p = tree.row_position(hnode).unwrap()
        mount_positions.push((p.index(), p.count()))
        fn() { () }
      },
    )
  }

  // Mount 3 new children during reconcile: on_mount sees exact (j, 3) immediately!
  tree.reconcile(
    @Reconciler.SpecNode::make("list", children=[
      make_row("r0", "row"),
      make_row("r1", "row"),
      make_row("r2", "row"),
    ]),
  )
  // Reconcile walks right-to-left, so mount order is (2,3), (1,3), (0,3).
  assert_eq(mount_positions, [(2, 3), (1, 3), (0, 3)])

  // Also test child mounting inside a newly mounted container (forward order i=0,1):
  // initial dyn_props AND on_mount see (0,2) and (1,2) via ref lookup!
  mount_positions.clear()
  let make_sub = fn(k : String) {
    @Reconciler.SpecNode::make(
      "sub",
      key=k,
      ref_name=k,
      dyn_props=[
        (
          "idx",
          fn() {
            let hnode = tree.node_by_ref(k).unwrap()
            let p = tree.row_position(hnode).unwrap()
            dyn_positions.push((p.index(), p.count()))
            Some(p.index().to_string() + "/" + p.count().to_string())
          },
        ),
      ],
      on_mount=fn(hnode) {
        let p = tree.row_position(hnode).unwrap()
        mount_positions.push((p.index(), p.count()))
        fn() { () }
      },
    )
  }
  tree.reconcile(
    @Reconciler.SpecNode::make("list", children=[
      @Reconciler.SpecNode::make("group", key="g", children=[
        make_sub("s0"),
        make_sub("s1"),
      ]),
    ]),
  )
  assert_eq(dyn_positions, [(0, 2), (1, 2)])
  assert_eq(mount_positions, [(0, 2), (1, 2)])

  tree.dispose()
  assert_eq(mock.live_node_count(), 0)
}

///|
test "Fix 7: controlled dyn_props, controlled_actual cleanup on removal, and dyn_owner disposal before remove_prop" {
  let g = @Reactive.Graph::new()
  let val_sig = g.signal("init")
  let removed_sig = g.signal("old")
  let stale_dyn_fired = Ref(0)
  let mock : @Reconciler.MockHost[String, String, Unit] = @Reconciler.MockHost::new()
  let base_host = mock.to_reconciler_host(is_controlled_prop=fn(kind, key) {
    kind == "input" && key == "value"
  })
  let host = @Reconciler.ReconcilerHost::make(
    create=base_host.create,
    insert_before=base_host.insert_before,
    insert_slot=base_host.insert_slot,
    remove=base_host.remove,
    destroy=base_host.destroy,
    set_prop=base_host.set_prop,
    remove_prop=fn(node, key) {
      // Mutate `removed_sig` during `remove_prop`: old `dyn_owner` must ALREADY be disposed!
      if key == "stale" {
        ignore(removed_sig.set("mutated-during-remove"))
      }
      (base_host.remove_prop)(node, key)
    },
    set_events=base_host.set_events,
    blur=base_host.blur,
    begin_commit=base_host.begin_commit,
    end_commit=base_host.end_commit,
    is_controlled_prop=base_host.is_controlled_prop,
    is_virtual=base_host.is_virtual,
    node_id=fn(id) { id },
  )

  let tree = @Reconciler.LiveTree::mount(
    mock.root_id(),
    host,
    @Reconciler.SpecNode::make("input", dyn_props=[
      ("value", fn() { Some(val_sig.get()) }),
      (
        "stale",
        fn() {
          stale_dyn_fired.val += 1
          Some(removed_sig.get())
        },
      ),
    ]),
    graph=g,
  )
  let input_id = tree.root_node().unwrap()
  assert_eq(mock.prop_of(input_id, "value"), Some("init"))
  assert_eq(stale_dyn_fired.val, 1)

  // Controlled dyn_prop: user types "bad", model rejects edit -> echo-back restores "init"!
  mock.reset_counters()
  tree.notify_controlled_change(input_id, "value", "bad", fn() { () })
  assert_eq(mock.prop_of(input_id, "value"), Some("init"))
  assert_eq(mock.prop_writes(), 1)

  // Remove both "value" and "stale":
  // 1. Old `dyn_owner` is disposed BEFORE `remove_prop("stale")` runs, so `stale_dyn_fired` stays 1!
  // 2. Removing "value" clears `controlled_actual` and `controlled_wanted` so no stale echo occurs!
  tree.reconcile(@Reconciler.SpecNode::make("input"))
  assert_eq(stale_dyn_fired.val, 1)
  assert_eq(mock.prop_of(input_id, "stale"), None)
  assert_eq(mock.prop_of(input_id, "value"), None)

  mock.reset_counters()
  tree.notify_controlled_change(input_id, "value", "free", fn() { () })
  assert_eq(mock.prop_writes(), 0)

  // Re-adding controlled "value" with the same value `"init"` writes to host cleanly.
  tree.reconcile(@Reconciler.SpecNode::make("input", props=[("value", "init")]))
  assert_eq(mock.prop_writes(), 1)
  assert_eq(mock.prop_of(input_id, "value"), Some("init"))

  tree.dispose()
  assert_eq(mock.live_node_count(), 0)
}

///|
test "Fix 8: deep subtree unmount blurs focused leaf in O(1) per node" {
  let mock : @Reconciler.MockHost[String, String, Unit] = @Reconciler.MockHost::new()
  let mut spec = @Reconciler.SpecNode::make("leaf", ref_name="deep-leaf")
  for i = 0; i < 150; i = i + 1 {
    spec = @Reconciler.SpecNode::make("box", key=i.to_string(), children=[spec])
  }
  let tree = @Reconciler.LiveTree::mount(
    mock.root_id(),
    mock.to_reconciler_host(),
    @Reconciler.SpecNode::make("root", children=[spec]),
  )
  let leaf_id = tree.node_by_ref("deep-leaf").unwrap()
  tree.set_focused(Some(leaf_id))

  tree.reconcile(@Reconciler.SpecNode::make("root", children=[]))
  assert_eq(mock.blurred_ids(), [leaf_id])
  assert_eq(tree.focused(), None)
  assert_eq(mock.live_node_count(), 1)

  tree.dispose()
  assert_eq(mock.live_node_count(), 0)
}

///|
test "Fix 9: O(1) dyn patch coalescing and steady-state reconcile/props/events fast paths" {
  let g = @Reactive.Graph::new()
  let sigs : Array[@Reactive.Signal[String]] = []
  let kids : Array[@Reconciler.SpecNode[Int32, String, String, String]] = []
  let click_log : Array[String] = []
  for i = 0; i < 100; i = i + 1 {
    let s = g.signal("init-" + i.to_string())
    sigs.push(s)
    kids.push(
      @Reconciler.SpecNode::make(
        "item",
        key="k" + i.to_string(),
        props=[("a", "1"), ("b", "2")],
        dyn_props=[("v", fn() { Some(s.get()) })],
        events=[("click", fn(ev) { click_log.push("v1:" + ev) })],
      ),
    )
  }
  let mock : @Reconciler.MockHost[String, String, String] = @Reconciler.MockHost::new()
  let tree = @Reconciler.LiveTree::mount(
    mock.root_id(),
    mock.to_reconciler_host(),
    @Reconciler.SpecNode::make("list", children=kids),
    graph=g,
    auto_flush=false,
  )
  let list_id = tree.root_node().unwrap()
  let item_ids = mock.children_of(list_id)

  // Queue 5 updates per signal (500 enqueues across 100 nodes) -> coalesced O(1) into 100 patches!
  mock.reset_counters()
  for round = 0; round < 5; round = round + 1 {
    for i = 0; i < 100; i = i + 1 {
      ignore(sigs[i].set("r" + round.to_string() + "-" + i.to_string()))
    }
  }
  assert_eq(tree.stats().pending_patches, 100)
  let flushed = tree.flush_patches()
  assert_eq(flushed, 100)
  assert_eq(mock.prop_writes(), 100)
  assert_eq(mock.prop_of(item_ids[0], "v"), Some("r4-0"))
  assert_eq(mock.prop_of(item_ids[99], "v"), Some("r4-99"))

  // Steady-state reconcile with identical keys & event names updates event closures in-place
  // with 0 host moves, 0 prop writes, and 0 host event re-binds!
  let next_kids : Array[@Reconciler.SpecNode[Int32, String, String, String]] = []
  for i = 0; i < 100; i = i + 1 {
    let s = sigs[i]
    next_kids.push(
      @Reconciler.SpecNode::make(
        "item",
        key="k" + i.to_string(),
        props=[("a", "1"), ("b", "2")],
        dyn_props=[("v", fn() { Some(s.get()) })],
        events=[("click", fn(ev) { click_log.push("v2:" + ev) })],
      ),
    )
  }
  mock.reset_counters()
  tree.reconcile(@Reconciler.SpecNode::make("list", children=next_kids))
  assert_eq(mock.moves(), 0)
  assert_eq(mock.prop_writes(), 0)
  assert_eq(mock.prop_removals(), 0)
  assert_eq(mock.event_binds(), 0)
  assert_true(tree.dispatch_event(item_ids[0], "click", "ok"))
  assert_eq(click_log, ["v2:ok"])

  // Also test large (>8 props) prop diff path and prop removal on small (<=8) path.
  tree.reconcile(
    @Reconciler.SpecNode::make("big", props=[
      ("p1", "1"),
      ("p2", "2"),
      ("p3", "3"),
      ("p4", "4"),
      ("p5", "5"),
      ("p6", "6"),
      ("p7", "7"),
      ("p8", "8"),
      ("p9", "9"),
      ("p10", "10"),
    ]),
  )
  let big_id = tree.root_node().unwrap()
  assert_eq(mock.prop_of(big_id, "p10"), Some("10"))
  tree.reconcile(
    @Reconciler.SpecNode::make("big", props=[
      ("p1", "1"),
      ("p2", "2"),
      ("p3", "3"),
      ("p4", "4"),
      ("p5", "5"),
      ("p6", "6"),
      ("p7", "7"),
      ("p8", "8"),
      ("p9", "9"),
    ]),
  )
  assert_eq(mock.prop_of(big_id, "p10"), None)
  assert_eq(mock.prop_of(big_id, "p9"), Some("9"))

  tree.dispose()
  assert_eq(mock.live_node_count(), 0)
}

///|
test "LiveTree sparse node_id fallback handles negative and huge IDs cleanly" {
  let seq_ids : Array[Int32] = [-5, 1_000_000, 42]
  let cursor = Ref(0)
  let log : Array[String] = []
  let destroyed : Array[Int32] = []
  let host : @Reconciler.ReconcilerHost[Int32, String, String, String] = @Reconciler.ReconcilerHost::make(
    create=fn(_) {
      let id = seq_ids[cursor.val]
      cursor.val += 1
      id
    },
    insert_before=fn(_, _, _) { () },
    remove=fn(_, _) { () },
    destroy=fn(n) { destroyed.push(n) },
    set_prop=fn(_, _, _) { () },
    remove_prop=fn(_, _) { () },
    node_id=fn(n) { n },
  )
  let tree = @Reconciler.LiveTree::mount(
    0,
    host,
    @Reconciler.SpecNode::make(
      "root",
      events=[("tap", fn(ev : String) { log.push("root:" + ev) })],
      children=[
        @Reconciler.SpecNode::make("item", key="a", events=[
          ("tap", fn(ev : String) { log.push("a:" + ev) }),
        ]),
        @Reconciler.SpecNode::make("item", key="b", events=[
          ("tap", fn(ev : String) { log.push("b:" + ev) }),
        ]),
      ],
    ),
  )
  assert_true(tree.dispatch_event(1_000_000, "tap", "hi"))
  assert_true(tree.dispatch_event(42, "tap", "yo"))
  assert_true(tree.dispatch_event(-5, "tap", "ok"))
  assert_eq(log, ["a:hi", "b:yo", "root:ok"])
  assert_eq(tree.row_position(1_000_000).unwrap().index(), 0)
  assert_eq(tree.row_position(42).unwrap().index(), 1)
  tree.dispose()
  assert_false(tree.dispatch_event(1_000_000, "tap", "after"))
  assert_eq(destroyed.length(), 3)
}
