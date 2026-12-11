///|
/// Quantitative unit and load tests (`native+js`) for `FlipQuietKind`,
/// visible-span FLIP preservation on 1,000-row keyed lists, and `LiveTree::is_quiet_frame`
/// redundant redraw/present skipping.

///|
fn make_row_spec(
  key : String,
  label : String,
) -> @Reconciler.SpecNode[Int32, String, String, String] {
  @Reconciler.SpecNode::make("row", key~, props=[("label", label)])
}

///|
test "1,000-row keyed LiveTree: offscreen prepend/append -> QuietDelta (0 FLIP resets), visible/boundary mutation -> QuietReset" {
  let mock : @Reconciler.MockHost[String, String, String] = @Reconciler.MockHost::new()
  let host = mock.to_reconciler_host()

  let rows0 : Array[@Reconciler.SpecNode[Int32, String, String, String]] = Array(
    capacity=1000,
  )
  for i in 0..<1000 {
    let k = "row-" + i.to_string()
    rows0.push(make_row_spec(k, "Item " + i.to_string()))
  }
  let tree = @Reconciler.LiveTree::mount(
    mock.root_id(),
    host,
    @Reconciler.SpecNode::make("list", children=rows0[:]),
  )
  let list_id = tree.root_node().unwrap()
  assert_eq(mock.children_of(list_id).length(), 1000)

  let before_showing : Array[String] = Array(capacity=20)
  for i in 400..<420 {
    before_showing.push("row-" + i.to_string())
  }
  let mut active_flips = 20
  let mut flip_resets = 0

  // (a) Prepend 100 rows outside visible span [400..420) -> QuietDelta, 0 FLIP resets!
  let prepended : Array[@Reconciler.SpecNode[Int32, String, String, String]] = Array(
    capacity=1100,
  )
  for i in 0..<100 {
    let k = "pre-" + i.to_string()
    prepended.push(make_row_spec(k, "Pre " + i.to_string()))
  }
  prepended.append(rows0)

  let k_prepend = tree.classify_list_flip_quiet(
    list_id,
    prepended[:],
    before_showing[:],
    before_showing[:],
    check_content=true,
  )
  assert_eq(k_prepend, @Reconciler.FlipQuietKind::QuietDelta)
  if k_prepend == @Reconciler.FlipQuietKind::QuietReset {
    flip_resets += 1
    active_flips = 0
  }
  assert_eq(flip_resets, 0)
  assert_eq(active_flips, 20)

  mock.reset_counters()
  tree.reconcile(@Reconciler.SpecNode::make("list", children=prepended[:]))
  assert_eq(mock.children_of(list_id).length(), 1100)
  // Pure insertion window: 100 inserts, 0 prop writes on existing 1,000 rows!
  assert_eq(mock.moves(), 100)
  assert_eq(mock.prop_writes(), 100)

  // (b) Append 100 rows outside visible span -> QuietDelta, 0 FLIP resets!
  let appended = prepended.copy()
  for i in 0..<100 {
    let k = "post-" + i.to_string()
    appended.push(make_row_spec(k, "Post " + i.to_string()))
  }
  let k_append = tree.classify_list_flip_quiet(
    list_id,
    appended[:],
    before_showing[:],
    before_showing[:],
    check_content=true,
  )
  assert_eq(k_append, @Reconciler.FlipQuietKind::QuietDelta)
  assert_eq(flip_resets, 0)
  tree.reconcile(@Reconciler.SpecNode::make("list", children=appended[:]))
  assert_eq(mock.children_of(list_id).length(), 1200)

  // (c) Scroll showing by +5 while appending offscreen -> QuietDelta!
  let scrolled_showing : Array[String] = Array(capacity=20)
  for i in 405..<425 {
    scrolled_showing.push("row-" + i.to_string())
  }
  let scrolled_append = appended.copy()
  scrolled_append.push(make_row_spec("post-100", "Post 100"))
  assert_eq(
    tree.classify_list_flip_quiet(
      list_id,
      scrolled_append[:],
      before_showing[:],
      scrolled_showing[:],
      check_content=true,
    ),
    @Reconciler.FlipQuietKind::QuietDelta,
  )

  // (d) Mutate visible boundary row (row-400) content -> QuietReset!
  let mutated_boundary = appended.copy()
  // row-400 is at index 500 after prepending 100 rows
  mutated_boundary[500] = make_row_spec("row-400", "Item 400 EDITED")
  assert_eq(
    tree.classify_list_flip_quiet(
      list_id,
      mutated_boundary[:],
      before_showing[:],
      before_showing[:],
      check_content=true,
    ),
    @Reconciler.FlipQuietKind::QuietReset,
  )

  // (e) Delete last boundary row (row-419 at index 519) -> QuietReset!
  let deleted_boundary = appended.copy()
  ignore(deleted_boundary.remove(519))
  assert_eq(
    tree.classify_list_flip_quiet(
      list_id,
      deleted_boundary[:],
      before_showing[:],
      before_showing[0:19],
    ),
    @Reconciler.FlipQuietKind::QuietReset,
  )

  // (f) Delete middle visible row (row-410 at index 510) -> QuietReset!
  let deleted_mid = appended.copy()
  ignore(deleted_mid.remove(510))
  assert_eq(
    tree.classify_list_flip_quiet(
      list_id,
      deleted_mid[:],
      before_showing[:],
      before_showing[:],
    ),
    @Reconciler.FlipQuietKind::QuietReset,
  )

  // (g) Swap two rows inside visible span -> QuietReset!
  let swapped = appended.copy()
  let tmp = swapped[505]
  swapped[505] = swapped[506]
  swapped[506] = tmp
  assert_eq(
    tree.classify_list_flip_quiet(
      list_id,
      swapped[:],
      before_showing[:],
      before_showing[:],
    ),
    @Reconciler.FlipQuietKind::QuietReset,
  )

  tree.dispose()
}

///|
test "LiveTree::is_quiet_frame and reconcile_quiet skip redundant redraw/present on zero-diff frames" {
  let mock : @Reconciler.MockHost[String, String, String] = @Reconciler.MockHost::new()
  let host = mock.to_reconciler_host()

  let make_tree_spec = fn(tag : String) {
    let items : Array[@Reconciler.SpecNode[Int32, String, String, String]] = Array(
      capacity=200,
    )
    for i in 0..<200 {
      items.push(make_row_spec("k-" + i.to_string(), tag + "-" + i.to_string()))
    }
    @Reconciler.SpecNode::make("root", children=items[:])
  }

  let initial_spec = make_tree_spec("v1")
  let tree = @Reconciler.LiveTree::mount(mock.root_id(), host, initial_spec)
  let mut present_count = 1
  mock.reset_counters()

  // 1) 20 reused-SpecNode zero-diff frames -> quiet, 0 host mutations, 0 redundant presents.
  for _ in 0..<20 {
    let quiet = tree.reconcile_quiet(initial_spec)
    assert_true(quiet)
    assert_true(tree.is_quiet_frame())
    assert_eq(tree.last_mutation_count(), 0)
    if !quiet {
      present_count += 1
    }
  }
  assert_eq(present_count, 1)
  assert_eq(mock.moves(), 0)
  assert_eq(mock.prop_writes(), 0)

  // 2) 10 freshly-allocated identical SpecNode frames -> still quiet, 0 redundant presents!
  for _ in 0..<10 {
    let fresh_same = make_tree_spec("v1")
    let quiet = tree.reconcile_quiet(fresh_same)
    assert_true(quiet)
    assert_true(tree.is_quiet_frame())
    assert_eq(tree.last_mutation_count(), 0)
    if !quiet {
      present_count += 1
    }
  }
  assert_eq(present_count, 1)
  assert_eq(mock.prop_writes(), 0)

  // 3) Single-row prop change -> NOT quiet, triggers 1 present and 1 mutation.
  let updated = make_tree_spec("v1")
  updated.children[42] = make_row_spec("k-42", "v2-42")
  let quiet_after_edit = tree.reconcile_quiet(updated)
  assert_false(quiet_after_edit)
  assert_false(tree.is_quiet_frame())
  assert_eq(tree.last_mutation_count(), 1)
  if !quiet_after_edit {
    present_count += 1
  }
  assert_eq(present_count, 2)

  tree.dispose()
}

///|
test "LiveTree::is_quiet_frame reflects deferred dyn_props pending patches and zero-diff flushes" {
  let g = @Reactive.Graph::new()
  let sig = g.signal("steady")
  let mock : @Reconciler.MockHost[String, String, Unit] = @Reconciler.MockHost::new()
  let tree = @Reconciler.LiveTree::mount(
    mock.root_id(),
    mock.to_reconciler_host(),
    @Reconciler.SpecNode::make("label", dyn_props=[
      ("text", fn() { Some(sig.get()) }),
    ]),
    graph=g,
    auto_flush=false,
  )
  // After mount, flush_patches with no pending patches is quiet.
  assert_eq(tree.flush_patches(), 0)
  assert_true(tree.is_quiet_frame())

  // Mutating signal queues a pending patch -> not quiet until flushed.
  ignore(sig.set("updated"))
  assert_true(tree.has_pending_patches())
  assert_false(tree.is_quiet_frame())
  let applied = tree.flush_patches()
  assert_eq(applied, 1)
  assert_false(tree.is_quiet_frame())
  assert_eq(tree.last_mutation_count(), 1)

  // Subsequent empty flush returns to quiet.
  assert_eq(tree.flush_patches(), 0)
  assert_true(tree.is_quiet_frame())
  assert_eq(tree.last_mutation_count(), 0)

  tree.dispose()
}
