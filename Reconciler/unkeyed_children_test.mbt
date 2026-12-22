///|
/// Node ids of a row's children after going from `before` to `after`; a child
/// is written `kind` or `kind#key`.
fn children_after(
  before : Array[String],
  after : Array[String],
) -> (Array[Int32], Array[Int32]) {
  let mock : @Reconciler.MockHost[String, String, Unit] = @Reconciler.MockHost::new()
  let row = fn(kids : Array[String]) {
    let specs = kids.map(fn(s) {
      match s.split("#").map(fn(p) { p.to_owned() }).to_array() {
        [kind, key] => @Reconciler.SpecNode::make(kind, key~, props=[("k", s)])
        _ => @Reconciler.SpecNode::make(s, props=[("k", s)])
      }
    })
    @Reconciler.SpecNode::make("row", children=specs[:])
  }
  let tree = @Reconciler.LiveTree::mount(
    mock.root_id(),
    mock.to_reconciler_host(),
    row(before),
  )
  let id = tree.root_node().unwrap()
  let first = mock.children_of(id).copy()
  tree.reconcile(row(after))
  (first, mock.children_of(id).copy())
}

///|
test "without keys: a child added after a field leaves the field alone" {
  let (was, now) = children_after(["icon", "field"], ["icon", "field", "button"])
  assert_eq(now[0:2].to_owned(), was)
  assert_false(was.contains(now[2]))
  // Of the same kind as well: the front ones stay who they are.
  let (was, now) = children_after(["field", "field"], [
    "field", "field", "field",
  ])
  assert_eq(now[0:2].to_owned(), was)
}

///|
test "without keys: a child of another kind may come and go anywhere" {
  let (was, now) = children_after(["scroll", "bar"], ["banner", "scroll", "bar"])
  assert_eq(now[1:].to_owned(), was)
  let (was, now) = children_after(["icon", "field", "label"], [
    "icon", "field", "button", "label",
  ])
  assert_eq([now[0], now[1], now[3]], was)
  let (was, now) = children_after(["icon", "field", "button", "label"], [
    "icon", "field", "label",
  ])
  assert_eq(now, [was[0], was[1], was[3]])
  let (was, now) = children_after(["spinner", "field"], ["icon", "field"])
  assert_eq(now[1], was[1])
}

///|
test "with keys: the key alone decides, among children without one too" {
  let (was, now) = children_after(["row#a", "row#b", "label"], [
    "row#b", "row#a", "row#c", "label",
  ])
  assert_eq([now[1], now[0], now[3]], was)
}
