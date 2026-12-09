///|
/// `moon bench` cases for retained-tree reconciliation (1,000 keyed rows, each a
/// row node with a label child and an elided wrapper around a button).

///|
type BSpec = @Reconciler.SpecNode[Int32, Int32, String, Int32]

///|
fn bench_host(
  ops : Ref[Int32],
) -> @Reconciler.ReconcilerHost[Int32, Int32, String, Int32] {
  let next = Ref(1)
  @Reconciler.ReconcilerHost::make(
    create=fn(_) {
      let id = next.val
      next.val += 1
      id
    },
    insert_before=fn(_, _, _) { ops.val += 1 },
    remove=fn(_, _) { ops.val += 1 },
    destroy=fn(_) { ops.val += 1 },
    set_prop=fn(_, _, _) { ops.val += 1 },
    remove_prop=fn(_, _) { ops.val += 1 },
    set_events=fn(_, _) { ops.val += 1 },
    is_controlled_prop=fn(_, k) { k == "value" },
    is_virtual=fn(k, _, _, _) { k == 99 },
    node_id=fn(n) { n },
  )
}

///|
fn bench_row(id : Int32, v : Int32) -> BSpec {
  let props : Array[(String, String)] = [
    ("class", if (id + v) % 10 == 0 { "row selected" } else { "row" }),
    ("data-id", id.to_string()),
  ]
  if (id + v) % 7 == 0 {
    props.push(("style", "width: \{v}px"))
  }
  BSpec::make(1, key="k\{id}", props~, events=[("click", fn(_) { () })], children=[
    BSpec::make(2, props=[
      ("text", "Row \{id} \{if (id + v) % 5 == 0 { v } else { 0 }}"),
    ]),
    BSpec::make(99, children=[BSpec::make(3, props=[("text", "x")])]),
  ])
}

///|
fn bench_table(ids : Array[Int32], v : Int32) -> BSpec {
  BSpec::make(0, children=ids.map(fn(i) { bench_row(i, v) }))
}

///|
fn bench_ids(a : Int32, b : Int32) -> Array[Int32] {
  Array::makei(b - a, fn(i) { a + i })
}

///|
fn bench_shuffled(seed : UInt32) -> Array[Int32] {
  let out = bench_ids(0, 1000)
  let mut s = seed
  for i = out.length() - 1; i > 0; i = i - 1 {
    s = s * 1103515245U + 12345U
    let j = ((s >> 8) % (i + 1).reinterpret_as_uint()).reinterpret_as_int()
    let t = out[i]
    out[i] = out[j]
    out[j] = t
  }
  out
}

///|
/// Reconcile `a -> b -> a` per iteration on a tree mounted with `a`.
fn bench_alternate(
  b : @bench.T,
  a_ids : Array[Int32],
  b_ids : Array[Int32],
  v_b : Int32,
) -> Unit {
  let ops = Ref(0)
  let spec_a = bench_table(a_ids, 0)
  let spec_b = bench_table(b_ids, v_b)
  let tree = @Reconciler.LiveTree::mount(0, bench_host(ops), spec_a)
  b.bench(() => {
    tree.reconcile(spec_b)
    tree.reconcile(spec_a)
  })
  b.keep(ops.val)
  tree.dispose()
}

///|
test "bench: mount 1000 rows + dispose" (b : @bench.T) {
  let spec = bench_table(bench_ids(0, 1000), 1)
  let ops = Ref(0)
  b.bench(() => @Reconciler.LiveTree::mount(0, bench_host(ops), spec).dispose())
  b.keep(ops.val)
}

///|
test "bench: mount 1000 rows + unmount subtree" (b : @bench.T) {
  let spec = bench_table(bench_ids(0, 1000), 1)
  let empty = bench_table([], 0)
  let ops = Ref(0)
  b.bench(() => {
    @Reconciler.LiveTree::mount(0, bench_host(ops), spec).reconcile(empty)
  })
  b.keep(ops.val)
}

///|
test "bench: keyed append 10 (1000 rows)" (b : @bench.T) {
  bench_alternate(b, bench_ids(0, 1000), bench_ids(0, 1010), 0)
}

///|
test "bench: keyed prepend 10 (1000 rows)" (b : @bench.T) {
  bench_alternate(b, bench_ids(0, 1000), bench_ids(-10, 1000), 0)
}

///|
test "bench: keyed middle insert/delete 10 (1000 rows)" (b : @bench.T) {
  let mid = bench_ids(0, 500)
  mid.append(bench_ids(2000, 2010))
  mid.append(bench_ids(500, 1000))
  bench_alternate(b, bench_ids(0, 1000), mid, 0)
}

///|
test "bench: keyed swap rows 1 and 998 (1000 rows)" (b : @bench.T) {
  let swapped = bench_ids(0, 1000)
  swapped[1] = 998
  swapped[998] = 1
  bench_alternate(b, bench_ids(0, 1000), swapped, 0)
}

///|
test "bench: keyed reverse (1000 rows)" (b : @bench.T) {
  let rev = bench_ids(0, 1000)
  rev.rev_in_place()
  bench_alternate(b, bench_ids(0, 1000), rev, 0)
}

///|
test "bench: keyed shuffle (1000 rows, LIS)" (b : @bench.T) {
  bench_alternate(b, bench_shuffled(7), bench_shuffled(99), 0)
}

///|
test "bench: keyed replace 10% + shuffle (1000 rows)" (b : @bench.T) {
  let next = bench_shuffled(3)
  for i in 0..<100 {
    next[i * 10] = 5000 + i
  }
  bench_alternate(b, bench_ids(0, 1000), next, 0)
}

///|
test "bench: prop/text/style patch (1000 rows)" (b : @bench.T) {
  bench_alternate(b, bench_ids(0, 1000), bench_ids(0, 1000), 1)
}

///|
test "bench: dyn_props signal updates + flush_patches (1000 nodes)" (
  b : @bench.T,
) {
  let g = @Reactive.Graph::new()
  let sigs = Array::makei(100, fn(i) { g.signal(i) })
  let spec = BSpec::make(
    0,
    children=Array::makei(1000, fn(i) {
      let sg = sigs[i % 100]
      BSpec::make(1, key="d\{i}", props=[("class", "c")], dyn_props=[
        ("width", fn() { Some("\{sg.get() + i}px") }),
        ("hidden", fn() { if sg.get() % 3 == 0 { None } else { Some("1") } }),
      ])
    }),
  )
  let ops = Ref(0)
  let tree = @Reconciler.LiveTree::mount(
    0,
    bench_host(ops),
    spec,
    graph=g,
    auto_flush=false,
  )
  let round = Ref(0)
  b.bench(() => {
    round.val += 1
    for s in sigs {
      ignore(s.set(s.peek() + round.val))
    }
    b.keep(tree.flush_patches())
  })
  tree.dispose()
}
