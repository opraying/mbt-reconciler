///|
test "extreme load: 10000 keyed items reverse, shuffle, 50% filter, restore, and dispose" {
  let n = 10000
  let mut next_id : Int32 = 1
  let mut creates : Int32 = 0
  let mut destroys : Int32 = 0
  let children_map : Map[Int32, Array[Int32]] = Map([(0, [])])
  let parent_map : Map[Int32, Int32] = Map([])
  let props_map : Map[Int32, Map[String, String]] = Map([(0, Map([]))])

  fn unlink(id : Int32) -> Unit {
    match parent_map.get(id) {
      Some(pid) => {
        match children_map.get(pid) {
          Some(arr) =>
            for i in 0..<arr.length() {
              if arr[i] == id {
                ignore(arr.remove(i))
                break
              }
            }
          None => ()
        }
        parent_map.remove(id)
      }
      None => ()
    }
  }

  let host : @Reconciler.ReconcilerHost[Int32, Int32, String, Int32] = @Reconciler.ReconcilerHost::make(
    create=fn(_k) {
      let id = next_id
      next_id += 1
      creates += 1
      children_map[id] = []
      props_map[id] = Map([])
      id
    },
    insert_before=fn(parent, child, before) {
      unlink(child)
      let arr = children_map.get(parent).unwrap()
      let mut idx = arr.length()
      match before {
        Some(anchor) =>
          for i in 0..<arr.length() {
            if arr[i] == anchor {
              idx = i
              break
            }
          }
        None => ()
      }
      arr.insert(idx, child)
      parent_map[child] = parent
    },
    remove=fn(_p, child) { unlink(child) },
    destroy=fn(id) {
      unlink(id)
      destroys += 1
      children_map.remove(id)
      props_map.remove(id)
    },
    set_prop=fn(id, k, v) {
      match props_map.get(id) {
        Some(m) => m[k] = v
        None => ()
      }
    },
    remove_prop=fn(id, k) {
      match props_map.get(id) {
        Some(m) => m.remove(k)
        None => ()
      }
    },
    set_events=fn(_id, _e) { () },
    node_id=fn(id) { id },
  )

  fn make_list(ids : Array[Int32]) -> @Reconciler.SpecNode[Int32, Int32, String, Int32] {
    @Reconciler.SpecNode::make(
      0,
      children=ids.map(fn(i) {
        @Reconciler.SpecNode::make(1, key="k-\{i}", props=[("id", "\{i}")])
      }),
    )
  }

  let base = Array::makei(n, fn(i) { i })
  let tree = @Reconciler.LiveTree::mount(0, host, make_list(base))
  let root_hid = tree.root_node().unwrap()
  assert_eq(children_map.get(root_hid).unwrap().length(), n)

  // 1. Reverse 10,000 items
  let rev = base.copy()
  rev.rev_in_place()
  tree.reconcile(make_list(rev))
  let rev_kids = children_map.get(root_hid).unwrap()
  assert_eq(rev_kids.length(), n)
  assert_eq(props_map.get(rev_kids[0]).unwrap().get("id"), Some("9999"))
  assert_eq(props_map.get(rev_kids[n - 1]).unwrap().get("id"), Some("0"))

  // 2. Deterministic Fisher-Yates shuffle of 10,000 items
  let shuf = base.copy()
  let mut s = 0x1357_2468U
  for i = n - 1; i > 0; i = i - 1 {
    s = s * 1664525U + 1013904223U
    let j = ((s >> 8) % (i + 1).reinterpret_as_uint()).reinterpret_as_int()
    let tmp = shuf[i]
    shuf[i] = shuf[j]
    shuf[j] = tmp
  }
  tree.reconcile(make_list(shuf))
  let shuf_kids = children_map.get(root_hid).unwrap()
  assert_eq(shuf_kids.length(), n)
  assert_eq(
    props_map.get(shuf_kids[0]).unwrap().get("id"),
    Some("\{shuf[0]}"),
  )
  assert_eq(
    props_map.get(shuf_kids[n - 1]).unwrap().get("id"),
    Some("\{shuf[n - 1]}"),
  )

  // 3. 50% filter (5,000 items)
  let filtered : Array[Int32] = []
  for i = 0; i < n; i = i + 2 {
    filtered.push(i)
  }
  tree.reconcile(make_list(filtered))
  assert_eq(children_map.get(root_hid).unwrap().length(), n / 2)

  // 4. Restore 10,000 items
  tree.reconcile(make_list(base))
  assert_eq(children_map.get(root_hid).unwrap().length(), n)

  tree.dispose()
  assert_eq(creates, destroys)
  assert_eq(children_map.length(), 1)
}
