///|
/// Reactive position signals (`index`, `count`) updated in a single `Graph::batch`
/// whenever a keyed/unkeyed sibling list changes (inspired by NSH `Position`).
pub struct RowPosition {
  priv index_sig : @Reactive.Signal[Int32]
  priv count_sig : @Reactive.Signal[Int32]
}

///|
/// Read the reactive 0-based index of this row within its parent (tracks dependency in active effect/memo).
pub fn RowPosition::index(self : RowPosition) -> Int32 {
  self.index_sig.get()
}

///|
/// Read the reactive total sibling count of this row's parent (tracks dependency in active effect/memo).
pub fn RowPosition::count(self : RowPosition) -> Int32 {
  self.count_sig.get()
}

///|
/// Structural and reactive diagnostics snapshot returned by `LiveTree::stats`.
#valtype
#unsafe_cycle_free
#derive(Eq, Debug)
pub(all) struct TreeStats {
  total_live_nodes : Int32
  materialized_nodes : Int32
  virtual_nodes : Int32
  kept_subtrees : Int32
  active_refs : Int32
  pending_patches : Int32
  active_dyn_owners : Int32
  active_pos_owners : Int32
}

///|
/// Immutable virtual specification of a single node in a tree reconciled by `LiveTree`.
/// Supports keyed identity, `ref_name` lookup, `keep_alive` parking, named `slot` placement,
/// `portal_target` overlay redirection, `tab_index` focus ring rank, `on_mount` teardown hooks,
/// static `props`, zero-VDOM reactive `dyn_props`, and host `events`.
pub struct SpecNode[Node, Kind, Prop, Ev] {
  kind : Kind
  key : String?
  ref_name : String?
  keep_alive : Bool
  slot : String?
  portal_target : Node?
  tab_index : Int32?
  on_mount : ((Node) -> () -> Unit)?
  props : Array[(String, Prop)]
  dyn_props : Array[(String, () -> Prop?)]
  events : Array[(String, (Ev) -> Unit)]
  children : Array[SpecNode[Node, Kind, Prop, Ev]]
}

///|
/// Construct a `SpecNode[Node, Kind, Prop, Ev]`.
pub fn[Node, Kind, Prop, Ev] SpecNode::make(
  kind : Kind,
  key? : String,
  ref_name? : String,
  keep_alive~ : Bool = false,
  slot? : String,
  portal_target? : Node,
  tab_index? : Int32,
  on_mount? : (Node) -> () -> Unit,
  props~ : ArrayView[(String, Prop)] = [],
  dyn_props~ : ArrayView[(String, () -> Prop?)] = [],
  events~ : ArrayView[(String, (Ev) -> Unit)] = [],
  children~ : ArrayView[SpecNode[Node, Kind, Prop, Ev]] = [],
) -> SpecNode[Node, Kind, Prop, Ev] {
  {
    kind,
    key,
    ref_name,
    keep_alive,
    slot,
    portal_target,
    tab_index,
    on_mount,
    props: if props.is_empty() {
      []
    } else {
      props.to_owned()
    },
    dyn_props: if dyn_props.is_empty() {
      []
    } else {
      dyn_props.to_owned()
    },
    events: if events.is_empty() {
      []
    } else {
      events.to_owned()
    },
    children: if children.is_empty() {
      []
    } else {
      children.to_owned()
    },
  }
}

///|
/// Minimal host operations contract implemented by DOM, AppKit, GTK4, Holt `RingCore[D]`, or `MockHost`.
pub struct ReconcilerHost[Node, Kind, Prop, Ev] {
  create : (Kind) -> Node
  insert_before : (Node, Node, Node?) -> Unit
  insert_slot : (Node, String, Node, Node?) -> Unit
  remove : (Node, Node) -> Unit
  destroy : (Node) -> Unit
  set_prop : (Node, String, Prop) -> Unit
  remove_prop : (Node, String) -> Unit
  set_events : (Node, ArrayView[(String, (Ev) -> Unit)]) -> Unit
  blur : (Node) -> Unit
  begin_commit : () -> Unit
  end_commit : () -> Unit
  is_controlled_prop : (Kind, String) -> Bool
  is_virtual : (
    Kind,
    ArrayView[(String, Prop)],
    ArrayView[(String, () -> Prop?)],
    ArrayView[(String, (Ev) -> Unit)],
  ) -> Bool
  node_id : ((Node) -> Int32)?
  will_unmount : ((Node) -> Bool)?
}

///|
/// Construct a `ReconcilerHost` with sensible no-op defaults for optional hooks
/// (`insert_slot`, `set_events`, `blur`, `begin_commit`, `end_commit`, `is_controlled_prop`, `is_virtual`, `node_id`, `will_unmount`).
pub fn[Node, Kind, Prop, Ev] ReconcilerHost::make(
  create~ : (Kind) -> Node,
  insert_before~ : (Node, Node, Node?) -> Unit,
  remove~ : (Node, Node) -> Unit,
  destroy~ : (Node) -> Unit,
  set_prop~ : (Node, String, Prop) -> Unit,
  remove_prop~ : (Node, String) -> Unit,
  insert_slot? : (Node, String, Node, Node?) -> Unit,
  set_events~ : (Node, ArrayView[(String, (Ev) -> Unit)]) -> Unit = fn(_, _) {
    ()
  },
  blur~ : (Node) -> Unit = fn(_) { () },
  begin_commit~ : () -> Unit = fn() { () },
  end_commit~ : () -> Unit = fn() { () },
  is_controlled_prop~ : (Kind, String) -> Bool = fn(_, _) { false },
  is_virtual~ : (
    Kind,
    ArrayView[(String, Prop)],
    ArrayView[(String, () -> Prop?)],
    ArrayView[(String, (Ev) -> Unit)],
  ) -> Bool = fn(_, _, _, _) { false },
  node_id? : (Node) -> Int32,
  will_unmount? : (Node) -> Bool,
) -> ReconcilerHost[Node, Kind, Prop, Ev] {
  let slot_fn = match insert_slot {
    Some(f) => f
    None =>
      fn(parent, _slot, child, anchor) { insert_before(parent, child, anchor) }
  }
  {
    create,
    insert_before,
    insert_slot: slot_fn,
    remove,
    destroy,
    set_prop,
    remove_prop,
    set_events,
    blur,
    begin_commit,
    end_commit,
    is_controlled_prop,
    is_virtual,
    node_id,
    will_unmount,
  }
}
