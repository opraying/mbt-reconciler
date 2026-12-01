///|
priv struct LiveNode[Node, Kind, Prop, Ev] {
  mut host_node : Node?
  kind : Kind
  key : String?
  mut ref_name : String?
  mut keep_alive : Bool
  slot : String?
  portal_target : Node?
  mut tab_index : Int32?
  mut mount_cleanup : (() -> Unit)?
  props : Map[String, Prop]
  events : Map[String, (Ev) -> Unit]
  mut event_names : Array[String]
  children : Array[LiveNode[Node, Kind, Prop, Ev]]
  kept : Map[String, LiveNode[Node, Kind, Prop, Ev]]
  controlled_wanted : Map[String, Prop]
  controlled_actual : Map[String, Prop]
  mut syncing : Bool
  mut dyn_owner : @Reactive.Owner?
  mut pos_owner : @Reactive.Owner?
  mut position : RowPosition?
  mut row_index : Int32
  mut sibling_count : Int32
  mut parked : Bool
  mut disposed : Bool
}

///|
priv struct PendingPatch[Node, Kind, Prop, Ev] {
  live : LiveNode[Node, Kind, Prop, Ev]
  hnode : Node
  key : String
  val : Prop?
}

///|
/// Retained mirror tree reconciling `SpecNode` snapshots onto any `ReconcilerHost`.
pub struct LiveTree[Node, Kind, Prop, Ev] {
  priv root_container : Node
  priv host : ReconcilerHost[Node, Kind, Prop, Ev]
  priv graph : @Reactive.Graph
  priv auto_flush : Bool
  priv mut in_commit : Bool
  priv pending_patches : Array[PendingPatch[Node, Kind, Prop, Ev]]
  priv refs : Map[String, Node]
  priv live_by_id : Map[Int32, LiveNode[Node, Kind, Prop, Ev]]
  priv mut root_live : LiveNode[Node, Kind, Prop, Ev]?
  priv mut focused : Node?
  priv mut disposed : Bool
}

///|
/// Mount a new `LiveTree` into `root_container` with the initial `spec`.
/// Set `auto_flush=false` to coalesce reactive `dyn_props` updates into `flush_patches()` per display frame.
pub fn[Node : Eq, Kind, Prop : Eq, Ev] LiveTree::mount(
  root_container : Node,
  host : ReconcilerHost[Node, Kind, Prop, Ev],
  spec : SpecNode[Node, Kind, Prop, Ev],
  graph? : @Reactive.Graph,
  auto_flush~ : Bool = true,
) -> LiveTree[Node, Kind, Prop, Ev] {
  let g = graph.unwrap_or(@Reactive.Graph::default_graph())
  let tree : LiveTree[Node, Kind, Prop, Ev] = {
    root_container,
    host,
    graph: g,
    auto_flush,
    in_commit: false,
    pending_patches: [],
    refs: Map([]),
    live_by_id: Map([]),
    root_live: None,
    focused: None,
    disposed: false,
  }
  tree.in_commit = true
  (tree.host.begin_commit)()
  let live = mount_node(tree, root_container, None, spec)
  tree.root_live = Some(live)
  (tree.host.end_commit)()
  tree.in_commit = false
  tree
}

///|
/// Reconcile `spec` against the currently mounted tree inside a single `begin_commit`..`end_commit` batch.
pub fn[Node : Eq, Kind : Eq, Prop : Eq, Ev] LiveTree::reconcile(
  self : LiveTree[Node, Kind, Prop, Ev],
  spec : SpecNode[Node, Kind, Prop, Ev],
) -> Unit {
  if self.disposed {
    return
  }
  self.in_commit = true
  (self.host.begin_commit)()
  ignore(drain_pending_patches(self))
  match self.root_live {
    Some(old) => {
      let next = patch_node(self, self.root_container, None, old, spec)
      self.root_live = Some(next)
    }
    None => {
      let live = mount_node(self, self.root_container, None, spec)
      self.root_live = Some(live)
    }
  }
  (self.host.end_commit)()
  self.in_commit = false
}

///|
/// Return `true` when queued reactive `dyn_props` patches are waiting for `flush_patches()`.
pub fn[Node, Kind, Prop, Ev] LiveTree::has_pending_patches(
  self : LiveTree[Node, Kind, Prop, Ev],
) -> Bool {
  !self.pending_patches.is_empty()
}

///|
/// Flush all coalesced reactive `dyn_props` patches inside a single `begin_commit`..`end_commit` batch.
/// Returns the number of host prop writes/removals applied.
pub fn[Node, Kind, Prop : Eq, Ev] LiveTree::flush_patches(
  self : LiveTree[Node, Kind, Prop, Ev],
) -> Int32 {
  if self.disposed || self.pending_patches.is_empty() {
    return 0
  }
  self.in_commit = true
  (self.host.begin_commit)()
  let applied = drain_pending_patches(self)
  (self.host.end_commit)()
  self.in_commit = false
  applied
}

///|
/// Dispatch a host event through the stable per-node event table without requiring host re-binding.
/// Returns `true` if a handler was found and invoked.
pub fn[Node : Eq, Kind, Prop, Ev] LiveTree::dispatch_event(
  self : LiveTree[Node, Kind, Prop, Ev],
  node : Node,
  event_name : String,
  payload : Ev,
) -> Bool {
  guard lookup_live_by_host(self, node) is Some(live) else { return false }
  if live.disposed || live.parked {
    return false
  }
  match live.events.get(event_name) {
    Some(handler) => {
      handler(payload)
      true
    }
    None => false
  }
}

///|
/// Evict and destroy any parked `keep_alive` subtree matching `key` anywhere in the tree.
/// Returns the number of evicted subtrees.
pub fn[Node, Kind, Prop, Ev] LiveTree::evict_kept(
  self : LiveTree[Node, Kind, Prop, Ev],
  key : String,
) -> Int32 {
  guard self.root_live is Some(root) else { return 0 }
  evict_kept_recursive(self, root, key)
}

///|
/// Count total currently parked `keep_alive` subtrees across the tree.
pub fn[Node, Kind, Prop, Ev] LiveTree::kept_count(
  self : LiveTree[Node, Kind, Prop, Ev],
) -> Int32 {
  match self.root_live {
    Some(root) => count_kept_recursive(root)
    None => 0
  }
}

///|
/// Look up the currently mounted, materialized host `Node` bound to `ref_name`.
/// Returns `None` if the node is unmounted, parked (`keep_alive`), or elided (`virtual`).
pub fn[Node, Kind, Prop, Ev] LiveTree::node_by_ref(
  self : LiveTree[Node, Kind, Prop, Ev],
  name : String,
) -> Node? {
  self.refs.get(name)
}

///|
/// Return (lazily creating) the reactive `RowPosition` (`index`, `count` signals) for `node`.
/// Position signals are updated in a single `Graph::batch` whenever sibling lists reconcile.
pub fn[Node : Eq, Kind, Prop, Ev] LiveTree::row_position(
  self : LiveTree[Node, Kind, Prop, Ev],
  node : Node,
) -> RowPosition? {
  guard lookup_live_by_host(self, node) is Some(live) else { return None }
  if live.disposed {
    return None
  }
  match live.position {
    Some(p) => Some(p)
    None => {
      let (owner, pos) = self.graph.root(fn() {
        let index_sig = self.graph.signal(live.row_index)
        let count_sig = self.graph.signal(live.sibling_count)
        { index_sig, count_sig, }
      })
      live.pos_owner = Some(owner)
      live.position = Some(pos)
      Some(pos)
    }
  }
}

///|
/// Return a structural and reactive diagnostics snapshot (`TreeStats`) of the mounted tree.
pub fn[Node, Kind, Prop, Ev] LiveTree::stats(
  self : LiveTree[Node, Kind, Prop, Ev],
) -> TreeStats {
  let mut total = 0
  let mut mat = 0
  let mut virt = 0
  let mut dyn_o = 0
  let mut pos_o = 0
  fn walk(live : LiveNode[Node, Kind, Prop, Ev]) {
    total += 1
    match live.host_node {
      Some(_) => mat += 1
      None => virt += 1
    }
    if live.dyn_owner is Some(_) {
      dyn_o += 1
    }
    if live.pos_owner is Some(_) {
      pos_o += 1
    }
    for c in live.children {
      walk(c)
    }
  }
  match self.root_live {
    Some(root) => walk(root)
    None => ()
  }
  {
    total_live_nodes: total,
    materialized_nodes: mat,
    virtual_nodes: virt,
    kept_subtrees: self.kept_count(),
    active_refs: self.refs.length(),
    pending_patches: self.pending_patches.length(),
    active_dyn_owners: dyn_o,
    active_pos_owners: pos_o,
  }
}

///|
/// Compute the deterministic Tab / Shift+Tab focus ring order of all mounted, materialized nodes
/// with `tab_index >= 0` (positive ranks sorted ascending first, then `0` in tree order; negative skipped).
pub fn[Node, Kind, Prop, Ev] LiveTree::focus_order(
  self : LiveTree[Node, Kind, Prop, Ev],
) -> Array[Node] {
  let positive : Array[(Int32, Int32, Node)] = []
  let natural : Array[Node] = []
  let seq = Ref(0)
  fn walk(live : LiveNode[Node, Kind, Prop, Ev]) {
    if live.parked || live.disposed {
      return
    }
    match (live.host_node, live.tab_index) {
      (Some(hnode), Some(ti)) if ti > 0 => {
        positive.push((ti, seq.val, hnode))
        seq.val += 1
      }
      (Some(hnode), Some(ti)) if ti == 0 => natural.push(hnode)
      _ => ()
    }
    for c in live.children {
      walk(c)
    }
  }
  match self.root_live {
    Some(root) => walk(root)
    None => ()
  }
  positive.sort_by(fn(a, b) {
    if a.0 != b.0 {
      a.0.compare(b.0)
    } else {
      a.1.compare(b.1)
    }
  })
  let out : Array[Node] = []
  for item in positive {
    out.push(item.2)
  }
  for n in natural {
    out.push(n)
  }
  out
}

///|
/// Record which host `Node` currently holds focus (enabling auto-blur when its subtree unmounts or parks).
pub fn[Node, Kind, Prop, Ev] LiveTree::set_focused(
  self : LiveTree[Node, Kind, Prop, Ev],
  node : Node?,
) -> Unit {
  self.focused = node
}

///|
/// Read the currently tracked focused host `Node`, if any.
pub fn[Node, Kind, Prop, Ev] LiveTree::focused(
  self : LiveTree[Node, Kind, Prop, Ev],
) -> Node? {
  self.focused
}

///|
/// Return the root materialized host `Node` (or `None` if the root itself is elided or disposed).
pub fn[Node, Kind, Prop, Ev] LiveTree::root_node(
  self : LiveTree[Node, Kind, Prop, Ev],
) -> Node? {
  match self.root_live {
    Some(live) => live.host_node
    None => None
  }
}

///|
/// Notify the reconciler that a controlled native widget `node` changed `prop_key` to `actual_val`.
/// Runs `on_event()` (which may reconcile a new state); if the model rejected or modified the value,
/// echoes `wanted` back to `host.set_prop` under a re-entrancy `syncing` guard.
pub fn[Node : Eq, Kind, Prop : Eq, Ev] LiveTree::notify_controlled_change(
  self : LiveTree[Node, Kind, Prop, Ev],
  node : Node,
  prop_key : String,
  actual_val : Prop,
  on_event : () -> Unit,
) -> Unit {
  guard lookup_live_by_host(self, node) is Some(live) else {
    on_event()
    return
  }
  if live.syncing {
    return
  }
  live.controlled_actual[prop_key] = actual_val
  on_event()
  if live.disposed || live.parked {
    return
  }
  match live.controlled_wanted.get(prop_key) {
    Some(wanted) =>
      if live.controlled_actual.get(prop_key) != Some(wanted) {
        let outer_commit = self.in_commit
        if !outer_commit {
          self.in_commit = true
          (self.host.begin_commit)()
        }
        live.syncing = true
        (self.host.set_prop)(node, prop_key, wanted)
        live.controlled_actual[prop_key] = wanted
        live.props[prop_key] = wanted
        live.syncing = false
        if !outer_commit {
          (self.host.end_commit)()
          self.in_commit = false
        }
      }
    None => ()
  }
}

///|
/// Unmount the entire tree (including all parked `keep_alive` subtrees),
/// auto-blurring any focused descendant and disposing all `@Reactive.Owner`s.
pub fn[Node : Eq, Kind, Prop, Ev] LiveTree::dispose(
  self : LiveTree[Node, Kind, Prop, Ev],
) -> Unit {
  if self.disposed {
    return
  }
  self.disposed = true
  self.pending_patches.clear()
  self.in_commit = true
  (self.host.begin_commit)()
  match self.root_live {
    Some(live) => {
      unmount_node(self, self.root_container, live)
      self.root_live = None
    }
    None => ()
  }
  self.live_by_id.clear()
  (self.host.end_commit)()
  self.in_commit = false
}

///|
fn[Node, Kind, Prop, Ev] index_host_node(
  tree : LiveTree[Node, Kind, Prop, Ev],
  live : LiveNode[Node, Kind, Prop, Ev],
  hnode : Node,
) -> Unit {
  match tree.host.node_id {
    Some(id_fn) => tree.live_by_id[id_fn(hnode)] = live
    None => ()
  }
}

///|
fn[Node, Kind, Prop, Ev] unindex_host_node(
  tree : LiveTree[Node, Kind, Prop, Ev],
  hnode : Node,
) -> Unit {
  match tree.host.node_id {
    Some(id_fn) => tree.live_by_id.remove(id_fn(hnode))
    None => ()
  }
}

///|
fn[Node : Eq, Kind, Prop, Ev] lookup_live_by_host(
  tree : LiveTree[Node, Kind, Prop, Ev],
  target : Node,
) -> LiveNode[Node, Kind, Prop, Ev]? {
  match tree.host.node_id {
    Some(id_fn) =>
      match tree.live_by_id.get(id_fn(target)) {
        Some(live) if !live.disposed && live.host_node == Some(target) =>
          Some(live)
        _ => None
      }
    None =>
      match tree.root_live {
        Some(root) => find_live_by_host(root, target)
        None => None
      }
  }
}

///|
fn[Node : Eq, Kind, Prop, Ev] find_live_by_host(
  live : LiveNode[Node, Kind, Prop, Ev],
  target : Node,
) -> LiveNode[Node, Kind, Prop, Ev]? {
  if live.host_node == Some(target) {
    return Some(live)
  }
  for c in live.children {
    match find_live_by_host(c, target) {
      Some(found) => return Some(found)
      None => ()
    }
  }
  None
}

///|
fn[Node, Kind, Prop, Ev] first_host_node(
  live : LiveNode[Node, Kind, Prop, Ev],
) -> Node? {
  if live.portal_target is Some(_) {
    return None
  }
  match live.host_node {
    Some(n) => Some(n)
    None => {
      for c in live.children {
        match first_host_node(c) {
          Some(n) => return Some(n)
          None => ()
        }
      }
      None
    }
  }
}

///|
fn[Node : Eq, Kind, Prop, Ev] blur_if_inside(
  tree : LiveTree[Node, Kind, Prop, Ev],
  live : LiveNode[Node, Kind, Prop, Ev],
) -> Unit {
  match tree.focused {
    Some(f) =>
      if find_live_by_host(live, f) is Some(_) {
        (tree.host.blur)(f)
        tree.focused = None
      }
    None => ()
  }
}

///|
fn[Node, Kind, Prop, Ev] dispose_dyn_owner(
  live : LiveNode[Node, Kind, Prop, Ev],
) -> Unit {
  match live.dyn_owner {
    Some(owner) => {
      owner.dispose()
      live.dyn_owner = None
    }
    None => ()
  }
}

///|
fn[Node, Kind, Prop, Ev] dispose_pos_owner(
  live : LiveNode[Node, Kind, Prop, Ev],
) -> Unit {
  match live.pos_owner {
    Some(owner) => {
      owner.dispose()
      live.pos_owner = None
      live.position = None
    }
    None => ()
  }
}

///|
fn[Node, Kind, Prop, Ev] register_ref(
  tree : LiveTree[Node, Kind, Prop, Ev],
  name : String?,
  node : Node?,
) -> Unit {
  match (name, node) {
    (Some(r), Some(n)) => tree.refs[r] = n
    _ => ()
  }
}

///|
fn[Node : Eq, Kind, Prop, Ev] unregister_ref(
  tree : LiveTree[Node, Kind, Prop, Ev],
  name : String?,
  node : Node?,
) -> Unit {
  match (name, node) {
    (Some(r), Some(n)) => if tree.refs.get(r) == Some(n) { tree.refs.remove(r) }
    _ => ()
  }
}

///|
fn[Node, Kind, Prop, Ev] register_refs_recursive(
  tree : LiveTree[Node, Kind, Prop, Ev],
  live : LiveNode[Node, Kind, Prop, Ev],
) -> Unit {
  register_ref(tree, live.ref_name, live.host_node)
  for c in live.children {
    register_refs_recursive(tree, c)
  }
}

///|
fn[Node : Eq, Kind, Prop, Ev] unregister_refs_recursive(
  tree : LiveTree[Node, Kind, Prop, Ev],
  live : LiveNode[Node, Kind, Prop, Ev],
) -> Unit {
  unregister_ref(tree, live.ref_name, live.host_node)
  for c in live.children {
    unregister_refs_recursive(tree, c)
  }
}

///|
fn[Node, Kind, Prop, Ev] park_owners_recursive(
  live : LiveNode[Node, Kind, Prop, Ev],
) -> Unit {
  live.parked = true
  match live.dyn_owner {
    Some(owner) => owner.park()
    None => ()
  }
  for c in live.children {
    park_owners_recursive(c)
  }
}

///|
fn[Node, Kind, Prop, Ev] unpark_owners_recursive(
  live : LiveNode[Node, Kind, Prop, Ev],
) -> Unit {
  live.parked = false
  match live.dyn_owner {
    Some(owner) => owner.unpark()
    None => ()
  }
  for c in live.children {
    unpark_owners_recursive(c)
  }
}

///|
fn[Node, Kind, Prop, Ev] count_kept_recursive(
  live : LiveNode[Node, Kind, Prop, Ev],
) -> Int32 {
  let mut total = live.kept.length()
  for c in live.children {
    total += count_kept_recursive(c)
  }
  for _, k in live.kept {
    total += count_kept_recursive(k)
  }
  total
}

///|
fn[Node, Kind, Prop, Ev] evict_kept_recursive(
  tree : LiveTree[Node, Kind, Prop, Ev],
  live : LiveNode[Node, Kind, Prop, Ev],
  key : String,
) -> Int32 {
  let mut count = 0
  match live.kept.get(key) {
    Some(parked) => {
      live.kept.remove(key)
      destroy_parked_subtree(tree, parked)
      count += 1
    }
    None => ()
  }
  for c in live.children {
    count += evict_kept_recursive(tree, c, key)
  }
  count
}

///|
fn[Node, Kind, Prop, Ev] run_mount_cleanup(
  live : LiveNode[Node, Kind, Prop, Ev],
) -> Unit {
  match live.mount_cleanup {
    Some(cleanup) => {
      live.mount_cleanup = None
      cleanup()
    }
    None => ()
  }
}

///|
fn[Node, Kind, Prop, Ev] destroy_parked_subtree(
  tree : LiveTree[Node, Kind, Prop, Ev],
  live : LiveNode[Node, Kind, Prop, Ev],
) -> Unit {
  if live.disposed {
    return
  }
  live.disposed = true
  run_mount_cleanup(live)
  dispose_dyn_owner(live)
  dispose_pos_owner(live)
  for _, k in live.kept {
    destroy_parked_subtree(tree, k)
  }
  live.kept.clear()
  for c in live.children {
    destroy_parked_subtree(tree, c)
  }
  live.children.clear()
  match live.host_node {
    Some(hnode) => {
      unindex_host_node(tree, hnode)
      (tree.host.destroy)(hnode)
    }
    None => ()
  }
}

///|
fn[Node, Kind, Prop, Ev] detach_nested_portals(
  tree : LiveTree[Node, Kind, Prop, Ev],
  live : LiveNode[Node, Kind, Prop, Ev],
) -> Unit {
  for c in live.children {
    match c.portal_target {
      Some(pt) => detach_physical(tree, pt, c)
      None => detach_nested_portals(tree, c)
    }
  }
}

///|
fn[Node, Kind, Prop, Ev] attach_nested_portals(
  tree : LiveTree[Node, Kind, Prop, Ev],
  live : LiveNode[Node, Kind, Prop, Ev],
) -> Unit {
  for c in live.children {
    match c.portal_target {
      Some(pt) => attach_physical(tree, pt, c, None)
      None => attach_nested_portals(tree, c)
    }
  }
}

///|
fn[Node, Kind, Prop, Ev] detach_physical(
  tree : LiveTree[Node, Kind, Prop, Ev],
  parent_host : Node,
  live : LiveNode[Node, Kind, Prop, Ev],
) -> Unit {
  let effective_parent = match live.portal_target {
    Some(pt) => pt
    None => parent_host
  }
  match live.host_node {
    Some(hnode) => {
      detach_nested_portals(tree, live)
      (tree.host.remove)(effective_parent, hnode)
    }
    None =>
      for c in live.children {
        detach_physical(tree, effective_parent, c)
      }
  }
}

///|
fn[Node, Kind, Prop, Ev] attach_physical(
  tree : LiveTree[Node, Kind, Prop, Ev],
  parent_host : Node,
  live : LiveNode[Node, Kind, Prop, Ev],
  anchor : Node?,
) -> Unit {
  let effective_parent = match live.portal_target {
    Some(pt) => pt
    None => parent_host
  }
  let effective_anchor = match live.portal_target {
    Some(_) => None
    None => anchor
  }
  match live.host_node {
    Some(hnode) => {
      insert_node_in_host(
        tree,
        effective_parent,
        live.slot,
        hnode,
        effective_anchor,
      )
      attach_nested_portals(tree, live)
    }
    None =>
      for c in live.children {
        attach_physical(tree, effective_parent, c, effective_anchor)
      }
  }
}

///|
fn[Node : Eq, Kind, Prop, Ev] park_live_node(
  tree : LiveTree[Node, Kind, Prop, Ev],
  parent_host : Node,
  live : LiveNode[Node, Kind, Prop, Ev],
) -> Unit {
  blur_if_inside(tree, live)
  unregister_refs_recursive(tree, live)
  park_owners_recursive(live)
  detach_physical(tree, parent_host, live)
}

///|
fn[Node, Kind, Prop : Eq, Ev] apply_single_dyn_patch(
  tree : LiveTree[Node, Kind, Prop, Ev],
  live : LiveNode[Node, Kind, Prop, Ev],
  hnode : Node,
  key : String,
  next_val : Prop?,
) -> Bool {
  if live.disposed {
    return false
  }
  match next_val {
    Some(v) =>
      if live.props.get(key) != Some(v) {
        live.props[key] = v
        if (tree.host.is_controlled_prop)(live.kind, key) {
          live.controlled_wanted[key] = v
          live.controlled_actual[key] = v
        }
        live.syncing = true
        (tree.host.set_prop)(hnode, key, v)
        live.syncing = false
        true
      } else {
        false
      }
    None =>
      if live.props.contains(key) {
        live.props.remove(key)
        live.controlled_wanted.remove(key)
        (tree.host.remove_prop)(hnode, key)
        true
      } else {
        false
      }
  }
}

///|
fn[Node, Kind, Prop : Eq, Ev] drain_pending_patches(
  tree : LiveTree[Node, Kind, Prop, Ev],
) -> Int32 {
  if tree.pending_patches.is_empty() {
    return 0
  }
  let snap = tree.pending_patches.copy()
  tree.pending_patches.clear()
  let mut applied = 0
  for p in snap {
    if apply_single_dyn_patch(tree, p.live, p.hnode, p.key, p.val) {
      applied += 1
    }
  }
  applied
}

///|
fn[Node : Eq, Kind, Prop, Ev] enqueue_dyn_patch(
  tree : LiveTree[Node, Kind, Prop, Ev],
  live : LiveNode[Node, Kind, Prop, Ev],
  hnode : Node,
  key : String,
  val : Prop?,
) -> Unit {
  for i = 0; i < tree.pending_patches.length(); i = i + 1 {
    let existing = tree.pending_patches[i]
    if existing.hnode == hnode && existing.key == key {
      tree.pending_patches[i] = { live, hnode, key, val, }
      return
    }
  }
  tree.pending_patches.push({ live, hnode, key, val, })
}

///|
fn[Node : Eq, Kind, Prop : Eq, Ev] bind_dyn_props(
  tree : LiveTree[Node, Kind, Prop, Ev],
  live : LiveNode[Node, Kind, Prop, Ev],
  dyn_props : ArrayView[(String, () -> Prop?)],
) -> Unit {
  dispose_dyn_owner(live)
  if dyn_props.is_empty() {
    return
  }
  guard live.host_node is Some(hnode) else { return }
  let (owner, _) = tree.graph.root(fn() {
    for pair in dyn_props {
      let key = pair.0
      let compute = pair.1
      ignore(
        tree.graph.render_effect(fn() {
          if live.disposed {
            return
          }
          let next_val = compute()
          if tree.in_commit {
            ignore(apply_single_dyn_patch(tree, live, hnode, key, next_val))
          } else if tree.auto_flush {
            tree.in_commit = true
            (tree.host.begin_commit)()
            ignore(apply_single_dyn_patch(tree, live, hnode, key, next_val))
            (tree.host.end_commit)()
            tree.in_commit = false
          } else {
            enqueue_dyn_patch(tree, live, hnode, key, next_val)
          }
        }),
      )
    }
  })
  live.dyn_owner = Some(owner)
}

///|
fn[Node, Kind, Prop : Eq, Ev] apply_props_diff(
  tree : LiveTree[Node, Kind, Prop, Ev],
  live : LiveNode[Node, Kind, Prop, Ev],
  next_props : ArrayView[(String, Prop)],
  next_dyn_props : ArrayView[(String, () -> Prop?)],
) -> Unit {
  guard live.host_node is Some(hnode) else { return }
  let seen : Map[String, Bool] = Map([])
  for pair in next_dyn_props {
    seen[pair.0] = true
  }
  for pair in next_props {
    let k = pair.0
    let v = pair.1
    seen[k] = true
    let is_ctrl = (tree.host.is_controlled_prop)(live.kind, k)
    if is_ctrl {
      live.controlled_wanted[k] = v
    }
    let needs_write = if is_ctrl {
      live.props.get(k) != Some(v) || live.controlled_actual.get(k) != Some(v)
    } else {
      live.props.get(k) != Some(v)
    }
    if needs_write {
      live.props[k] = v
      if is_ctrl {
        live.controlled_actual[k] = v
      }
      live.syncing = true
      (tree.host.set_prop)(hnode, k, v)
      live.syncing = false
    }
  }
  let to_remove : Array[String] = []
  for k, _ in live.props {
    if !seen.contains(k) {
      to_remove.push(k)
    }
  }
  for k in to_remove {
    live.props.remove(k)
    live.controlled_wanted.remove(k)
    (tree.host.remove_prop)(hnode, k)
  }
}

///|
fn[Node, Kind, Prop, Ev] sync_events(
  tree : LiveTree[Node, Kind, Prop, Ev],
  live : LiveNode[Node, Kind, Prop, Ev],
  next_events : ArrayView[(String, (Ev) -> Unit)],
  force_host : Bool,
) -> Unit {
  live.events.clear()
  let next_names : Array[String] = []
  for pair in next_events {
    live.events[pair.0] = pair.1
    next_names.push(pair.0)
  }
  let names_changed = force_host || next_names != live.event_names
  live.event_names = next_names
  if names_changed {
    match live.host_node {
      Some(hnode) => (tree.host.set_events)(hnode, next_events)
      None => ()
    }
  }
}

///|
fn[Node, Kind, Prop, Ev] insert_node_in_host(
  tree : LiveTree[Node, Kind, Prop, Ev],
  parent_host : Node,
  slot : String?,
  child : Node,
  anchor : Node?,
) -> Unit {
  match slot {
    Some(s) => (tree.host.insert_slot)(parent_host, s, child, anchor)
    None => (tree.host.insert_before)(parent_host, child, anchor)
  }
}

///|
fn[Node : Eq, Kind, Prop : Eq, Ev] mount_node(
  tree : LiveTree[Node, Kind, Prop, Ev],
  parent_host : Node,
  anchor : Node?,
  spec : SpecNode[Node, Kind, Prop, Ev],
) -> LiveNode[Node, Kind, Prop, Ev] {
  let effective_parent = match spec.portal_target {
    Some(pt) => pt
    None => parent_host
  }
  let effective_anchor = match spec.portal_target {
    Some(_) => None
    None => anchor
  }
  let virtual_elided = (tree.host.is_virtual)(
    spec.kind,
    spec.props[:],
    spec.dyn_props[:],
    spec.events[:],
  )
  let host_node : Node? = if virtual_elided {
    None
  } else {
    Some((tree.host.create)(spec.kind))
  }
  let live : LiveNode[Node, Kind, Prop, Ev] = {
    host_node,
    kind: spec.kind,
    key: spec.key,
    ref_name: spec.ref_name,
    keep_alive: spec.keep_alive,
    slot: spec.slot,
    portal_target: spec.portal_target,
    tab_index: spec.tab_index,
    mount_cleanup: None,
    props: Map([]),
    events: Map([]),
    event_names: [],
    children: [],
    kept: Map([]),
    controlled_wanted: Map([]),
    controlled_actual: Map([]),
    syncing: false,
    dyn_owner: None,
    pos_owner: None,
    position: None,
    row_index: 0,
    sibling_count: 1,
    parked: false,
    disposed: false,
  }
  match host_node {
    Some(hnode) => {
      index_host_node(tree, live, hnode)
      register_ref(tree, spec.ref_name, Some(hnode))
      apply_props_diff(tree, live, spec.props[:], spec.dyn_props[:])
      bind_dyn_props(tree, live, spec.dyn_props[:])
      if !spec.events.is_empty() {
        sync_events(tree, live, spec.events[:], true)
      }
      let child_count = spec.children.length()
      for i, child_spec in spec.children {
        let child_live = mount_node(tree, hnode, None, child_spec)
        child_live.row_index = i
        child_live.sibling_count = child_count
        live.children.push(child_live)
      }
      insert_node_in_host(
        tree,
        effective_parent,
        spec.slot,
        hnode,
        effective_anchor,
      )
      match spec.on_mount {
        Some(f) => live.mount_cleanup = Some(f(hnode))
        None => ()
      }
    }
    None => {
      let child_count = spec.children.length()
      for i, child_spec in spec.children {
        let child_live = mount_node(
          tree, effective_parent, effective_anchor, child_spec,
        )
        child_live.row_index = i
        child_live.sibling_count = child_count
        live.children.push(child_live)
      }
    }
  }
  live
}

///|
fn[Node : Eq, Kind, Prop, Ev] unmount_node(
  tree : LiveTree[Node, Kind, Prop, Ev],
  parent_host : Node,
  live : LiveNode[Node, Kind, Prop, Ev],
) -> Unit {
  if live.disposed {
    return
  }
  let effective_parent = match live.portal_target {
    Some(pt) => pt
    None => parent_host
  }
  blur_if_inside(tree, live)
  unregister_ref(tree, live.ref_name, live.host_node)
  live.disposed = true
  run_mount_cleanup(live)
  dispose_dyn_owner(live)
  dispose_pos_owner(live)
  for _, k in live.kept {
    destroy_parked_subtree(tree, k)
  }
  live.kept.clear()
  match live.host_node {
    Some(hnode) => {
      unindex_host_node(tree, hnode)
      for c in live.children {
        unmount_node(tree, hnode, c)
      }
      live.children.clear()
      (tree.host.remove)(effective_parent, hnode)
      (tree.host.destroy)(hnode)
    }
    None => {
      for c in live.children {
        unmount_node(tree, effective_parent, c)
      }
      live.children.clear()
    }
  }
}

///|
fn[Node, Kind, Prop, Ev] move_live_before(
  tree : LiveTree[Node, Kind, Prop, Ev],
  parent_host : Node,
  live : LiveNode[Node, Kind, Prop, Ev],
  anchor : Node?,
) -> Unit {
  if live.portal_target is Some(_) {
    return
  }
  match live.host_node {
    Some(hnode) =>
      insert_node_in_host(tree, parent_host, live.slot, hnode, anchor)
    None =>
      for c in live.children {
        move_live_before(tree, parent_host, c, anchor)
      }
  }
}

///|
/// Reparent existing live children from `old_parent` into `new_parent` before `anchor`
/// without destroying any child host nodes (preserving native state and focus).
fn[Node, Kind, Prop, Ev] reparent_live_children(
  tree : LiveTree[Node, Kind, Prop, Ev],
  old_parent : Node,
  new_parent : Node,
  children : Array[LiveNode[Node, Kind, Prop, Ev]],
  anchor : Node?,
) -> Unit {
  for c in children {
    if c.portal_target is Some(_) {
      continue
    }
    match c.host_node {
      Some(hnode) => {
        (tree.host.remove)(old_parent, hnode)
        insert_node_in_host(tree, new_parent, c.slot, hnode, anchor)
      }
      None =>
        reparent_live_children(tree, old_parent, new_parent, c.children, anchor)
    }
  }
}

///|
fn[Node : Eq, Kind : Eq, Prop : Eq, Ev] patch_node(
  tree : LiveTree[Node, Kind, Prop, Ev],
  parent_host : Node,
  anchor : Node?,
  old : LiveNode[Node, Kind, Prop, Ev],
  next : SpecNode[Node, Kind, Prop, Ev],
) -> LiveNode[Node, Kind, Prop, Ev] {
  old.keep_alive = next.keep_alive
  old.tab_index = next.tab_index
  if old.kind != next.kind ||
    old.slot != next.slot ||
    old.portal_target != next.portal_target {
    let eff_anchor = match first_host_node(old) {
      Some(n) if old.portal_target is None => Some(n)
      _ => anchor
    }
    let mounted = mount_node(tree, parent_host, eff_anchor, next)
    unmount_node(tree, parent_host, old)
    return mounted
  }

  let effective_parent = match old.portal_target {
    Some(pt) => pt
    None => parent_host
  }
  let effective_anchor = match old.portal_target {
    Some(_) => None
    None => anchor
  }
  let next_virtual = (tree.host.is_virtual)(
    next.kind,
    next.props[:],
    next.dyn_props[:],
    next.events[:],
  )
  let old_virtual = old.host_node is None

  if old_virtual && !next_virtual {
    // In-place materialization: create host node and reparent existing children without destroying them!
    let hnode = (tree.host.create)(next.kind)
    let insert_anchor = match first_host_node(old) {
      Some(n) => Some(n)
      None => effective_anchor
    }
    old.host_node = Some(hnode)
    index_host_node(tree, old, hnode)
    old.ref_name = next.ref_name
    register_ref(tree, old.ref_name, Some(hnode))
    apply_props_diff(tree, old, next.props[:], next.dyn_props[:])
    bind_dyn_props(tree, old, next.dyn_props[:])
    sync_events(tree, old, next.events[:], true)
    insert_node_in_host(tree, effective_parent, old.slot, hnode, insert_anchor)
    reparent_live_children(tree, effective_parent, hnode, old.children, None)
    match next.on_mount {
      Some(f) => old.mount_cleanup = Some(f(hnode))
      None => ()
    }
    reconcile_children(tree, hnode, None, old, next.children[:])
    return old
  }

  if !old_virtual && next_virtual {
    // In-place elision: reparent existing children out to `effective_parent`, then destroy the wrapper node!
    let hnode = old.host_node.unwrap()
    unregister_ref(tree, old.ref_name, Some(hnode))
    old.ref_name = next.ref_name
    reparent_live_children(
      tree,
      hnode,
      effective_parent,
      old.children,
      Some(hnode),
    )
    // Only blur if the wrapper itself held focus (children remain mounted!).
    if tree.focused == Some(hnode) {
      (tree.host.blur)(hnode)
      tree.focused = None
    }
    run_mount_cleanup(old)
    dispose_dyn_owner(old)
    old.props.clear()
    old.events.clear()
    old.event_names = []
    old.controlled_wanted.clear()
    old.controlled_actual.clear()
    unindex_host_node(tree, hnode)
    (tree.host.remove)(effective_parent, hnode)
    (tree.host.destroy)(hnode)
    old.host_node = None
    reconcile_children(
      tree,
      effective_parent,
      effective_anchor,
      old,
      next.children[:],
    )
    return old
  }

  match old.host_node {
    Some(hnode) => {
      if old.ref_name != next.ref_name {
        unregister_ref(tree, old.ref_name, Some(hnode))
        old.ref_name = next.ref_name
        register_ref(tree, old.ref_name, Some(hnode))
      }
      apply_props_diff(tree, old, next.props[:], next.dyn_props[:])
      bind_dyn_props(tree, old, next.dyn_props[:])
      sync_events(tree, old, next.events[:], false)
      reconcile_children(tree, hnode, None, old, next.children[:])
    }
    None => {
      old.ref_name = next.ref_name
      reconcile_children(
        tree,
        effective_parent,
        effective_anchor,
        old,
        next.children[:],
      )
    }
  }
  old
}

///|
fn[Node : Eq, Kind : Eq, Prop : Eq, Ev] reconcile_children(
  tree : LiveTree[Node, Kind, Prop, Ev],
  parent_host : Node,
  tail_anchor : Node?,
  parent_live : LiveNode[Node, Kind, Prop, Ev],
  next_specs : ArrayView[SpecNode[Node, Kind, Prop, Ev]],
) -> Unit {
  let old_children = parent_live.children
  let old_len = old_children.length()
  let next_len = next_specs.length()
  if next_len == 0 {
    for old_c in old_children {
      match old_c.key {
        Some(k) if old_c.keep_alive => {
          park_live_node(tree, parent_host, old_c)
          parent_live.kept[k] = old_c
        }
        _ => unmount_node(tree, parent_host, old_c)
      }
    }
    old_children.clear()
    return
  }

  // Index old keyed children and match against `next_specs`.
  let keyed_old : Map[String, Int32] = Map([])
  for i, c in old_children {
    match c.key {
      Some(k) => keyed_old[k] = i
      None => ()
    }
  }
  let used_old = Array::make(old_len, false)
  let matched_old_idx : Array[Int32] = Array::make(next_len, -1)
  let revived_kept : Array[LiveNode[Node, Kind, Prop, Ev]?] = Array::make(
    next_len,
    None,
  )
  let mut unkeyed_cursor = 0

  for j = 0; j < next_len; j = j + 1 {
    let spec = next_specs[j]
    match spec.key {
      Some(k) =>
        match keyed_old.get(k) {
          Some(oi) if !used_old[oi] => {
            used_old[oi] = true
            matched_old_idx[j] = oi
          }
          _ =>
            match parent_live.kept.get(k) {
              Some(parked) => {
                parent_live.kept.remove(k)
                revived_kept[j] = Some(parked)
              }
              None => ()
            }
        }
      None => {
        while unkeyed_cursor < old_len &&
              (
                used_old[unkeyed_cursor] ||
                old_children[unkeyed_cursor].key is Some(_)
              ) {
          unkeyed_cursor += 1
        }
        if unkeyed_cursor < old_len {
          used_old[unkeyed_cursor] = true
          matched_old_idx[j] = unkeyed_cursor
          unkeyed_cursor += 1
        }
      }
    }
  }

  // Park or unmount all removed old children first.
  for i = 0; i < old_len; i = i + 1 {
    if !used_old[i] {
      let old_c = old_children[i]
      match old_c.key {
        Some(k) if old_c.keep_alive => {
          park_live_node(tree, parent_host, old_c)
          parent_live.kept[k] = old_c
        }
        _ => unmount_node(tree, parent_host, old_c)
      }
    }
  }

  // Compute LIS over surviving old indices to minimize host `insert_before` moves.
  let surviving_old : Array[Int32] = []
  let surviving_new_pos : Array[Int32] = []
  for j = 0; j < next_len; j = j + 1 {
    let oi = matched_old_idx[j]
    if oi >= 0 {
      surviving_old.push(oi)
      surviving_new_pos.push(j)
    }
  }
  let keep_in_place = Array::make(next_len, false)
  if !surviving_old.is_empty() {
    let lis_flags = @Reactive.longest_increasing_subsequence(surviving_old)
    for k = 0; k < lis_flags.length(); k = k + 1 {
      if lis_flags[k] {
        keep_in_place[surviving_new_pos[k]] = true
      }
    }
  }

  // Walk right-to-left so `cur_anchor` is always the already-settled next materialized sibling.
  let next_live : Array[LiveNode[Node, Kind, Prop, Ev]?] = Array::make(
    next_len,
    None,
  )
  let mut cur_anchor = tail_anchor
  for j = next_len - 1; j >= 0; j = j - 1 {
    let spec = next_specs[j]
    let oi = matched_old_idx[j]
    let settled = if oi >= 0 {
      let patched = patch_node(
        tree,
        parent_host,
        cur_anchor,
        old_children[oi],
        spec,
      )
      if !keep_in_place[j] {
        move_live_before(tree, parent_host, patched, cur_anchor)
      }
      patched
    } else {
      match revived_kept[j] {
        Some(parked) => {
          attach_physical(tree, parent_host, parked, cur_anchor)
          register_refs_recursive(tree, parked)
          unpark_owners_recursive(parked)
          patch_node(tree, parent_host, cur_anchor, parked, spec)
        }
        None => mount_node(tree, parent_host, cur_anchor, spec)
      }
    }
    next_live[j] = Some(settled)
    if settled.portal_target is None {
      match first_host_node(settled) {
        Some(n) => cur_anchor = Some(n)
        None => ()
      }
    }
  }

  old_children.clear()
  for item in next_live {
    match item {
      Some(n) => old_children.push(n)
      None => ()
    }
  }
  let mut any_pos = false
  for i, child in old_children {
    child.row_index = i
    child.sibling_count = next_len
    if child.position is Some(_) {
      any_pos = true
    }
  }
  if any_pos {
    tree.graph.batch(fn() {
      for i, child in old_children {
        match child.position {
          Some(pos) => {
            ignore(pos.index_sig.set(i))
            ignore(pos.count_sig.set(next_len))
          }
          None => ()
        }
      }
    })
  }
}
