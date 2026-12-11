///|
priv struct FuzzRng {
  mut state : UInt32
}

///|
fn FuzzRng::next_u32(self : FuzzRng) -> UInt32 {
  self.state = self.state * 1664525U + 1013904223U
  self.state
}

///|
fn FuzzRng::next_int(self : FuzzRng, bound : Int32) -> Int32 {
  (self.next_u32() % bound.reinterpret_as_uint()).reinterpret_as_int()
}

///|
fn FuzzRng::next_bool(self : FuzzRng) -> Bool {
  (self.next_u32() & 1U) == 1U
}

///|
fn run_reconciler_fuzz(
  auto_flush : Bool,
  generations : Int32,
  seed : UInt32,
) -> Unit {
  let rng : FuzzRng = { state: seed, }
  let g = @Reactive.Graph::new()
  let sigs = [g.signal(0), g.signal(1), g.signal(2), g.signal(3)]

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
    create=fn(_kind) {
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
    remove=fn(_parent, child) { unlink(child) },
    destroy=fn(id) {
      unlink(id)
      destroys += 1
      children_map.remove(id)
      props_map.remove(id)
    },
    set_prop=fn(id, key, val) {
      match props_map.get(id) {
        Some(m) => m[key] = val
        None => ()
      }
    },
    remove_prop=fn(id, key) {
      match props_map.get(id) {
        Some(m) => m.remove(key)
        None => ()
      }
    },
    set_events=fn(_id, _evs) { () },
    is_virtual=fn(k, _, _, _) { k == 99 },
    node_id=fn(n) { n },
  )

  fn gen_leaf(
    kind : Int32,
    key : String?,
    expected_props : Array[Map[String, String]],
  ) -> @Reconciler.SpecNode[Int32, Int32, String, Int32] {
    let props : Array[(String, String)] = []
    let dyn_props : Array[(String, () -> String?)] = []
    let exp : Map[String, String] = Map([])
    if rng.next_bool() {
      let v = "a-\{rng.next_int(5)}"
      props.push(("a", v))
      exp["a"] = v
    }
    if rng.next_bool() {
      let v = "b-\{rng.next_int(5)}"
      props.push(("b", v))
      exp["b"] = v
    }
    if kind != 99 && rng.next_bool() {
      let si = rng.next_int(4)
      let s = sigs[si]
      let bias = rng.next_int(10)
      dyn_props.push(
        (
          "d",
          fn() {
            let x = s.get() + bias
            if x % 4 == 0 {
              None
            } else {
              Some("d-\{x}")
            }
          },
        ),
      )
      let x = s.peek() + bias
      if x % 4 != 0 {
        exp["d"] = "d-\{x}"
      }
    }
    if kind == 99 {
      // Virtual wrapper containing 1 physical leaf
      let child = gen_leaf(1, None, expected_props)
      @Reconciler.SpecNode::make(99, key?, children=[child])
    } else {
      expected_props.push(exp)
      @Reconciler.SpecNode::make(kind, key?, props~, dyn_props~)
    }
  }

  fn gen_tree() -> (
    @Reconciler.SpecNode[Int32, Int32, String, Int32],
    Array[Map[String, String]],
  ) {
    let n = rng.next_int(25)
    let keys : Array[String?] = []
    for _i in 0..<n {
      if rng.next_int(4) == 0 {
        keys.push(None)
      } else {
        // Pool of 16 keys -> exercises moves, splices, and occasional duplicate keys
        keys.push(Some("k-\{rng.next_int(16)}"))
      }
    }
    if rng.next_int(5) == 0 {
      keys.rev_in_place()
    }
    let expected_props : Array[Map[String, String]] = []
    let children : Array[@Reconciler.SpecNode[Int32, Int32, String, Int32]] = Array(
      capacity=n,
    )
    for k in keys {
      let kind = match rng.next_int(5) {
        0 => 99
        1 => 2
        _ => 1
      }
      children.push(gen_leaf(kind, k, expected_props))
    }
    (@Reconciler.SpecNode::make(0, children~), expected_props)
  }

  let (init_spec, init_expected) = gen_tree()
  let tree = @Reconciler.LiveTree::mount(
    0,
    host,
    init_spec,
    graph=g,
    auto_flush~,
  )
  let mut expected = init_expected

  fn verify_parity(root_hid : Int32) -> Unit {
    let actual_ids = children_map.get(root_hid).unwrap()
    if actual_ids.length() != expected.length() {
      abort(
        "child count mismatch: actual=\{actual_ids.length()} expected=\{expected.length()}",
      )
    }
    for i in 0..<actual_ids.length() {
      let hid = actual_ids[i]
      let actual_p = props_map.get(hid).unwrap()
      let exp_p = expected[i]
      if actual_p != exp_p {
        abort("prop mismatch at child \{i} (hid=\{hid})")
      }
    }
  }

  let root_hid = tree.root_node().unwrap()
  verify_parity(root_hid)

  for _gen in 0..<generations {
    if rng.next_bool() {
      let si = rng.next_int(4)
      let cur = sigs[si].peek()
      ignore(sigs[si].set(cur + 1 + rng.next_int(3)))
      if !auto_flush {
        ignore(tree.flush_patches())
      }
    }
    let (next_spec, next_expected) = gen_tree()
    tree.reconcile(next_spec)
    if !auto_flush {
      ignore(tree.flush_patches())
    }
    expected = next_expected
    verify_parity(root_hid)
  }

  tree.dispose()
  if creates != destroys {
    abort("leaked nodes: creates=\{creates} destroys=\{destroys}")
  }
  if !children_map.get(0).unwrap().is_empty() {
    abort("root children not empty after dispose")
  }
  if children_map.length() != 1 {
    abort("children_map leaked \{children_map.length() - 1} entries")
  }
}

///|
test "fuzz: 300+300 random generations (auto_flush=true and auto_flush=false)" {
  run_reconciler_fuzz(true, 300, 0x1234_5678U)
  run_reconciler_fuzz(false, 300, 0x9E37_79B9U)
}
