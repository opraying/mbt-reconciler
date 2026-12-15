///|
const MOCK_DENSE_LIMIT : Int32 = 4096

///|
priv struct MockSlot[Kind, Prop, Ev] {
  kind : Kind?
  children : Array[Int32]
  mut props : Map[String, Prop]?
  mut events : Array[(String, (Ev) -> Unit)]?
}

///|
/// Pure-MoonBit in-memory mock host for deterministic reconciler tests (`native + js`).
pub struct MockHost[Kind, Prop, Ev] {
  priv mut next_id : Int32
  priv root_id : Int32
  priv nodes : Array[MockSlot[Kind, Prop, Ev]?]
  priv mut sparse_nodes : Map[Int32, MockSlot[Kind, Prop, Ev]]?
  priv mut live_count : Int32
  priv mut slots : Map[Int32, String]?
  priv destroyed : Array[Int32]
  priv blurred : Array[Int32]
  priv mut move_count : Int32
  priv mut set_prop_count : Int32
  priv mut remove_prop_count : Int32
  priv mut event_bind_count : Int32
  priv mut commit_count : Int32
}

///|
/// Create a fresh `MockHost` with root container ID `0`.
pub fn[Kind, Prop, Ev] MockHost::new() -> MockHost[Kind, Prop, Ev] {
  let root_slot : MockSlot[Kind, Prop, Ev] = {
    kind: None,
    children: [],
    props: None,
    events: None,
  }
  {
    next_id: 1,
    root_id: 0,
    nodes: [Some(root_slot)],
    sparse_nodes: None,
    live_count: 0,
    slots: None,
    destroyed: [],
    blurred: [],
    move_count: 0,
    set_prop_count: 0,
    remove_prop_count: 0,
    event_bind_count: 0,
    commit_count: 0,
  }
}

///|
#inline
fn[Kind, Prop, Ev] MockHost::get_slot(
  self : MockHost[Kind, Prop, Ev],
  id : Int32,
) -> MockSlot[Kind, Prop, Ev]? {
  if id >= 0 && id < self.nodes.length() {
    self.nodes[id]
  } else {
    match self.sparse_nodes {
      Some(m) => m.get(id)
      None => None
    }
  }
}

///|
fn[Kind, Prop, Ev] MockHost::put_slot(
  self : MockHost[Kind, Prop, Ev],
  id : Int32,
  slot : MockSlot[Kind, Prop, Ev],
) -> Unit {
  if id >= 0 && id < MOCK_DENSE_LIMIT {
    while self.nodes.length() < id {
      self.nodes.push(None)
    }
    if id == self.nodes.length() {
      self.nodes.push(Some(slot))
    } else {
      self.nodes[id] = Some(slot)
    }
  } else {
    let m = match self.sparse_nodes {
      Some(m) => m
      None => {
        let m : Map[Int32, MockSlot[Kind, Prop, Ev]] = Map([])
        self.sparse_nodes = Some(m)
        m
      }
    }
    m[id] = slot
  }
}

///|
/// Allocate a standalone overlay/portal container ID in this `MockHost`.
pub fn[Kind, Prop, Ev] MockHost::alloc_container(
  self : MockHost[Kind, Prop, Ev],
) -> Int32 {
  let id = self.next_id
  self.next_id += 1
  self.put_slot(id, { kind: None, children: [], props: None, events: None, })
  id
}

///|
/// Return the named slot a child node was inserted into, if any.
pub fn[Kind, Prop, Ev] MockHost::slot_of(
  self : MockHost[Kind, Prop, Ev],
  node : Int32,
) -> String? {
  match self.slots {
    Some(m) => m.get(node)
    None => None
  }
}

///|
/// Return the root container ID (`0`).
pub fn[Kind, Prop, Ev] MockHost::root_id(
  self : MockHost[Kind, Prop, Ev],
) -> Int32 {
  self.root_id
}

///|
/// Return the ordered child IDs under `parent`.
pub fn[Kind, Prop, Ev] MockHost::children_of(
  self : MockHost[Kind, Prop, Ev],
  parent : Int32,
) -> Array[Int32] {
  match self.get_slot(parent) {
    Some(s) => s.children.copy()
    None => []
  }
}

///|
/// Read a property value stored on `node`.
pub fn[Kind, Prop, Ev] MockHost::prop_of(
  self : MockHost[Kind, Prop, Ev],
  node : Int32,
  key : String,
) -> Prop? {
  match self.get_slot(node) {
    Some(s) =>
      match s.props {
        Some(m) => m.get(key)
        None => None
      }
    None => None
  }
}

///|
/// Read the `Kind` of `node`.
pub fn[Kind, Prop, Ev] MockHost::kind_of(
  self : MockHost[Kind, Prop, Ev],
  node : Int32,
) -> Kind? {
  match self.get_slot(node) {
    Some(s) => s.kind
    None => None
  }
}

///|
/// Return all node IDs destroyed so far.
pub fn[Kind, Prop, Ev] MockHost::destroyed_ids(
  self : MockHost[Kind, Prop, Ev],
) -> Array[Int32] {
  self.destroyed.copy()
}

///|
/// Return all node IDs blurred so far.
pub fn[Kind, Prop, Ev] MockHost::blurred_ids(
  self : MockHost[Kind, Prop, Ev],
) -> Array[Int32] {
  self.blurred.copy()
}

///|
/// Return total `insert_before` calls recorded (resettable with `reset_counters`).
pub fn[Kind, Prop, Ev] MockHost::moves(
  self : MockHost[Kind, Prop, Ev],
) -> Int32 {
  self.move_count
}

///|
/// Return total `set_prop` calls recorded.
pub fn[Kind, Prop, Ev] MockHost::prop_writes(
  self : MockHost[Kind, Prop, Ev],
) -> Int32 {
  self.set_prop_count
}

///|
/// Return total completed commit batches (`end_commit` calls).
pub fn[Kind, Prop, Ev] MockHost::commits(
  self : MockHost[Kind, Prop, Ev],
) -> Int32 {
  self.commit_count
}

///|
/// Return total `remove_prop` calls recorded.
pub fn[Kind, Prop, Ev] MockHost::prop_removals(
  self : MockHost[Kind, Prop, Ev],
) -> Int32 {
  self.remove_prop_count
}

///|
/// Return total `set_events` calls recorded.
pub fn[Kind, Prop, Ev] MockHost::event_binds(
  self : MockHost[Kind, Prop, Ev],
) -> Int32 {
  self.event_bind_count
}

///|
/// Return number of currently live (created and not yet destroyed) host nodes.
pub fn[Kind, Prop, Ev] MockHost::live_node_count(
  self : MockHost[Kind, Prop, Ev],
) -> Int32 {
  self.live_count
}

///|
/// Reset move / prop-write / commit counters.
pub fn[Kind, Prop, Ev] MockHost::reset_counters(
  self : MockHost[Kind, Prop, Ev],
) -> Unit {
  self.move_count = 0
  self.set_prop_count = 0
  self.remove_prop_count = 0
  self.event_bind_count = 0
  self.commit_count = 0
}

///|
/// Return the event names currently bound to `node`.
pub fn[Kind, Prop, Ev] MockHost::event_names_of(
  self : MockHost[Kind, Prop, Ev],
  node : Int32,
) -> Array[String] {
  match self.get_slot(node) {
    Some(s) =>
      match s.events {
        Some(evs) => evs.map(fn(p) { p.0 })
        None => []
      }
    None => []
  }
}

///|
/// Shared body of the mock `insert_before` / `insert_slot`: (re)insert
/// `child` under `parent` before `anchor` (appending when the anchor is
/// absent), removing any previous occurrence first.
fn[Kind, Prop, Ev] MockHost::move_child(
  self : MockHost[Kind, Prop, Ev],
  parent : Int32,
  child : Int32,
  anchor : Int32?,
) -> Unit {
  guard self.get_slot(parent) is Some(ps) else { return }
  let list = ps.children
  // Remove existing occurrence if moving within same parent.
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
        list.push(child)
      }
    }
    None => list.push(child)
  }
}

///|
/// Build a `ReconcilerHost[Int32, Kind, Prop, Ev]` backed by this `MockHost`.
pub fn[Kind, Prop, Ev] MockHost::to_reconciler_host(
  self : MockHost[Kind, Prop, Ev],
  is_controlled_prop~ : (Kind, String) -> Bool = fn(_, _) { false },
  is_virtual~ : (
    Kind,
    ArrayView[(String, Prop)],
    ArrayView[(String, () -> Prop?)],
    ArrayView[(String, (Ev) -> Unit)],
  ) -> Bool = fn(_, _, _, _) { false },
  will_unmount? : (Int32) -> Bool,
) -> ReconcilerHost[Int32, Kind, Prop, Ev] {
  ReconcilerHost::make(
    create=fn(kind) {
      let id = self.next_id
      self.next_id += 1
      self.put_slot(id, {
        kind: Some(kind),
        children: [],
        props: None,
        events: None,
      })
      self.live_count += 1
      id
    },
    insert_before=fn(parent, child, anchor) {
      self.move_count += 1
      self.move_child(parent, child, anchor)
    },
    insert_slot=fn(parent, slot_name, child, anchor) {
      let slots = match self.slots {
        Some(m) => m
        None => {
          let m : Map[Int32, String] = Map([])
          self.slots = Some(m)
          m
        }
      }
      slots[child] = slot_name
      self.move_count += 1
      self.move_child(parent, child, anchor)
    },
    remove=fn(parent, child) {
      match self.get_slot(parent) {
        Some(s) => {
          let list = s.children
          for i = 0; i < list.length(); i = i + 1 {
            if list[i] == child {
              ignore(list.remove(i))
              break
            }
          }
        }
        None => ()
      }
    },
    destroy=fn(node) {
      self.destroyed.push(node)
      if node >= 0 && node < self.nodes.length() {
        match self.nodes[node] {
          Some(s) => {
            if s.kind is Some(_) {
              self.live_count -= 1
            }
            self.nodes[node] = None
          }
          None => ()
        }
      } else {
        match self.sparse_nodes {
          Some(m) =>
            match m.get(node) {
              Some(s) => {
                if s.kind is Some(_) {
                  self.live_count -= 1
                }
                m.remove(node)
              }
              None => ()
            }
          None => ()
        }
      }
    },
    set_prop=fn(node, key, val) {
      self.set_prop_count += 1
      match self.get_slot(node) {
        Some(s) => {
          let m = match s.props {
            Some(m) => m
            None => {
              let m : Map[String, Prop] = Map([])
              s.props = Some(m)
              m
            }
          }
          m[key] = val
        }
        None => ()
      }
    },
    remove_prop=fn(node, key) {
      self.remove_prop_count += 1
      match self.get_slot(node) {
        Some(s) =>
          match s.props {
            Some(m) => m.remove(key)
            None => ()
          }
        None => ()
      }
    },
    set_events=fn(node, evs) {
      self.event_bind_count += 1
      match self.get_slot(node) {
        Some(s) =>
          s.events = if evs.is_empty() { None } else { Some(evs.to_owned()) }
        None => ()
      }
    },
    blur=fn(node) { self.blurred.push(node) },
    begin_commit=fn() { () },
    end_commit=fn() { self.commit_count += 1 },
    is_controlled_prop~,
    is_virtual~,
    node_id=fn(id) { id },
    will_unmount?,
  )
}
