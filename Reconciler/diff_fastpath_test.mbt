///|
test "keyed diff: physical_equal fast path skips identical reused SpecNodes" {
  let mock : @Reconciler.MockHost[String, String, Unit] = @Reconciler.MockHost::new()
  let rows : Array[@Reconciler.SpecNode[Int32, String, String, Unit]] = []
  for i = 0; i < 50; i = i + 1 {
    rows.push(
      @Reconciler.SpecNode::make("row", key="k\{i}", props=[
        ("text", "row-\{i}"),
      ]),
    )
  }
  let spec = @Reconciler.SpecNode::make("list", children=rows[:])
  let tree = @Reconciler.LiveTree::mount(
    mock.root_id(),
    mock.to_reconciler_host(),
    spec,
  )
  mock.reset_counters()
  // Re-reconcile exact same root SpecNode reference -> physical_equal fast path.
  tree.reconcile(spec)
  assert_eq(mock.moves(), 0)
  assert_eq(mock.prop_writes(), 0)
  // New wrapper SpecNode reusing exact same child SpecNode references -> whole-list fast path.
  tree.reconcile(@Reconciler.SpecNode::make("list", children=rows[:]))
  assert_eq(mock.moves(), 0)
  assert_eq(mock.prop_writes(), 0)
}

///|
test "keyed diff: head, tail, and middle single-item insert/delete/replace perform minimal moves" {
  let mock : @Reconciler.MockHost[String, String, Unit] = @Reconciler.MockHost::new()
  let make_row = fn(
    k : String,
  ) -> @Reconciler.SpecNode[Int32, String, String, Unit] {
    @Reconciler.SpecNode::make("row", key=k, props=[("k", k)])
  }
  let base : Array[@Reconciler.SpecNode[Int32, String, String, Unit]] = []
  for i = 0; i < 200; i = i + 1 {
    base.push(make_row("r\{i}"))
  }
  let tree = @Reconciler.LiveTree::mount(
    mock.root_id(),
    mock.to_reconciler_host(),
    @Reconciler.SpecNode::make("list", children=base[:]),
  )
  let list_id = tree.root_node().unwrap()

  // 1. Head insert (triggers realignBudget=64 probe + pure insertion fast path).
  mock.reset_counters()
  let head_ins : Array[@Reconciler.SpecNode[Int32, String, String, Unit]] = [
    make_row("head"),
  ]
  for r in base {
    head_ins.push(r)
  }
  tree.reconcile(@Reconciler.SpecNode::make("list", children=head_ins[:]))
  assert_eq(mock.moves(), 1)
  assert_eq(mock.children_of(list_id).length(), 201)
  assert_eq(mock.prop_of(mock.children_of(list_id)[0], "k"), Some("head"))

  // 2. Head delete (triggers realignBudget=64 probe + pure deletion fast path).
  mock.reset_counters()
  tree.reconcile(@Reconciler.SpecNode::make("list", children=base[:]))
  assert_eq(mock.moves(), 0)
  assert_eq(mock.children_of(list_id).length(), 200)
  assert_eq(mock.prop_of(mock.children_of(list_id)[0], "k"), Some("r0"))

  // 3. Tail append + delete.
  mock.reset_counters()
  let tail_ins = base.copy()
  tail_ins.push(make_row("tail"))
  tree.reconcile(@Reconciler.SpecNode::make("list", children=tail_ins[:]))
  assert_eq(mock.moves(), 1)
  assert_eq(mock.children_of(list_id).length(), 201)
  assert_eq(mock.prop_of(mock.children_of(list_id)[200], "k"), Some("tail"))

  mock.reset_counters()
  tree.reconcile(@Reconciler.SpecNode::make("list", children=base[:]))
  assert_eq(mock.moves(), 0)
  assert_eq(mock.children_of(list_id).length(), 200)

  // 4. Middle single-item replacement (realigns to 1-item local window).
  mock.reset_counters()
  let mid_rep = base.copy()
  mid_rep[100] = make_row("mid_new")
  tree.reconcile(@Reconciler.SpecNode::make("list", children=mid_rep[:]))
  assert_eq(mock.moves(), 1)
  assert_eq(mock.children_of(list_id).length(), 200)
  assert_eq(mock.prop_of(mock.children_of(list_id)[100], "k"), Some("mid_new"))
}

///|
test "keyed diff: move-heavy local shuffle and reversal preserve exact order and minimal moves" {
  let mock : @Reconciler.MockHost[String, String, Unit] = @Reconciler.MockHost::new()
  let make_row = fn(
    k : String,
  ) -> @Reconciler.SpecNode[Int32, String, String, Unit] {
    @Reconciler.SpecNode::make("row", key=k, props=[("k", k)])
  }
  let keys = ["a", "b", "c", "d", "e", "f", "g", "h"]
  let tree = @Reconciler.LiveTree::mount(
    mock.root_id(),
    mock.to_reconciler_host(),
    @Reconciler.SpecNode::make("list", children=keys.map(make_row)[:]),
  )
  let list_id = tree.root_node().unwrap()
  let orig_ids = mock.children_of(list_id)

  // Reverse inner slice [c, d, e, f] -> [f, e, d, c], keeping prefix [a, b] and suffix [g, h].
  mock.reset_counters()
  let rev_mid = ["a", "b", "f", "e", "d", "c", "g", "h"]
  tree.reconcile(
    @Reconciler.SpecNode::make("list", children=rev_mid.map(make_row)[:]),
  )
  // LIS of [5, 4, 3, 2] has length 1, so exactly 3 moves (prefix & suffix untouched).
  assert_eq(mock.moves(), 3)
  assert_eq(mock.children_of(list_id), [
    orig_ids[0],
    orig_ids[1],
    orig_ids[5],
    orig_ids[4],
    orig_ids[3],
    orig_ids[2],
    orig_ids[6],
    orig_ids[7],
  ])
}
