///|
/// `StubViewTree`-style randomized differential oracle (inspired by RN Fabric's
/// `StubViewTree` in `MountingCoordinator.cpp`): asserts that incremental
/// `reconcile(old -> new)` produces the exact same physical host tree, portal
/// containers, `node_by_ref`, `focus_order`, and `TreeStats` as a fresh
/// `LiveTree::mount(new)` across multi-level elision/materialization,
/// `keep_alive`, `portal_target`, `slot`, `ref_name`, `tab_index`, `on_mount`,
/// `dyn_props`, and keyed/unkeyed reorders.

///|
priv struct StubRng {
  mut state : UInt32
}

///|
fn StubRng::next(self : StubRng, bound : Int32) -> Int32 {
  self.state = self.state * 1103515245U + 12345U
  ((self.state >> 8) % bound.reinterpret_as_uint()).reinterpret_as_int()
}

///|
fn StubRng::chance(self : StubRng, pct : Int32) -> Bool {
  self.next(100) < pct
}

///|
#derive(Eq, Debug)
priv struct StubView {
  kind : String
  slot : String?
  props : Array[(String, String)]
  events : Array[String]
  children : Array[StubView]
}

///|
fn StubView::canonical_key(self : StubView) -> String {
  let sb = StringBuilder()
  sb.write_string(self.kind)
  sb.write_string("|s:")
  match self.slot {
    Some(s) => sb.write_string(s)
    None => sb.write_string("-")
  }
  sb.write_string("|p:")
  for pair in self.props {
    sb.write_string(pair.0)
    sb.write_char('=')
    sb.write_string(pair.1)
    sb.write_char(',')
  }
  sb.write_string("|e:")
  for ev in self.events {
    sb.write_string(ev)
    sb.write_char(',')
  }
  sb.write_string("|c:[")
  for ch in self.children {
    sb.write_string(ch.canonical_key())
    sb.write_char(';')
  }
  sb.write_char(']')
  sb.to_string()
}

///|
priv struct StubHost {
  root_id : Int32
  portal_a : Int32
  portal_b : Int32
  mut next_id : Int32
  kinds : Map[Int32, String]
  children : Map[Int32, Array[Int32]]
  parent_of : Map[Int32, Int32]
  slots : Map[Int32, String]
  props : Map[Int32, Map[String, String]]
  events : Map[Int32, Array[String]]
  mut commit_depth : Int32
  violations : Array[String]
  retired : Array[Int32]
  retired_set : Map[Int32, Bool]
}

///|
fn StubHost::new() -> StubHost {
  let children : Map[Int32, Array[Int32]] = Map([])
  children[0] = []
  children[1] = []
  children[2] = []
  {
    root_id: 0,
    portal_a: 1,
    portal_b: 2,
    next_id: 10,
    kinds: Map([]),
    children,
    parent_of: Map([]),
    slots: Map([]),
    props: Map([]),
    events: Map([]),
    commit_depth: 0,
    violations: [],
    retired: [],
    retired_set: Map([]),
  }
}

///|
fn StubHost::insert_child(
  self : StubHost,
  parent : Int32,
  slot : String?,
  child : Int32,
  anchor : Int32?,
) -> Unit {
  if !self.kinds.contains(child) {
    self.violations.push("insert dead child \{child}")
    return
  }
  match self.parent_of.get(child) {
    Some(prev) if prev != parent =>
      self.violations.push(
        "insert child \{child} under \{parent} while still attached to \{prev}",
      )
    _ => ()
  }
  let list = self.children.get(parent).unwrap_or([])
  for i = 0; i < list.length(); i = i + 1 {
    if list[i] == child {
      ignore(list.remove(i))
      break
    }
  }
  match anchor {
    Some(a) => {
      let mut inserted = false
      for i = 0; i < list.length(); i = i + 1 {
        if list[i] == a {
          list.insert(i, child)
          inserted = true
          break
        }
      }
      if !inserted {
        self.violations.push("insert anchor \{a} missing under \{parent}")
        list.push(child)
      }
    }
    None => list.push(child)
  }
  self.children[parent] = list
  self.parent_of[child] = parent
  match slot {
    Some(s) => self.slots[child] = s
    None => self.slots.remove(child)
  }
}

///|
fn StubHost::to_reconciler_host(
  self : StubHost,
  with_retire~ : Bool = false,
) -> @Reconciler.ReconcilerHost[Int32, String, String, Unit] {
  @Reconciler.ReconcilerHost::make(
    create=fn(kind) {
      let id = self.next_id
      self.next_id += 1
      self.kinds[id] = kind
      self.children[id] = []
      self.props[id] = Map([])
      self.events[id] = []
      id
    },
    insert_before=fn(parent, child, anchor) {
      self.insert_child(parent, None, child, anchor)
    },
    insert_slot=fn(parent, slot, child, anchor) {
      self.insert_child(parent, Some(slot), child, anchor)
    },
    remove=fn(parent, child) {
      if self.retired_set.contains(child) {
        self.violations.push("synchronous remove on retired node \{child}")
      }
      match self.children.get(parent) {
        Some(list) => {
          let mut found = false
          for i = 0; i < list.length(); i = i + 1 {
            if list[i] == child {
              ignore(list.remove(i))
              found = true
              break
            }
          }
          if !found {
            self.violations.push("remove child \{child} missing from \{parent}")
          }
        }
        None => self.violations.push("remove from unknown parent \{parent}")
      }
      if self.parent_of.get(child) == Some(parent) {
        self.parent_of.remove(child)
      }
    },
    destroy=fn(node) {
      if self.retired_set.contains(node) {
        self.violations.push("synchronous destroy on retired node \{node}")
      }
      if !self.kinds.contains(node) {
        self.violations.push("double destroy \{node}")
      }
      // A destroyed node must never still be reachable from root_id or any portal container.
      // (Children of an offscreen parked subtree may remain attached to their detached parent
      // until `destroy_parked_subtree` tears down the whole offscreen subtree.)
      let mut cur = node
      while true {
        match self.parent_of.get(cur) {
          Some(p) => {
            if p == self.root_id || p == self.portal_a || p == self.portal_b {
              self.violations.push(
                "destroy node \{node} still attached to active root \{p}",
              )
              break
            }
            cur = p
          }
          None => break
        }
      }
      match self.parent_of.get(node) {
        Some(p) => {
          match self.children.get(p) {
            Some(list) =>
              for i = 0; i < list.length(); i = i + 1 {
                if list[i] == node {
                  ignore(list.remove(i))
                  break
                }
              }
            None => ()
          }
          self.parent_of.remove(node)
        }
        None => ()
      }
      self.kinds.remove(node)
      self.children.remove(node)
      self.slots.remove(node)
      self.props.remove(node)
      self.events.remove(node)
    },
    set_prop=fn(node, key, val) {
      if self.retired_set.contains(node) {
        self.violations.push("set_prop on retired node \{node}")
      }
      match self.props.get(node) {
        Some(m) => m[key] = val
        None => self.violations.push("set_prop on dead node \{node}")
      }
    },
    remove_prop=fn(node, key) {
      if self.retired_set.contains(node) {
        self.violations.push("remove_prop on retired node \{node}")
      }
      match self.props.get(node) {
        Some(m) => m.remove(key)
        None => self.violations.push("remove_prop on dead node \{node}")
      }
    },
    set_events=fn(node, evs) {
      if !self.kinds.contains(node) {
        self.violations.push("set_events on dead node \{node}")
      }
      if self.retired_set.contains(node) && !evs.is_empty() {
        self.violations.push("non-empty set_events on retired node \{node}")
      }
      self.events[node] = evs.map(fn(p) { p.0 })
    },
    begin_commit=fn() { self.commit_depth += 1 },
    end_commit=fn() {
      self.commit_depth -= 1
      if self.commit_depth < 0 {
        self.violations.push("negative commit depth")
      }
    },
    is_virtual=fn(kind, props, dyn_props, events) {
      (kind == "vbox" || kind == "vfrag") &&
      props.is_empty() &&
      dyn_props.is_empty() &&
      events.is_empty()
    },
    node_id=fn(id) { id },
    will_unmount?=if with_retire {
      Some(fn(node) {
        if node % 2 == 0 {
          self.retired.push(node)
          self.retired_set[node] = true
          true
        } else {
          false
        }
      })
    } else {
      None
    },
  )
}

///|
/// Simulate asynchronous host completion of all retired exit animations:
/// verify retired nodes have no bound events left, then detach and recursively destroy them.
fn StubHost::flush_retired(self : StubHost) -> Unit {
  let batch = self.retired.copy()
  self.retired.clear()
  fn destroy_rec(host : StubHost, node : Int32) {
    if !host.events.get(node).unwrap_or([]).is_empty() {
      host.violations.push("retired node \{node} still has host events")
    }
    let kids = host.children.get(node).unwrap_or([]).copy()
    for c in kids {
      host.parent_of.remove(c)
      destroy_rec(host, c)
    }
    host.retired_set.remove(node)
    host.kinds.remove(node)
    host.children.remove(node)
    host.slots.remove(node)
    host.props.remove(node)
    host.events.remove(node)
  }
  for node in batch {
    if !self.kinds.contains(node) {
      continue
    }
    match self.parent_of.get(node) {
      Some(p) => {
        match self.children.get(p) {
          Some(list) =>
            for i = 0; i < list.length(); i = i + 1 {
              if list[i] == node {
                ignore(list.remove(i))
                break
              }
            }
          None => ()
        }
        self.parent_of.remove(node)
      }
      None => ()
    }
    destroy_rec(self, node)
  }
}

///|
fn StubHost::snapshot_node(self : StubHost, id : Int32) -> StubView {
  let kind = self.kinds.get(id).unwrap_or("<dead>")
  let slot = self.slots.get(id)
  let props : Array[(String, String)] = []
  match self.props.get(id) {
    Some(m) =>
      for k, v in m {
        props.push((k, v))
      }
    None => ()
  }
  props.sort_by(fn(a, b) { a.0.compare(b.0) })
  let events = self.events.get(id).unwrap_or([]).copy()
  let kids = self.children.get(id).unwrap_or([])
  let children = kids.map(fn(cid) { self.snapshot_node(cid) })
  { kind, slot, props, events, children, }
}

///|
fn StubHost::snapshot_container(
  self : StubHost,
  container_id : Int32,
) -> Array[StubView] {
  self.children
  .get(container_id)
  .unwrap_or([])
  .map(fn(cid) { self.snapshot_node(cid) })
}

///|
fn StubHost::snapshot_portal_multiset(
  self : StubHost,
  portal_id : Int32,
) -> Array[StubView] {
  let views = self.snapshot_container(portal_id)
  views.sort_by(fn(a, b) { a.canonical_key().compare(b.canonical_key()) })
  views
}

///|
/// Return the physical path from `root_id` (e.g. `"root/0/2"`) if `node` is
/// attached in the main tree, or `None` if attached inside a portal container.
fn StubHost::main_tree_path(self : StubHost, node : Int32) -> String? {
  let rev_indices : Array[Int32] = []
  let mut cur = node
  while true {
    match self.parent_of.get(cur) {
      Some(p) => {
        let kids = self.children.get(p).unwrap_or([])
        let mut idx = -1
        for i, cid in kids {
          if cid == cur {
            idx = i
            break
          }
        }
        if idx < 0 {
          return None
        }
        rev_indices.push(idx)
        if p == self.root_id {
          let sb = StringBuilder()
          sb.write_string("root")
          for i = rev_indices.length() - 1; i >= 0; i = i - 1 {
            sb.write_char('/')
            sb.write_string(rev_indices[i].to_string())
          }
          return Some(sb.to_string())
        }
        if p == self.portal_a || p == self.portal_b {
          return None
        }
        cur = p
      }
      None => return None
    }
  }
  None
}

///|
priv struct StubDesc {
  kind : String
  key : String?
  ref_name : String?
  keep_alive : Bool
  slot : String?
  portal : Int32 // 0 = none, 1 = portal_a, 2 = portal_b
  tab_index : Int32?
  has_mount : Bool
  props : Array[(String, String)]
  dyn_sig : Int32? // index into signal pool
  events : Array[String]
  children : Array[StubDesc]
}

///|
fn gen_stub_desc(
  rng : StubRng,
  depth : Int32,
  used_refs : Map[String, Bool],
  key_pool : Array[String],
) -> StubDesc {
  let kind = match rng.next(10) {
    0 | 1 | 2 | 3 => "vbox"
    4 | 5 => "vfrag"
    6 | 7 => "panel"
    _ => "leaf"
  }
  let key : String? = if rng.chance(80) {
    Some(key_pool[rng.next(key_pool.length())])
  } else {
    None
  }
  let ref_name : String? = if rng.chance(25) {
    let candidate = "ref\{rng.next(10)}"
    if !used_refs.contains(candidate) {
      used_refs[candidate] = true
      Some(candidate)
    } else {
      None
    }
  } else {
    None
  }
  let keep_alive = key is Some(_) && rng.chance(35)
  let slot : String? = if rng.chance(15) {
    Some(if rng.chance(50) { "hdr" } else { "ftr" })
  } else {
    None
  }
  let portal = if depth >= 1 && rng.chance(12) { 1 + rng.next(2) } else { 0 }
  let tab_index : Int32? = if rng.chance(28) {
    Some(rng.next(4) - 1) // -1, 0, 1, 2
  } else {
    None
  }
  let has_mount = rng.chance(20)
  let props : Array[(String, String)] = []
  let is_virt_kind = kind == "vbox" || kind == "vfrag"
  // Keep ~55% of virtual-kind nodes prop-free to heavily exercise elision/materialization.
  if !is_virt_kind || rng.chance(45) {
    if rng.chance(60) {
      props.push(("bg", "c\{rng.next(4)}"))
    }
    if rng.chance(40) {
      props.push(("tag", "t\{rng.next(5)}"))
    }
  }
  let dyn_sig : Int32? = if (!is_virt_kind || rng.chance(25)) && rng.chance(30) {
    Some(rng.next(4))
  } else {
    None
  }
  let events : Array[String] = []
  if (!is_virt_kind || rng.chance(20)) && rng.chance(35) {
    events.push("click")
    if rng.chance(40) {
      events.push("hover")
    }
  }
  let children : Array[StubDesc] = []
  if depth < 3 && kind != "leaf" {
    let count = if is_virt_kind { rng.next(4) } else { rng.next(3) }
    for _ in 0..<count {
      children.push(gen_stub_desc(rng, depth + 1, used_refs, key_pool))
    }
  }
  {
    kind,
    key,
    ref_name,
    keep_alive,
    slot,
    portal,
    tab_index,
    has_mount,
    props,
    dyn_sig,
    events,
    children,
  }
}

///|
fn gen_stub_root(rng : StubRng, key_pool : Array[String]) -> StubDesc {
  let used_refs : Map[String, Bool] = Map([])
  // Occasionally make the root itself a virtual kind (eliding/materializing root!).
  let root_kind = if rng.chance(20) { "vbox" } else { "root" }
  let root_props : Array[(String, String)] = if root_kind == "vbox" &&
    rng.chance(50) {
    []
  } else {
    [("root", "1")]
  }
  let n = rng.next(7)
  let children : Array[StubDesc] = []
  for _ in 0..<n {
    children.push(gen_stub_desc(rng, 1, used_refs, key_pool))
  }
  {
    kind: root_kind,
    key: None,
    ref_name: if rng.chance(30) {
      used_refs["root-ref"] = true
      Some("root-ref")
    } else {
      None
    },
    keep_alive: false,
    slot: None,
    portal: 0,
    tab_index: if rng.chance(20) {
      Some(0)
    } else {
      None
    },
    has_mount: rng.chance(20),
    props: root_props,
    dyn_sig: None,
    events: [],
    children,
  }
}

///|
fn build_stub_spec(
  desc : StubDesc,
  host : StubHost,
  sigs : Array[@Reactive.Signal[Int32]],
  active_mounts : Ref[Int32],
) -> @Reconciler.SpecNode[Int32, String, String, Unit] {
  let portal_target : Int32? = match desc.portal {
    1 => Some(host.portal_a)
    2 => Some(host.portal_b)
    _ => None
  }
  let dyn_props : Array[(String, () -> String?)] = match desc.dyn_sig {
    Some(idx) => {
      let s = sigs[idx]
      [
        (
          "dyn",
          fn() {
            let v = s.get()
            if v % 3 == 0 {
              None
            } else {
              Some("s\{v}")
            }
          },
        ),
      ]
    }
    None => []
  }
  let events : Array[(String, (Unit) -> Unit)] = desc.events.map(fn(name) {
    (name, fn(_) { () })
  })
  let on_mount : ((Int32) -> () -> Unit)? = if desc.has_mount {
    Some(fn(_) {
      active_mounts.val += 1
      fn() { active_mounts.val -= 1 }
    })
  } else {
    None
  }
  @Reconciler.SpecNode::make(
    desc.kind,
    key?=desc.key,
    ref_name?=desc.ref_name,
    keep_alive=desc.keep_alive,
    slot?=desc.slot,
    portal_target?,
    tab_index?=desc.tab_index,
    on_mount?,
    props=desc.props[:],
    dyn_props=dyn_props[:],
    events=events[:],
    children=desc.children.map(fn(c) {
        build_stub_spec(c, host, sigs, active_mounts)
      })[:],
  )
}

///|
fn assert_stub_matches_fresh(
  label : String,
  inc_tree : @Reconciler.LiveTree[Int32, String, String, Unit],
  inc_host : StubHost,
  desc : StubDesc,
  sig_vals : Array[Int32],
) -> Unit raise {
  if !inc_host.violations.is_empty() {
    let sb = StringBuilder()
    for v in inc_host.violations {
      sb.write_string(v)
      sb.write_string("; ")
    }
    fail("\{label}: inc_host violations: \{sb.to_string()}")
  }
  assert_eq(inc_host.commit_depth, 0, msg="\{label}: unbalanced commit")

  let fresh_graph = @Reactive.Graph::new()
  let fresh_sigs = sig_vals.map(fn(v) { fresh_graph.signal(v) })
  let fresh_host = StubHost::new()
  let fresh_mounts = Ref(0)
  let fresh_spec = build_stub_spec(desc, fresh_host, fresh_sigs, fresh_mounts)
  let fresh_tree = @Reconciler.LiveTree::mount(
    fresh_host.root_id,
    fresh_host.to_reconciler_host(),
    fresh_spec,
    graph=fresh_graph,
  )
  assert_eq(fresh_host.violations, [], msg="\{label}: fresh_host violations")

  // 1. Exact ordered physical main host tree parity.
  assert_eq(
    inc_host.snapshot_container(inc_host.root_id),
    fresh_host.snapshot_container(fresh_host.root_id),
    msg="\{label}: main physical tree mismatch",
  )

  // 2. Exact physical portal container parity (multiset of portal subtrees, exact internal order).
  assert_eq(
    inc_host.snapshot_portal_multiset(inc_host.portal_a),
    fresh_host.snapshot_portal_multiset(fresh_host.portal_a),
    msg="\{label}: portal_a mismatch",
  )
  assert_eq(
    inc_host.snapshot_portal_multiset(inc_host.portal_b),
    fresh_host.snapshot_portal_multiset(fresh_host.portal_b),
    msg="\{label}: portal_b mismatch",
  )

  // 3. Exact ref_name registry parity (presence, structural snapshot, and main-tree path).
  let ref_names : Array[String] = ["root-ref"]
  for i in 0..<10 {
    ref_names.push("ref\{i}")
  }
  for r in ref_names {
    match (inc_tree.node_by_ref(r), fresh_tree.node_by_ref(r)) {
      (Some(a), Some(b)) => {
        assert_eq(
          inc_host.snapshot_node(a),
          fresh_host.snapshot_node(b),
          msg="\{label}: ref \{r} snapshot mismatch",
        )
        assert_eq(
          inc_host.main_tree_path(a),
          fresh_host.main_tree_path(b),
          msg="\{label}: ref \{r} path mismatch",
        )
      }
      (None, None) => ()
      (Some(a), None) =>
        fail("\{label}: ref \{r} presence mismatch: inc=Some(\{a}) fresh=None")
      (None, Some(b)) =>
        fail("\{label}: ref \{r} presence mismatch: inc=None fresh=Some(\{b})")
    }
  }

  // 4. Exact focus_order parity (length, structural snapshot, and main-tree path).
  let inc_focus = inc_tree.focus_order()
  let fresh_focus = fresh_tree.focus_order()
  assert_eq(
    inc_focus.length(),
    fresh_focus.length(),
    msg="\{label}: focus_order length mismatch",
  )
  for i in 0..<inc_focus.length() {
    assert_eq(
      inc_host.snapshot_node(inc_focus[i]),
      fresh_host.snapshot_node(fresh_focus[i]),
      msg="\{label}: focus_order[\{i}] snapshot mismatch",
    )
    assert_eq(
      inc_host.main_tree_path(inc_focus[i]),
      fresh_host.main_tree_path(fresh_focus[i]),
      msg="\{label}: focus_order[\{i}] path mismatch",
    )
  }

  // 5. TreeStats parity (live counts, materialized/virtual split, refs, dyn owners).
  let inc_stats = inc_tree.stats()
  let fresh_stats = fresh_tree.stats()
  assert_eq(
    inc_stats.total_live_nodes,
    fresh_stats.total_live_nodes,
    msg="\{label}: total_live_nodes mismatch",
  )
  assert_eq(
    inc_stats.materialized_nodes,
    fresh_stats.materialized_nodes,
    msg="\{label}: materialized_nodes mismatch",
  )
  assert_eq(
    inc_stats.virtual_nodes,
    fresh_stats.virtual_nodes,
    msg="\{label}: virtual_nodes mismatch",
  )
  assert_eq(
    inc_stats.active_refs,
    fresh_stats.active_refs,
    msg="\{label}: active_refs mismatch",
  )
  assert_eq(
    inc_stats.active_dyn_owners,
    fresh_stats.active_dyn_owners,
    msg="\{label}: active_dyn_owners mismatch",
  )
  assert_eq(inc_stats.pending_patches, 0, msg="\{label}: pending_patches")

  fresh_tree.dispose()
  assert_eq(fresh_mounts.val, 0, msg="\{label}: fresh mount cleanup leak")
  assert_eq(fresh_host.kinds.length(), 0, msg="\{label}: fresh host leak")
}

///|
fn run_stub_differential_seed(
  seed : UInt32,
  steps : Int32,
  auto_flush : Bool,
  with_retire~ : Bool = false,
) -> Unit raise {
  let rng : StubRng = { state: seed, }
  let key_pool = ["k0", "k1", "k2", "k3", "k4", "k5", "k6", "k7"]
  let g = @Reactive.Graph::new()
  let sig_vals = [1, 2, 3, 4]
  let sigs = sig_vals.map(fn(v) { g.signal(v) })
  let base_slots = g.topology().slots().0
  let host = StubHost::new()
  let active_mounts = Ref(0)

  let init_desc = gen_stub_root(rng, key_pool)
  let tree = @Reconciler.LiveTree::mount(
    host.root_id,
    host.to_reconciler_host(with_retire~),
    build_stub_spec(init_desc, host, sigs, active_mounts),
    graph=g,
    auto_flush~,
  )
  assert_stub_matches_fresh(
    "seed=\{seed} mount",
    tree,
    host,
    init_desc,
    sig_vals,
  )

  let mut cur_desc = init_desc
  for step in 0..<steps {
    let label = "seed=\{seed} flush=\{auto_flush} retire=\{with_retire} step=\{step}"
    // Randomly mutate reactive signals (exercises auto_flush + deferred flush_patches).
    if rng.chance(35) {
      let idx = rng.next(sig_vals.length())
      let next_v = rng.next(15)
      sig_vals[idx] = next_v
      ignore(sigs[idx].set(next_v))
    }
    if rng.chance(20) {
      let evict_key = key_pool[rng.next(key_pool.length())]
      ignore(tree.evict_kept(evict_key))
    }
    if rng.chance(25) {
      let f = tree.focus_order()
      if !f.is_empty() {
        tree.set_focused(Some(f[rng.next(f.length())]))
      } else {
        tree.set_focused(None)
      }
    }
    cur_desc = gen_stub_root(rng, key_pool)
    tree.reconcile(build_stub_spec(cur_desc, host, sigs, active_mounts))
    if !auto_flush {
      ignore(tree.flush_patches())
    }
    if with_retire {
      // Mutating a signal while retired nodes are still in the host must NOT write to them.
      let idx = rng.next(sig_vals.length())
      let next_v = rng.next(15)
      sig_vals[idx] = next_v
      ignore(sigs[idx].set(next_v))
      if !auto_flush {
        ignore(tree.flush_patches())
      }
      host.flush_retired()
    }
    assert_stub_matches_fresh(label, tree, host, cur_desc, sig_vals)
  }

  tree.dispose()
  if with_retire {
    host.flush_retired()
  }
  assert_eq(host.violations, [], msg="seed=\{seed} dispose violations")
  assert_eq(host.commit_depth, 0, msg="seed=\{seed} dispose commit_depth")
  assert_eq(host.kinds.length(), 0, msg="seed=\{seed} live host node leak")
  assert_eq(host.children.get(host.root_id).unwrap_or([]), [])
  assert_eq(host.children.get(host.portal_a).unwrap_or([]), [])
  assert_eq(host.children.get(host.portal_b).unwrap_or([]), [])
  assert_eq(active_mounts.val, 0, msg="seed=\{seed} on_mount cleanup leak")
  let final_stats = tree.stats()
  assert_eq(final_stats.total_live_nodes, 0)
  assert_eq(final_stats.materialized_nodes, 0)
  assert_eq(final_stats.virtual_nodes, 0)
  assert_eq(final_stats.kept_subtrees, 0)
  assert_eq(final_stats.active_refs, 0)
  assert_eq(final_stats.pending_patches, 0)
  assert_eq(final_stats.active_dyn_owners, 0)
  assert_eq(final_stats.active_pos_owners, 0)
  assert_eq(
    g.topology().slots().0,
    base_slots,
    msg="seed=\{seed} reactive slot leak",
  )
}

///|
test "StubViewTree differential: randomized reconcile matches fresh mount across elision, keep_alive, portals, slots, and reorders" {
  for i in 1U..<21U {
    run_stub_differential_seed(i * 2654435761U, 60, true)
    run_stub_differential_seed(i * 1597334677U, 60, false)
  }
}

///|
test "StubViewTree differential: randomized reconcile with async will_unmount retirement matches fresh mount" {
  for i in 1U..<11U {
    run_stub_differential_seed(i * 2246822519U, 50, true, with_retire=true)
    run_stub_differential_seed(i * 3266489917U, 50, false, with_retire=true)
  }
}
