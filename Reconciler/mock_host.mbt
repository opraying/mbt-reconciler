///|
/// Pure-MoonBit in-memory mock host for deterministic reconciler tests (`native + js`).
pub struct MockHost[Kind, Prop, Ev] {
  priv mut next_id : Int32
  priv root_id : Int32
  priv kinds : Map[Int32, Kind]
  priv children : Map[Int32, Array[Int32]]
  priv slots : Map[Int32, String]
  priv props : Map[Int32, Map[String, Prop]]
  priv events : Map[Int32, Array[(String, (Ev) -> Unit)]]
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
  let children : Map[Int32, Array[Int32]] = Map([])
  children[0] = []
  {
    next_id: 1,
    root_id: 0,
    kinds: Map([]),
    children,
    slots: Map([]),
    props: Map([]),
    events: Map([]),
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
/// Allocate a standalone overlay/portal container ID in this `MockHost`.
pub fn[Kind, Prop, Ev] MockHost::alloc_container(
  self : MockHost[Kind, Prop, Ev],
) -> Int32 {
  let id = self.next_id
  self.next_id += 1
  self.children[id] = []
  id
}

///|
/// Return the named slot a child node was inserted into, if any.
pub fn[Kind, Prop, Ev] MockHost::slot_of(
  self : MockHost[Kind, Prop, Ev],
  node : Int32,
) -> String? {
  self.slots.get(node)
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
  self.children.get(parent).unwrap_or([]).copy()
}

///|
/// Read a property value stored on `node`.
pub fn[Kind, Prop, Ev] MockHost::prop_of(
  self : MockHost[Kind, Prop, Ev],
  node : Int32,
  key : String,
) -> Prop? {
  match self.props.get(node) {
    Some(m) => m.get(key)
    None => None
  }
}

///|
/// Read the `Kind` of `node`.
pub fn[Kind, Prop, Ev] MockHost::kind_of(
  self : MockHost[Kind, Prop, Ev],
  node : Int32,
) -> Kind? {
  self.kinds.get(node)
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
  self.kinds.length()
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
  match self.events.get(node) {
    Some(evs) => evs.map(fn(p) { p.0 })
    None => []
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
      self.kinds[id] = kind
      self.children[id] = []
      self.props[id] = Map([])
      self.events[id] = []
      id
    },
    insert_before=fn(parent, child, anchor) {
      self.move_count += 1
      let list = self.children.get(parent).unwrap_or([])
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
      self.children[parent] = list
    },
    insert_slot=fn(parent, slot_name, child, anchor) {
      self.slots[child] = slot_name
      self.move_count += 1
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
            list.push(child)
          }
        }
        None => list.push(child)
      }
      self.children[parent] = list
    },
    remove=fn(parent, child) {
      match self.children.get(parent) {
        Some(list) =>
          for i = 0; i < list.length(); i = i + 1 {
            if list[i] == child {
              ignore(list.remove(i))
              break
            }
          }
        None => ()
      }
    },
    destroy=fn(node) {
      self.destroyed.push(node)
      self.kinds.remove(node)
      self.children.remove(node)
      self.props.remove(node)
      self.events.remove(node)
    },
    set_prop=fn(node, key, val) {
      self.set_prop_count += 1
      match self.props.get(node) {
        Some(m) => m[key] = val
        None => ()
      }
    },
    remove_prop=fn(node, key) {
      self.remove_prop_count += 1
      match self.props.get(node) {
        Some(m) => m.remove(key)
        None => ()
      }
    },
    set_events=fn(node, evs) {
      self.event_bind_count += 1
      self.events[node] = evs.to_owned()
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
