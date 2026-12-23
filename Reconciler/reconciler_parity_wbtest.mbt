///|
/// Whitebox parity tests. The first part is the unoptimized reference oracle
/// (prefixed `ref_` / `Ref`, derived from `Reconciler/reconciler.mbt` at 0.1.3
/// with the `B-P0-03` virtual-guard and `B-P0-04` elision `will_unmount` fixes)
/// to verify op-for-op parity of all fast-path optimizations.

///|
priv struct RefLiveNode[Node, Kind, Prop, Ev] {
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
  children : Array[RefLiveNode[Node, Kind, Prop, Ev]]
  kept : Map[String, RefLiveNode[Node, Kind, Prop, Ev]]
  controlled_wanted : Map[String, Prop]
  controlled_actual : Map[String, Prop]
  mut syncing : Bool
  mut dyn_owner : @Reactive.Owner?
  mut pos_owner : @Reactive.Owner?
  mut position : RowPosition?
  mut row_index : Int32
  mut sibling_count : Int32
  mut pending_patch_idx : Map[String, Int32]?
  mut last_spec : SpecNode[Node, Kind, Prop, Ev]?
  mut parked : Bool
  mut disposed : Bool
}

///|
priv struct RefPendingPatch[Node, Kind, Prop, Ev] {
  live : RefLiveNode[Node, Kind, Prop, Ev]
  hnode : Node
  key : String
  val : Prop?
}

///|
/// Retained mirror tree reconciling `SpecNode` snapshots onto any `ReconcilerHost`.
priv struct RefLiveTree[Node, Kind, Prop, Ev] {
  root_container : Node
  host : ReconcilerHost[Node, Kind, Prop, Ev]
  graph : @Reactive.Graph
  auto_flush : Bool
  mut in_commit : Bool
  pending_patches : Array[RefPendingPatch[Node, Kind, Prop, Ev]]
  refs : Map[String, Node]
  live_by_id : Map[Int32, RefLiveNode[Node, Kind, Prop, Ev]]
  mut root_live : RefLiveNode[Node, Kind, Prop, Ev]?
  mut focused : Node?
  mut disposed : Bool
}

///|
/// Mount a new `RefLiveTree` into `root_container` with the initial `spec`.
/// Set `auto_flush=false` to coalesce reactive `dyn_props` updates into `flush_patches()` per display frame.
fn[Node : Eq, Kind, Prop : Eq, Ev] RefLiveTree::mount(
  root_container : Node,
  host : ReconcilerHost[Node, Kind, Prop, Ev],
  spec : SpecNode[Node, Kind, Prop, Ev],
  graph? : @Reactive.Graph,
  auto_flush~ : Bool = true,
) -> RefLiveTree[Node, Kind, Prop, Ev] {
  let g = graph.unwrap_or(@Reactive.Graph::default_graph())
  let tree : RefLiveTree[Node, Kind, Prop, Ev] = {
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
  defer {
    tree.in_commit = false
  }
  (tree.host.begin_commit)()
  defer (tree.host.end_commit)()
  let live = ref_mount_node(tree, root_container, None, spec, 0, 1)
  tree.root_live = Some(live)
  tree
}

///|
/// Reconcile `spec` against the currently mounted tree inside a single `begin_commit`..`end_commit` batch.
fn[Node : Eq, Kind : Eq, Prop : Eq, Ev] RefLiveTree::reconcile(
  self : RefLiveTree[Node, Kind, Prop, Ev],
  spec : SpecNode[Node, Kind, Prop, Ev],
) -> Unit {
  if self.disposed {
    return
  }
  let outer_commit = self.in_commit
  if !outer_commit {
    self.in_commit = true
  }
  defer (if !outer_commit { self.in_commit = false })
  if !outer_commit {
    (self.host.begin_commit)()
  }
  defer (if !outer_commit { (self.host.end_commit)() })
  ignore(ref_drain_pending_patches(self))
  match self.root_live {
    Some(old) => {
      let (next, _) = ref_patch_node(
        self,
        self.root_container,
        None,
        old,
        spec,
        true,
        0,
        1,
      )
      self.root_live = Some(next)
    }
    None => {
      let live = ref_mount_node(self, self.root_container, None, spec, 0, 1)
      self.root_live = Some(live)
    }
  }
}

///|
/// Return `true` when queued reactive `dyn_props` patches are waiting for `flush_patches()`.
fn[Node, Kind, Prop, Ev] RefLiveTree::has_pending_patches(
  self : RefLiveTree[Node, Kind, Prop, Ev],
) -> Bool {
  !self.pending_patches.is_empty()
}

///|
/// Flush all coalesced reactive `dyn_props` patches inside a single `begin_commit`..`end_commit` batch.
/// Returns the number of host prop writes/removals applied.
fn[Node, Kind, Prop : Eq, Ev] RefLiveTree::flush_patches(
  self : RefLiveTree[Node, Kind, Prop, Ev],
) -> Int32 {
  if self.disposed || self.pending_patches.is_empty() {
    return 0
  }
  let outer_commit = self.in_commit
  if !outer_commit {
    self.in_commit = true
  }
  defer (if !outer_commit { self.in_commit = false })
  if !outer_commit {
    (self.host.begin_commit)()
  }
  defer (if !outer_commit { (self.host.end_commit)() })
  ref_drain_pending_patches(self)
}

///|
/// Dispatch a host event through the stable per-node event table without requiring host re-binding.
/// Returns `true` if a handler was found and invoked.
fn[Node : Eq, Kind, Prop, Ev] RefLiveTree::dispatch_event(
  self : RefLiveTree[Node, Kind, Prop, Ev],
  node : Node,
  event_name : String,
  payload : Ev,
) -> Bool {
  guard ref_lookup_live_by_host(self, node) is Some(live) else { return false }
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
fn[Node, Kind, Prop, Ev] RefLiveTree::evict_kept(
  self : RefLiveTree[Node, Kind, Prop, Ev],
  key : String,
) -> Int32 {
  guard self.root_live is Some(root) else { return 0 }
  ref_evict_kept_recursive(self, root, key)
}

///|
/// Count total currently parked `keep_alive` subtrees across the tree.
fn[Node, Kind, Prop, Ev] RefLiveTree::kept_count(
  self : RefLiveTree[Node, Kind, Prop, Ev],
) -> Int32 {
  match self.root_live {
    Some(root) => ref_count_kept_recursive(root)
    None => 0
  }
}

///|
/// Look up the currently mounted, materialized host `Node` bound to `ref_name`.
/// Returns `None` if the node is unmounted, parked (`keep_alive`), or elided (`virtual`).
fn[Node, Kind, Prop, Ev] RefLiveTree::node_by_ref(
  self : RefLiveTree[Node, Kind, Prop, Ev],
  name : String,
) -> Node? {
  self.refs.get(name)
}

///|
/// Return (lazily creating) the reactive `RowPosition` (`index`, `count` signals) for `node`.
/// Position signals are updated in a single `Graph::batch` whenever sibling lists reconcile.
fn[Node : Eq, Kind, Prop, Ev] RefLiveTree::row_position(
  self : RefLiveTree[Node, Kind, Prop, Ev],
  node : Node,
) -> RowPosition? {
  guard ref_lookup_live_by_host(self, node) is Some(live) else { return None }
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
      if live.parked {
        owner.park()
      }
      live.pos_owner = Some(owner)
      live.position = Some(pos)
      Some(pos)
    }
  }
}

///|
/// Return a structural and reactive diagnostics snapshot (`TreeStats`) of the mounted tree.
fn[Node, Kind, Prop, Ev] RefLiveTree::stats(
  self : RefLiveTree[Node, Kind, Prop, Ev],
) -> TreeStats {
  let mut total = 0
  let mut mat = 0
  let mut virt = 0
  let mut dyn_o = 0
  let mut pos_o = 0
  fn walk(live : RefLiveNode[Node, Kind, Prop, Ev]) {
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
fn[Node, Kind, Prop, Ev] RefLiveTree::focus_order(
  self : RefLiveTree[Node, Kind, Prop, Ev],
) -> Array[Node] {
  let positive : Array[(Int32, Int32, Node)] = []
  let natural : Array[Node] = []
  let seq = Ref(0)
  fn walk(live : RefLiveNode[Node, Kind, Prop, Ev]) {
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
fn[Node, Kind, Prop, Ev] RefLiveTree::set_focused(
  self : RefLiveTree[Node, Kind, Prop, Ev],
  node : Node?,
) -> Unit {
  self.focused = node
}

///|
/// Read the currently tracked focused host `Node`, if any.
fn[Node, Kind, Prop, Ev] RefLiveTree::focused(
  self : RefLiveTree[Node, Kind, Prop, Ev],
) -> Node? {
  self.focused
}

///|
/// Return the root materialized host `Node` (or `None` if the root itself is elided or disposed).
fn[Node, Kind, Prop, Ev] RefLiveTree::root_node(
  self : RefLiveTree[Node, Kind, Prop, Ev],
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
fn[Node : Eq, Kind, Prop : Eq, Ev] RefLiveTree::notify_controlled_change(
  self : RefLiveTree[Node, Kind, Prop, Ev],
  node : Node,
  prop_key : String,
  actual_val : Prop,
  on_event : () -> Unit,
) -> Unit {
  guard ref_lookup_live_by_host(self, node) is Some(live) else {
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
        }
        defer (if !outer_commit { self.in_commit = false })
        if !outer_commit {
          (self.host.begin_commit)()
        }
        defer (if !outer_commit { (self.host.end_commit)() })
        live.syncing = true
        defer {
          live.syncing = false
        }
        (self.host.set_prop)(node, prop_key, wanted)
        live.controlled_actual[prop_key] = wanted
        live.props[prop_key] = wanted
      }
    None => ()
  }
}

///|
/// Unmount the entire tree (including all parked `keep_alive` subtrees),
/// auto-blurring any focused descendant and disposing all `@Reactive.Owner`s.
fn[Node : Eq, Kind, Prop, Ev] RefLiveTree::dispose(
  self : RefLiveTree[Node, Kind, Prop, Ev],
) -> Unit {
  if self.disposed {
    return
  }
  self.disposed = true
  for p in self.pending_patches {
    match p.live.pending_patch_idx {
      Some(m) => m.clear()
      None => ()
    }
  }
  self.pending_patches.clear()
  let outer_commit = self.in_commit
  if !outer_commit {
    self.in_commit = true
  }
  defer {
    self.live_by_id.clear()
    if !outer_commit {
      self.in_commit = false
    }
  }
  if !outer_commit {
    (self.host.begin_commit)()
  }
  defer (if !outer_commit { (self.host.end_commit)() })
  match self.root_live {
    Some(live) => {
      self.root_live = None
      ref_unmount_node(self, self.root_container, live)
    }
    None => ()
  }
}

///|
fn[Node, Kind, Prop, Ev] ref_index_host_node(
  tree : RefLiveTree[Node, Kind, Prop, Ev],
  live : RefLiveNode[Node, Kind, Prop, Ev],
  hnode : Node,
) -> Unit {
  match tree.host.node_id {
    Some(id_fn) => tree.live_by_id[id_fn(hnode)] = live
    None => ()
  }
}

///|
fn[Node, Kind, Prop, Ev] ref_unindex_host_node(
  tree : RefLiveTree[Node, Kind, Prop, Ev],
  hnode : Node,
) -> Unit {
  match tree.host.node_id {
    Some(id_fn) => tree.live_by_id.remove(id_fn(hnode))
    None => ()
  }
}

///|
fn[Node : Eq, Kind, Prop, Ev] ref_lookup_live_by_host(
  tree : RefLiveTree[Node, Kind, Prop, Ev],
  target : Node,
) -> RefLiveNode[Node, Kind, Prop, Ev]? {
  match tree.host.node_id {
    Some(id_fn) =>
      match tree.live_by_id.get(id_fn(target)) {
        Some(live) if !live.disposed && live.host_node == Some(target) =>
          Some(live)
        _ => None
      }
    None =>
      match tree.root_live {
        Some(root) => ref_find_live_by_host(root, target)
        None => None
      }
  }
}

///|
fn[Node : Eq, Kind, Prop, Ev] ref_find_live_by_host(
  live : RefLiveNode[Node, Kind, Prop, Ev],
  target : Node,
) -> RefLiveNode[Node, Kind, Prop, Ev]? {
  if live.host_node == Some(target) {
    return Some(live)
  }
  for c in live.children {
    match ref_find_live_by_host(c, target) {
      Some(found) => return Some(found)
      None => ()
    }
  }
  None
}

///|
fn[Node, Kind, Prop, Ev] ref_first_host_node(
  live : RefLiveNode[Node, Kind, Prop, Ev],
) -> Node? {
  if live.portal_target is Some(_) {
    return None
  }
  match live.host_node {
    Some(n) => Some(n)
    None => {
      for c in live.children {
        match ref_first_host_node(c) {
          Some(n) => return Some(n)
          None => ()
        }
      }
      None
    }
  }
}

///|
fn[Node : Eq, Kind, Prop, Ev] ref_blur_if_inside(
  tree : RefLiveTree[Node, Kind, Prop, Ev],
  live : RefLiveNode[Node, Kind, Prop, Ev],
) -> Unit {
  match tree.focused {
    Some(f) =>
      if ref_find_live_by_host(live, f) is Some(_) {
        (tree.host.blur)(f)
        tree.focused = None
      }
    None => ()
  }
}

///|
fn[Node, Kind, Prop, Ev] ref_dispose_dyn_owner(
  live : RefLiveNode[Node, Kind, Prop, Ev],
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
fn[Node, Kind, Prop, Ev] ref_dispose_pos_owner(
  live : RefLiveNode[Node, Kind, Prop, Ev],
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
fn[Node, Kind, Prop, Ev] ref_register_ref(
  tree : RefLiveTree[Node, Kind, Prop, Ev],
  name : String?,
  node : Node?,
) -> Unit {
  match (name, node) {
    (Some(r), Some(n)) => tree.refs[r] = n
    _ => ()
  }
}

///|
fn[Node : Eq, Kind, Prop, Ev] ref_unregister_ref(
  tree : RefLiveTree[Node, Kind, Prop, Ev],
  name : String?,
  node : Node?,
) -> Unit {
  match (name, node) {
    (Some(r), Some(n)) => if tree.refs.get(r) == Some(n) { tree.refs.remove(r) }
    _ => ()
  }
}

///|
fn[Node, Kind, Prop, Ev] ref_register_refs_recursive(
  tree : RefLiveTree[Node, Kind, Prop, Ev],
  live : RefLiveNode[Node, Kind, Prop, Ev],
) -> Unit {
  ref_register_ref(tree, live.ref_name, live.host_node)
  for c in live.children {
    ref_register_refs_recursive(tree, c)
  }
}

///|
fn[Node : Eq, Kind, Prop, Ev] ref_unregister_refs_recursive(
  tree : RefLiveTree[Node, Kind, Prop, Ev],
  live : RefLiveNode[Node, Kind, Prop, Ev],
) -> Unit {
  ref_unregister_ref(tree, live.ref_name, live.host_node)
  for c in live.children {
    ref_unregister_refs_recursive(tree, c)
  }
}

///|
fn[Node, Kind, Prop, Ev] ref_park_owners_recursive(
  live : RefLiveNode[Node, Kind, Prop, Ev],
) -> Unit {
  live.parked = true
  match live.dyn_owner {
    Some(owner) => owner.park()
    None => ()
  }
  match live.pos_owner {
    Some(owner) => owner.park()
    None => ()
  }
  for c in live.children {
    ref_park_owners_recursive(c)
  }
  for _, k in live.kept {
    ref_park_owners_recursive(k)
  }
}

///|
fn[Node, Kind, Prop, Ev] ref_unpark_owners_recursive(
  live : RefLiveNode[Node, Kind, Prop, Ev],
) -> Unit {
  live.parked = false
  match live.pos_owner {
    Some(owner) => owner.unpark()
    None => ()
  }
  for c in live.children {
    ref_unpark_owners_recursive(c)
  }
}

///|
fn[Node, Kind, Prop, Ev] ref_resume_dyn_owners_recursive(
  live : RefLiveNode[Node, Kind, Prop, Ev],
) -> Unit {
  match live.dyn_owner {
    Some(owner) => owner.unpark()
    None => ()
  }
  for c in live.children {
    ref_resume_dyn_owners_recursive(c)
  }
}

///|
fn[Node, Kind, Prop, Ev] ref_count_kept_recursive(
  live : RefLiveNode[Node, Kind, Prop, Ev],
) -> Int32 {
  let mut total = live.kept.length()
  for c in live.children {
    total += ref_count_kept_recursive(c)
  }
  for _, k in live.kept {
    total += ref_count_kept_recursive(k)
  }
  total
}

///|
fn[Node, Kind, Prop, Ev] ref_evict_kept_recursive(
  tree : RefLiveTree[Node, Kind, Prop, Ev],
  live : RefLiveNode[Node, Kind, Prop, Ev],
  key : String,
) -> Int32 {
  let mut count = 0
  match live.kept.get(key) {
    Some(parked) => {
      live.kept.remove(key)
      ref_destroy_parked_subtree(tree, parked)
      count += 1
    }
    None => ()
  }
  for c in live.children {
    count += ref_evict_kept_recursive(tree, c, key)
  }
  let parked : Array[RefLiveNode[Node, Kind, Prop, Ev]] = []
  for _, k in live.kept {
    parked.push(k)
  }
  for k in parked {
    count += ref_evict_kept_recursive(tree, k, key)
  }
  count
}

///|
fn[Node, Kind, Prop, Ev] ref_run_mount_cleanup(
  live : RefLiveNode[Node, Kind, Prop, Ev],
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
fn[Node, Kind, Prop, Ev] ref_destroy_parked_subtree(
  tree : RefLiveTree[Node, Kind, Prop, Ev],
  live : RefLiveNode[Node, Kind, Prop, Ev],
) -> Unit {
  if live.disposed {
    return
  }
  live.disposed = true
  live.last_spec = None
  match live.pending_patch_idx {
    Some(m) => m.clear()
    None => ()
  }
  ref_run_mount_cleanup(live)
  ref_dispose_dyn_owner(live)
  ref_dispose_pos_owner(live)
  for _, k in live.kept {
    ref_destroy_parked_subtree(tree, k)
  }
  live.kept.clear()
  for c in live.children {
    ref_destroy_parked_subtree(tree, c)
  }
  live.children.clear()
  match live.host_node {
    Some(hnode) => {
      ref_unindex_host_node(tree, hnode)
      (tree.host.destroy)(hnode)
    }
    None => ()
  }
}

///|
fn[Node, Kind, Prop, Ev] ref_detach_nested_portals(
  tree : RefLiveTree[Node, Kind, Prop, Ev],
  live : RefLiveNode[Node, Kind, Prop, Ev],
) -> Unit {
  for c in live.children {
    match c.portal_target {
      Some(pt) => ref_detach_physical(tree, pt, c)
      None => ref_detach_nested_portals(tree, c)
    }
  }
}

///|
fn[Node, Kind, Prop, Ev] ref_attach_nested_portals(
  tree : RefLiveTree[Node, Kind, Prop, Ev],
  live : RefLiveNode[Node, Kind, Prop, Ev],
) -> Unit {
  for c in live.children {
    match c.portal_target {
      Some(pt) => ref_attach_physical(tree, pt, c, None)
      None => ref_attach_nested_portals(tree, c)
    }
  }
}

///|
fn[Node, Kind, Prop, Ev] ref_detach_physical(
  tree : RefLiveTree[Node, Kind, Prop, Ev],
  parent_host : Node,
  live : RefLiveNode[Node, Kind, Prop, Ev],
) -> Unit {
  let effective_parent = match live.portal_target {
    Some(pt) => pt
    None => parent_host
  }
  match live.host_node {
    Some(hnode) => {
      ref_detach_nested_portals(tree, live)
      (tree.host.remove)(effective_parent, hnode)
    }
    None =>
      for c in live.children {
        ref_detach_physical(tree, effective_parent, c)
      }
  }
}

///|
fn[Node, Kind, Prop, Ev] ref_attach_physical(
  tree : RefLiveTree[Node, Kind, Prop, Ev],
  parent_host : Node,
  live : RefLiveNode[Node, Kind, Prop, Ev],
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
      ref_insert_node_in_host(
        tree,
        effective_parent,
        live.slot,
        hnode,
        effective_anchor,
      )
      ref_attach_nested_portals(tree, live)
    }
    None =>
      for c in live.children {
        ref_attach_physical(tree, effective_parent, c, effective_anchor)
      }
  }
}

///|
fn[Node : Eq, Kind, Prop, Ev] ref_park_live_node(
  tree : RefLiveTree[Node, Kind, Prop, Ev],
  parent_host : Node,
  live : RefLiveNode[Node, Kind, Prop, Ev],
) -> Unit {
  ref_blur_if_inside(tree, live)
  ref_unregister_refs_recursive(tree, live)
  ref_park_owners_recursive(live)
  ref_detach_physical(tree, parent_host, live)
}

///|
fn[Node : Eq, Kind, Prop, Ev] ref_park_into_kept(
  tree : RefLiveTree[Node, Kind, Prop, Ev],
  parent_host : Node,
  parent_live : RefLiveNode[Node, Kind, Prop, Ev],
  k : String,
  old_c : RefLiveNode[Node, Kind, Prop, Ev],
) -> Unit {
  match parent_live.kept.get(k) {
    Some(prev) => {
      parent_live.kept.remove(k)
      ref_destroy_parked_subtree(tree, prev)
    }
    None => ()
  }
  ref_park_live_node(tree, parent_host, old_c)
  parent_live.kept[k] = old_c
}

///|
fn[Node, Kind, Prop : Eq, Ev] ref_apply_single_dyn_patch(
  tree : RefLiveTree[Node, Kind, Prop, Ev],
  live : RefLiveNode[Node, Kind, Prop, Ev],
  hnode : Node,
  key : String,
  next_val : Prop?,
) -> Bool {
  if live.disposed || live.parked {
    return false
  }
  match next_val {
    Some(v) => {
      let is_ctrl = (tree.host.is_controlled_prop)(live.kind, key)
      if is_ctrl {
        live.controlled_wanted[key] = v
      }
      let needs_write = if is_ctrl {
        live.props.get(key) != Some(v) ||
        live.controlled_actual.get(key) != Some(v)
      } else {
        live.props.get(key) != Some(v)
      }
      if needs_write {
        live.props[key] = v
        if is_ctrl {
          live.controlled_actual[key] = v
        }
        live.syncing = true
        defer {
          live.syncing = false
        }
        (tree.host.set_prop)(hnode, key, v)
        true
      } else {
        false
      }
    }
    None =>
      if live.props.contains(key) {
        live.props.remove(key)
        live.controlled_wanted.remove(key)
        live.controlled_actual.remove(key)
        (tree.host.remove_prop)(hnode, key)
        true
      } else {
        live.controlled_wanted.remove(key)
        live.controlled_actual.remove(key)
        false
      }
  }
}

///|
fn[Node, Kind, Prop : Eq, Ev] ref_drain_pending_patches(
  tree : RefLiveTree[Node, Kind, Prop, Ev],
) -> Int32 {
  if tree.pending_patches.is_empty() {
    return 0
  }
  let snap = tree.pending_patches.copy()
  tree.pending_patches.clear()
  for p in snap {
    match p.live.pending_patch_idx {
      Some(m) => m.clear()
      None => ()
    }
  }
  let mut applied = 0
  for p in snap {
    if ref_apply_single_dyn_patch(tree, p.live, p.hnode, p.key, p.val) {
      applied += 1
    }
  }
  applied
}

///|
fn[Node, Kind, Prop, Ev] ref_enqueue_dyn_patch(
  tree : RefLiveTree[Node, Kind, Prop, Ev],
  live : RefLiveNode[Node, Kind, Prop, Ev],
  hnode : Node,
  key : String,
  val : Prop?,
) -> Unit {
  let idx_map = match live.pending_patch_idx {
    Some(m) => m
    None => {
      let m : Map[String, Int32] = Map([])
      live.pending_patch_idx = Some(m)
      m
    }
  }
  match idx_map.get(key) {
    Some(idx) => tree.pending_patches[idx] = { live, hnode, key, val, }
    None => {
      let idx = tree.pending_patches.length()
      idx_map[key] = idx
      tree.pending_patches.push({ live, hnode, key, val, })
    }
  }
}

///|
fn[Node, Kind, Prop : Eq, Ev] ref_bind_dyn_props(
  tree : RefLiveTree[Node, Kind, Prop, Ev],
  live : RefLiveNode[Node, Kind, Prop, Ev],
  dyn_props : ArrayView[(String, () -> Prop?)],
) -> Unit {
  ref_dispose_dyn_owner(live)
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
          if live.disposed || live.parked {
            return
          }
          let next_val = compute()
          if tree.in_commit {
            ignore(ref_apply_single_dyn_patch(tree, live, hnode, key, next_val))
          } else if tree.auto_flush {
            tree.in_commit = true
            defer {
              tree.in_commit = false
            }
            (tree.host.begin_commit)()
            defer (tree.host.end_commit)()
            ignore(ref_apply_single_dyn_patch(tree, live, hnode, key, next_val))
          } else {
            ref_enqueue_dyn_patch(tree, live, hnode, key, next_val)
          }
        }),
      )
    }
  })
  live.dyn_owner = Some(owner)
}

///|
fn[Node, Kind, Prop : Eq, Ev] ref_apply_props_diff(
  tree : RefLiveTree[Node, Kind, Prop, Ev],
  live : RefLiveNode[Node, Kind, Prop, Ev],
  next_props : ArrayView[(String, Prop)],
  next_dyn_props : ArrayView[(String, () -> Prop?)],
) -> Unit {
  guard live.host_node is Some(hnode) else { return }
  let had_props = !live.props.is_empty()
  for pair in next_props {
    let k = pair.0
    let v = pair.1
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
      defer {
        live.syncing = false
      }
      (tree.host.set_prop)(hnode, k, v)
    }
  }
  if !had_props {
    return
  }
  let mut to_remove : Array[String]? = None
  if next_props.length() + next_dyn_props.length() <= 8 {
    for k, _ in live.props {
      let mut found = false
      for pair in next_props {
        if pair.0 == k {
          found = true
          break
        }
      }
      if !found {
        for pair in next_dyn_props {
          if pair.0 == k {
            found = true
            break
          }
        }
      }
      if !found {
        match to_remove {
          Some(arr) => arr.push(k)
          None => to_remove = Some([k])
        }
      }
    }
  } else {
    let seen : Map[String, Bool] = Map([])
    for pair in next_dyn_props {
      seen[pair.0] = true
    }
    for pair in next_props {
      seen[pair.0] = true
    }
    for k, _ in live.props {
      if !seen.contains(k) {
        match to_remove {
          Some(arr) => arr.push(k)
          None => to_remove = Some([k])
        }
      }
    }
  }
  match to_remove {
    Some(keys) =>
      for k in keys {
        live.props.remove(k)
        live.controlled_wanted.remove(k)
        live.controlled_actual.remove(k)
        (tree.host.remove_prop)(hnode, k)
      }
    None => ()
  }
}

///|
fn[Node, Kind, Prop, Ev] ref_sync_events(
  tree : RefLiveTree[Node, Kind, Prop, Ev],
  live : RefLiveNode[Node, Kind, Prop, Ev],
  next_events : ArrayView[(String, (Ev) -> Unit)],
  force_host : Bool,
) -> Unit {
  let next_len = next_events.length()
  if next_len == 0 && live.event_names.is_empty() {
    if force_host {
      match live.host_node {
        Some(hnode) => (tree.host.set_events)(hnode, next_events)
        None => ()
      }
    }
    return
  }
  let mut same_names = next_len == live.event_names.length()
  if same_names {
    for i = 0; i < next_len; i = i + 1 {
      if next_events[i].0 != live.event_names[i] {
        same_names = false
        break
      }
    }
  }
  if same_names {
    for pair in next_events {
      live.events[pair.0] = pair.1
    }
    if force_host {
      match live.host_node {
        Some(hnode) => (tree.host.set_events)(hnode, next_events)
        None => ()
      }
    }
    return
  }
  live.events.clear()
  live.event_names.clear()
  for pair in next_events {
    live.events[pair.0] = pair.1
    live.event_names.push(pair.0)
  }
  match live.host_node {
    Some(hnode) => (tree.host.set_events)(hnode, next_events)
    None => ()
  }
}

///|
fn[Node, Kind, Prop, Ev] ref_insert_node_in_host(
  tree : RefLiveTree[Node, Kind, Prop, Ev],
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
fn[Node, Kind, Prop, Ev] ref_is_spec_virtual(
  tree : RefLiveTree[Node, Kind, Prop, Ev],
  spec : SpecNode[Node, Kind, Prop, Ev],
) -> Bool {
  if spec.ref_name is Some(_) ||
    spec.tab_index is Some(_) ||
    spec.on_mount is Some(_) ||
    spec.slot is Some(_) ||
    spec.portal_target is Some(_) {
    return false
  }
  (tree.host.is_virtual)(
    spec.kind,
    spec.props[:],
    spec.dyn_props[:],
    spec.events[:],
  )
}

///|
fn[Node : Eq, Kind, Prop : Eq, Ev] ref_mount_node(
  tree : RefLiveTree[Node, Kind, Prop, Ev],
  parent_host : Node,
  anchor : Node?,
  spec : SpecNode[Node, Kind, Prop, Ev],
  row_index : Int32,
  sibling_count : Int32,
) -> RefLiveNode[Node, Kind, Prop, Ev] {
  let effective_parent = match spec.portal_target {
    Some(pt) => pt
    None => parent_host
  }
  let effective_anchor = match spec.portal_target {
    Some(_) => None
    None => anchor
  }
  let virtual_elided = ref_is_spec_virtual(tree, spec)
  let host_node : Node? = if virtual_elided {
    None
  } else {
    Some((tree.host.create)(spec.kind))
  }
  let live : RefLiveNode[Node, Kind, Prop, Ev] = {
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
    row_index,
    sibling_count,
    pending_patch_idx: None,
    last_spec: Some(spec),
    parked: false,
    disposed: false,
  }
  let mut inserted = false
  let mut mounted_ok = false
  defer (if !mounted_ok {
    live.disposed = true
    ref_dispose_dyn_owner(live)
    ref_dispose_pos_owner(live)
    match live.host_node {
      Some(hnode) => {
        if tree.focused == Some(hnode) {
          (tree.host.blur)(hnode)
          tree.focused = None
        }
        ref_unregister_ref(tree, live.ref_name, Some(hnode))
        ref_unindex_host_node(tree, hnode)
        for c in live.children {
          ref_unmount_node(tree, hnode, c)
        }
        live.children.clear()
        if inserted {
          (tree.host.remove)(effective_parent, hnode)
        }
        (tree.host.destroy)(hnode)
      }
      None => {
        for c in live.children {
          ref_unmount_node(tree, effective_parent, c)
        }
        live.children.clear()
      }
    }
  })
  match host_node {
    Some(hnode) => {
      ref_index_host_node(tree, live, hnode)
      ref_register_ref(tree, spec.ref_name, Some(hnode))
      ref_apply_props_diff(tree, live, spec.props[:], spec.dyn_props[:])
      ref_bind_dyn_props(tree, live, spec.dyn_props[:])
      if !spec.events.is_empty() {
        ref_sync_events(tree, live, spec.events[:], true)
      }
      let child_count = spec.children.length()
      for i, child_spec in spec.children {
        let child_live = ref_mount_node(
          tree,
          hnode,
          None,
          child_spec,
          i,
          child_count,
        )
        live.children.push(child_live)
      }
      ref_insert_node_in_host(
        tree,
        effective_parent,
        spec.slot,
        hnode,
        effective_anchor,
      )
      inserted = true
      match spec.on_mount {
        Some(f) => live.mount_cleanup = Some(f(hnode))
        None => ()
      }
    }
    None => {
      let child_count = spec.children.length()
      for i, child_spec in spec.children {
        let child_live = ref_mount_node(
          tree, effective_parent, effective_anchor, child_spec, i, child_count,
        )
        live.children.push(child_live)
      }
    }
  }
  mounted_ok = true
  live
}

///|
fn[Node : Eq, Kind, Prop, Ev] ref_unmount_node(
  tree : RefLiveTree[Node, Kind, Prop, Ev],
  parent_host : Node,
  live : RefLiveNode[Node, Kind, Prop, Ev],
  retired~ : Bool = false,
) -> Unit {
  if live.disposed {
    return
  }
  let (effective_parent, effective_retired) = match live.portal_target {
    Some(pt) => (pt, false)
    None => (parent_host, retired)
  }
  match (tree.focused, live.host_node) {
    (Some(f), Some(hnode)) if f == hnode => {
      (tree.host.blur)(hnode)
      tree.focused = None
    }
    _ => ()
  }
  ref_unregister_ref(tree, live.ref_name, live.host_node)
  live.disposed = true
  live.last_spec = None
  match live.pending_patch_idx {
    Some(m) => m.clear()
    None => ()
  }
  ref_run_mount_cleanup(live)
  ref_dispose_dyn_owner(live)
  ref_dispose_pos_owner(live)
  for _, k in live.kept {
    ref_destroy_parked_subtree(tree, k)
  }
  live.kept.clear()
  match live.host_node {
    Some(hnode) => {
      let node_retired = if effective_retired {
        true
      } else {
        match tree.host.will_unmount {
          Some(hook) => hook(hnode)
          None => false
        }
      }
      if node_retired &&
        (!live.events.is_empty() || !live.event_names.is_empty()) {
        live.events.clear()
        live.event_names.clear()
        (tree.host.set_events)(hnode, [][:])
      } else {
        live.events.clear()
        live.event_names.clear()
      }
      ref_unindex_host_node(tree, hnode)
      for c in live.children {
        ref_unmount_node(tree, hnode, c, retired=node_retired)
      }
      live.children.clear()
      if !node_retired {
        (tree.host.remove)(effective_parent, hnode)
        (tree.host.destroy)(hnode)
      }
    }
    None => {
      live.events.clear()
      live.event_names.clear()
      for c in live.children {
        ref_unmount_node(tree, effective_parent, c, retired=effective_retired)
      }
      live.children.clear()
    }
  }
}

///|
fn[Node, Kind, Prop, Ev] ref_move_live_before(
  tree : RefLiveTree[Node, Kind, Prop, Ev],
  parent_host : Node,
  live : RefLiveNode[Node, Kind, Prop, Ev],
  anchor : Node?,
) -> Unit {
  if live.portal_target is Some(_) {
    return
  }
  match live.host_node {
    Some(hnode) =>
      ref_insert_node_in_host(tree, parent_host, live.slot, hnode, anchor)
    None =>
      for c in live.children {
        ref_move_live_before(tree, parent_host, c, anchor)
      }
  }
}

///|
/// Reparent existing live children from `old_parent` into `new_parent` before `anchor`
/// without destroying any child host nodes (preserving native state and focus).
fn[Node, Kind, Prop, Ev] ref_reparent_live_children(
  tree : RefLiveTree[Node, Kind, Prop, Ev],
  old_parent : Node,
  new_parent : Node,
  children : Array[RefLiveNode[Node, Kind, Prop, Ev]],
  anchor : Node?,
) -> Unit {
  for c in children {
    if c.portal_target is Some(_) {
      continue
    }
    match c.host_node {
      Some(hnode) => {
        (tree.host.remove)(old_parent, hnode)
        ref_insert_node_in_host(tree, new_parent, c.slot, hnode, anchor)
      }
      None =>
        ref_reparent_live_children(
          tree,
          old_parent,
          new_parent,
          c.children,
          anchor,
        )
    }
  }
}

///|
fn[Node : Eq, Kind : Eq, Prop : Eq, Ev] ref_patch_node(
  tree : RefLiveTree[Node, Kind, Prop, Ev],
  parent_host : Node,
  anchor : Node?,
  old : RefLiveNode[Node, Kind, Prop, Ev],
  next : SpecNode[Node, Kind, Prop, Ev],
  in_place : Bool,
  row_index : Int32,
  sibling_count : Int32,
) -> (RefLiveNode[Node, Kind, Prop, Ev], Bool) {
  if old.controlled_wanted.is_empty() {
    match old.last_spec {
      Some(prev_spec) if physical_equal(prev_spec, next) => return (old, false)
      _ => ()
    }
  }
  old.keep_alive = next.keep_alive
  old.tab_index = next.tab_index
  if old.kind != next.kind ||
    old.slot != next.slot ||
    old.portal_target != next.portal_target {
    ref_unmount_node(tree, parent_host, old)
    let mounted = ref_mount_node(
      tree, parent_host, anchor, next, row_index, sibling_count,
    )
    return (mounted, true)
  }

  let effective_parent = match old.portal_target {
    Some(pt) => pt
    None => parent_host
  }
  let effective_anchor = match old.portal_target {
    Some(_) => None
    None => anchor
  }
  let next_virtual = ref_is_spec_virtual(tree, next)
  let old_virtual = old.host_node is None

  if old_virtual && !next_virtual {
    // In-place materialization: create host node and reparent existing children without destroying them!
    old.row_index = row_index
    old.sibling_count = sibling_count
    let hnode = (tree.host.create)(next.kind)
    let insert_anchor = if in_place {
      match ref_first_host_node(old) {
        Some(n) => Some(n)
        None => effective_anchor
      }
    } else {
      effective_anchor
    }
    old.host_node = Some(hnode)
    ref_index_host_node(tree, old, hnode)
    old.ref_name = next.ref_name
    ref_register_ref(tree, old.ref_name, Some(hnode))
    ref_dispose_dyn_owner(old)
    ref_apply_props_diff(tree, old, next.props[:], next.dyn_props[:])
    ref_bind_dyn_props(tree, old, next.dyn_props[:])
    ref_sync_events(tree, old, next.events[:], true)
    ref_insert_node_in_host(
      tree,
      effective_parent,
      old.slot,
      hnode,
      insert_anchor,
    )
    ref_reparent_live_children(
      tree,
      effective_parent,
      hnode,
      old.children,
      None,
    )
    match next.on_mount {
      Some(f) => old.mount_cleanup = Some(f(hnode))
      None => ()
    }
    ref_reconcile_children(tree, hnode, None, old, next.children[:])
    old.last_spec = Some(next)
    return (old, true)
  }

  if !old_virtual && next_virtual {
    // In-place elision: reparent existing children out to `effective_parent`, then retire or destroy the wrapper node!
    let hnode = old.host_node.unwrap()
    ref_unregister_ref(tree, old.ref_name, Some(hnode))
    old.ref_name = next.ref_name
    let reparent_anchor = if in_place { Some(hnode) } else { effective_anchor }
    ref_reparent_live_children(
      tree,
      hnode,
      effective_parent,
      old.children,
      reparent_anchor,
    )
    // Only blur if the wrapper itself held focus (children remain mounted!).
    if tree.focused == Some(hnode) {
      (tree.host.blur)(hnode)
      tree.focused = None
    }
    ref_run_mount_cleanup(old)
    ref_dispose_dyn_owner(old)
    match old.pending_patch_idx {
      Some(m) => m.clear()
      None => ()
    }
    old.props.clear()
    let had_events = !old.events.is_empty() || !old.event_names.is_empty()
    old.events.clear()
    old.event_names = []
    old.controlled_wanted.clear()
    old.controlled_actual.clear()
    ref_unindex_host_node(tree, hnode)
    old.host_node = None
    let node_retired = match tree.host.will_unmount {
      Some(hook) => hook(hnode)
      None => false
    }
    if node_retired {
      if had_events {
        (tree.host.set_events)(hnode, [][:])
      }
    } else {
      (tree.host.remove)(effective_parent, hnode)
      (tree.host.destroy)(hnode)
    }
    ref_reconcile_children(
      tree,
      effective_parent,
      effective_anchor,
      old,
      next.children[:],
    )
    old.last_spec = Some(next)
    return (old, true)
  }

  match old.host_node {
    Some(hnode) => {
      if old.ref_name != next.ref_name {
        ref_unregister_ref(tree, old.ref_name, Some(hnode))
        old.ref_name = next.ref_name
        ref_register_ref(tree, old.ref_name, Some(hnode))
      }
      ref_dispose_dyn_owner(old)
      ref_apply_props_diff(tree, old, next.props[:], next.dyn_props[:])
      ref_bind_dyn_props(tree, old, next.dyn_props[:])
      ref_sync_events(tree, old, next.events[:], false)
      ref_reconcile_children(tree, hnode, None, old, next.children[:])
    }
    None => {
      old.ref_name = next.ref_name
      ref_reconcile_children(
        tree,
        effective_parent,
        effective_anchor,
        old,
        next.children[:],
      )
    }
  }
  old.last_spec = Some(next)
  (old, false)
}

///|
fn[Node : Eq, Kind : Eq, Prop : Eq, Ev] ref_revive_kept_node(
  tree : RefLiveTree[Node, Kind, Prop, Ev],
  parent_host : Node,
  cur_anchor : Node?,
  parked : RefLiveNode[Node, Kind, Prop, Ev],
  spec : SpecNode[Node, Kind, Prop, Ev],
  row_index : Int32,
  sibling_count : Int32,
) -> RefLiveNode[Node, Kind, Prop, Ev] {
  if parked.kind != spec.kind ||
    parked.slot != spec.slot ||
    parked.portal_target != spec.portal_target {
    ref_destroy_parked_subtree(tree, parked)
    return ref_mount_node(
      tree, parent_host, cur_anchor, spec, row_index, sibling_count,
    )
  }
  let effective_parent = match parked.portal_target {
    Some(pt) => pt
    None => parent_host
  }
  let effective_anchor = match parked.portal_target {
    Some(_) => None
    None => cur_anchor
  }
  let next_virtual = ref_is_spec_virtual(tree, spec)
  match (parked.host_node, next_virtual) {
    (Some(hnode), true) => {
      // Revived materialized node elides immediately: reparent children out without attaching `hnode` first.
      parked.keep_alive = spec.keep_alive
      parked.tab_index = spec.tab_index
      parked.ref_name = spec.ref_name
      ref_reparent_live_children(
        tree,
        hnode,
        effective_parent,
        parked.children,
        effective_anchor,
      )
      ref_attach_nested_portals(tree, parked)
      ref_unpark_owners_recursive(parked)
      if tree.focused == Some(hnode) {
        (tree.host.blur)(hnode)
        tree.focused = None
      }
      ref_run_mount_cleanup(parked)
      ref_dispose_dyn_owner(parked)
      match parked.pending_patch_idx {
        Some(m) => m.clear()
        None => ()
      }
      parked.props.clear()
      parked.events.clear()
      parked.event_names = []
      parked.controlled_wanted.clear()
      parked.controlled_actual.clear()
      ref_unindex_host_node(tree, hnode)
      (tree.host.destroy)(hnode)
      parked.host_node = None
      ref_reconcile_children(
        tree,
        effective_parent,
        effective_anchor,
        parked,
        spec.children[:],
      )
      for c in parked.children {
        ref_register_refs_recursive(tree, c)
      }
      parked.last_spec = Some(spec)
      ref_resume_dyn_owners_recursive(parked)
      parked
    }
    (None, false) => {
      // Revived virtual node materializes immediately without attaching children to `effective_parent` first.
      parked.keep_alive = spec.keep_alive
      parked.tab_index = spec.tab_index
      parked.row_index = row_index
      parked.sibling_count = sibling_count
      ref_unpark_owners_recursive(parked)
      let hnode = (tree.host.create)(spec.kind)
      parked.host_node = Some(hnode)
      ref_index_host_node(tree, parked, hnode)
      parked.ref_name = spec.ref_name
      ref_register_ref(tree, parked.ref_name, Some(hnode))
      ref_dispose_dyn_owner(parked)
      ref_apply_props_diff(tree, parked, spec.props[:], spec.dyn_props[:])
      ref_bind_dyn_props(tree, parked, spec.dyn_props[:])
      ref_sync_events(tree, parked, spec.events[:], true)
      for c in parked.children {
        ref_attach_physical(tree, hnode, c, None)
      }
      ref_insert_node_in_host(
        tree,
        effective_parent,
        parked.slot,
        hnode,
        effective_anchor,
      )
      match spec.on_mount {
        Some(f) => parked.mount_cleanup = Some(f(hnode))
        None => ()
      }
      ref_reconcile_children(tree, hnode, None, parked, spec.children[:])
      for c in parked.children {
        ref_register_refs_recursive(tree, c)
      }
      parked.last_spec = Some(spec)
      ref_resume_dyn_owners_recursive(parked)
      parked
    }
    _ => {
      ref_attach_physical(tree, parent_host, parked, cur_anchor)
      if parked.ref_name == spec.ref_name {
        ref_register_ref(tree, parked.ref_name, parked.host_node)
      }
      ref_unpark_owners_recursive(parked)
      let (patched, _) = ref_patch_node(
        tree, parent_host, cur_anchor, parked, spec, true, row_index, sibling_count,
      )
      ref_register_refs_recursive(tree, patched)
      ref_resume_dyn_owners_recursive(patched)
      patched
    }
  }
}

///|
const REF_REALIGN_BUDGET : Int32 = 64

///|
fn[Node, Kind, Prop, Ev] ref_sync_row_positions(
  tree : RefLiveTree[Node, Kind, Prop, Ev],
  children : Array[RefLiveNode[Node, Kind, Prop, Ev]],
  next_len : Int32,
) -> Unit {
  let mut any_pos_changed = false
  for i, child in children {
    if child.row_index != i || child.sibling_count != next_len {
      child.row_index = i
      child.sibling_count = next_len
      if child.position is Some(_) {
        any_pos_changed = true
      }
    }
  }
  if any_pos_changed {
    tree.graph.batch(fn() {
      for i, child in children {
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

///|
/// 0.1.3 compared keys only; without keys the kind decides since then.
fn[Node, Kind : Eq, Prop, Ev] ref_same_child(
  old : RefLiveNode[Node, Kind, Prop, Ev],
  next : SpecNode[Node, Kind, Prop, Ev],
) -> Bool {
  old.key == next.key && (old.key is Some(_) || old.kind == next.kind)
}

///|
fn[Node, Kind : Eq, Prop, Ev] ref_suffix_keys_match(
  old_children : Array[RefLiveNode[Node, Kind, Prop, Ev]],
  next_specs : ArrayView[SpecNode[Node, Kind, Prop, Ev]],
  oi_start : Int32,
  ni_start : Int32,
  old_end : Int32,
) -> Bool {
  let mut oi = oi_start
  let mut ni = ni_start
  while oi < old_end {
    if !ref_same_child(old_children[oi], next_specs[ni]) {
      return false
    }
    oi += 1
    ni += 1
  }
  true
}

///|
fn[Node : Eq, Kind : Eq, Prop : Eq, Ev] ref_reconcile_children(
  tree : RefLiveTree[Node, Kind, Prop, Ev],
  parent_host : Node,
  tail_anchor : Node?,
  parent_live : RefLiveNode[Node, Kind, Prop, Ev],
  next_specs : ArrayView[SpecNode[Node, Kind, Prop, Ev]],
) -> Unit {
  let old_children = parent_live.children
  let old_len = old_children.length()
  let next_len = next_specs.length()
  if next_len == 0 {
    for old_c in old_children {
      match old_c.key {
        Some(k) if old_c.keep_alive =>
          ref_park_into_kept(tree, parent_host, parent_live, k, old_c)
        _ => ref_unmount_node(tree, parent_host, old_c)
      }
    }
    old_children.clear()
    return
  }

  // Whole-list physical-equality fast path: identical reused SpecNode references need zero diffing.
  if old_len == next_len {
    let mut all_phys_eq = true
    for i = 0; i < next_len; i = i + 1 {
      let c = old_children[i]
      if !c.controlled_wanted.is_empty() {
        all_phys_eq = false
        break
      }
      match c.last_spec {
        Some(ps) if physical_equal(ps, next_specs[i]) => ()
        _ => {
          all_phys_eq = false
          break
        }
      }
    }
    if all_phys_eq {
      return
    }
  }

  // Alternating prefix/suffix shrink + realignBudget=64 probe to isolate a minimal local edit window.
  let mut old_start = 0
  let mut old_end = old_len
  let mut new_start = 0
  let mut new_end = next_len
  let mut check_head = true
  let mut head_done = false
  let mut tail_done = false
  while old_start < old_end && new_start < new_end && (!head_done || !tail_done) {
    if check_head && !head_done {
      if ref_same_child(old_children[old_start], next_specs[new_start]) {
        old_start += 1
        new_start += 1
      } else {
        head_done = true
        // Realign probe: when front mismatches before tail finishes, probe up to REF_REALIGN_BUDGET
        // steps ahead at the length delta to snap the edit window without scanning the tail backwards.
        if !tail_done {
          let rem_old = old_end - old_start
          let rem_new = new_end - new_start
          let delta = rem_new - rem_old
          let max_probe = if rem_old < REF_REALIGN_BUDGET {
            rem_old
          } else {
            REF_REALIGN_BUDGET
          }
          if delta >= 0 {
            for a = 0; a < max_probe; a = a + 1 {
              let oi = old_start + a
              let ni = new_start + a + delta
              if oi < old_end &&
                ni < new_end &&
                ref_same_child(old_children[oi], next_specs[ni]) &&
                ref_suffix_keys_match(
                  old_children,
                  next_specs,
                  oi + 1,
                  ni + 1,
                  old_end,
                ) {
                old_end = oi
                new_end = ni
                tail_done = true
                break
              }
            }
          } else {
            let neg_delta = -delta
            let max_new_probe = if rem_new < REF_REALIGN_BUDGET {
              rem_new
            } else {
              REF_REALIGN_BUDGET
            }
            for a = 0; a < max_new_probe; a = a + 1 {
              let oi = old_start + a + neg_delta
              let ni = new_start + a
              if oi < old_end &&
                ni < new_end &&
                ref_same_child(old_children[oi], next_specs[ni]) &&
                ref_suffix_keys_match(
                  old_children,
                  next_specs,
                  oi + 1,
                  ni + 1,
                  old_end,
                ) {
                old_end = oi
                new_end = ni
                tail_done = true
                break
              }
            }
          }
        }
      }
    } else if !tail_done {
      let tail_old_key = old_children[old_end - 1].key
      let dup_conflict = match tail_old_key {
        Some(_) => old_children[old_start].key == tail_old_key
        None => false
      }
      if !dup_conflict &&
        ref_same_child(old_children[old_end - 1], next_specs[new_end - 1]) {
        if tail_old_key is Some(_) || head_done {
          old_end -= 1
          new_end -= 1
        }
      } else {
        tail_done = true
      }
    }
    check_head = !check_head
  }

  // Case 1: Steady-state 1-to-1 key match (empty edit window, zero temp allocations).
  if old_start == old_end && new_start == new_end {
    let mut cur_anchor = tail_anchor
    for j = next_len - 1; j >= 0; j = j - 1 {
      let (settled, _) = ref_patch_node(
        tree,
        parent_host,
        cur_anchor,
        old_children[j],
        next_specs[j],
        true,
        j,
        next_len,
      )
      old_children[j] = settled
      if settled.portal_target is None {
        match ref_first_host_node(settled) {
          Some(n) => cur_anchor = Some(n)
          None => ()
        }
      }
    }
    ref_sync_row_positions(tree, old_children, next_len)
    return
  }

  // Case 2: Pure insertion window (zero hash map, zero LIS).
  if old_start == old_end {
    let next_live : Array[RefLiveNode[Node, Kind, Prop, Ev]?] = Array::make(
      next_len,
      None,
    )
    let mut cur_anchor = tail_anchor
    // Patch suffix [new_end ..< next_len]
    for j = next_len - 1; j >= new_end; j = j - 1 {
      let oi = old_end + (j - new_end)
      let (settled, _) = ref_patch_node(
        tree,
        parent_host,
        cur_anchor,
        old_children[oi],
        next_specs[j],
        true,
        j,
        next_len,
      )
      next_live[j] = Some(settled)
      if settled.portal_target is None {
        match ref_first_host_node(settled) {
          Some(n) => cur_anchor = Some(n)
          None => ()
        }
      }
    }
    // Mount or revive newly inserted window [new_start ..< new_end]
    for j = new_end - 1; j >= new_start; j = j - 1 {
      let spec = next_specs[j]
      let settled = match spec.key {
        Some(k) =>
          match parent_live.kept.get(k) {
            Some(parked) => {
              parent_live.kept.remove(k)
              ref_revive_kept_node(
                tree, parent_host, cur_anchor, parked, spec, j, next_len,
              )
            }
            None =>
              ref_mount_node(tree, parent_host, cur_anchor, spec, j, next_len)
          }
        None => ref_mount_node(tree, parent_host, cur_anchor, spec, j, next_len)
      }
      next_live[j] = Some(settled)
      if settled.portal_target is None {
        match ref_first_host_node(settled) {
          Some(n) => cur_anchor = Some(n)
          None => ()
        }
      }
    }
    // Patch prefix [0 ..< new_start]
    for j = new_start - 1; j >= 0; j = j - 1 {
      let (settled, _) = ref_patch_node(
        tree,
        parent_host,
        cur_anchor,
        old_children[j],
        next_specs[j],
        true,
        j,
        next_len,
      )
      next_live[j] = Some(settled)
      if settled.portal_target is None {
        match ref_first_host_node(settled) {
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
    ref_sync_row_positions(tree, old_children, next_len)
    return
  }

  // Case 3: Pure deletion window (zero hash map, zero LIS).
  if new_start == new_end {
    for i = old_start; i < old_end; i = i + 1 {
      let old_c = old_children[i]
      match old_c.key {
        Some(k) if old_c.keep_alive =>
          ref_park_into_kept(tree, parent_host, parent_live, k, old_c)
        _ => ref_unmount_node(tree, parent_host, old_c)
      }
    }
    let next_live : Array[RefLiveNode[Node, Kind, Prop, Ev]?] = Array::make(
      next_len,
      None,
    )
    let mut cur_anchor = tail_anchor
    for j = next_len - 1; j >= new_end; j = j - 1 {
      let oi = old_end + (j - new_end)
      let (settled, _) = ref_patch_node(
        tree,
        parent_host,
        cur_anchor,
        old_children[oi],
        next_specs[j],
        true,
        j,
        next_len,
      )
      next_live[j] = Some(settled)
      if settled.portal_target is None {
        match ref_first_host_node(settled) {
          Some(n) => cur_anchor = Some(n)
          None => ()
        }
      }
    }
    for j = new_start - 1; j >= 0; j = j - 1 {
      let (settled, _) = ref_patch_node(
        tree,
        parent_host,
        cur_anchor,
        old_children[j],
        next_specs[j],
        true,
        j,
        next_len,
      )
      next_live[j] = Some(settled)
      if settled.portal_target is None {
        match ref_first_host_node(settled) {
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
    ref_sync_row_positions(tree, old_children, next_len)
    return
  }

  // Case 4: Local middle edit window [old_start..old_end) -> [new_start..new_end).
  // Index ONLY the local old window preserving FIFO order for duplicate keys.
  let mid_old_len = old_end - old_start
  let mid_new_len = new_end - new_start
  let keyed_old : Map[String, Int32] = Map([])
  let mut dup_old : Map[String, Array[Int32]]? = None
  for li = 0; li < mid_old_len; li = li + 1 {
    let i = old_start + li
    match old_children[i].key {
      Some(k) =>
        if keyed_old.contains(k) {
          let dups = match dup_old {
            Some(m) => m
            None => {
              let m : Map[String, Array[Int32]] = Map([])
              dup_old = Some(m)
              m
            }
          }
          match dups.get(k) {
            Some(q) => q.push(li)
            None => dups[k] = [li]
          }
        } else {
          keyed_old[k] = li
        }
      None => ()
    }
  }
  let mut dup_cursor : Map[String, Int32]? = None
  let used_old = Array::make(mid_old_len, false)
  let matched_old_idx : Array[Int32] = Array::make(mid_new_len, -1)
  let revived_kept : Array[RefLiveNode[Node, Kind, Prop, Ev]?] = Array::make(
    mid_new_len,
    None,
  )
  let mut unkeyed_cursor = 0

  for lj = 0; lj < mid_new_len; lj = lj + 1 {
    let spec = next_specs[new_start + lj]
    match spec.key {
      Some(k) => {
        let mut matched_li = -1
        match keyed_old.get(k) {
          Some(li) if !used_old[li] => matched_li = li
          _ =>
            match dup_old {
              Some(dups) =>
                match dups.get(k) {
                  Some(q) => {
                    let cursors = match dup_cursor {
                      Some(m) => m
                      None => {
                        let m : Map[String, Int32] = Map([])
                        dup_cursor = Some(m)
                        m
                      }
                    }
                    let mut c = cursors.get(k).unwrap_or(0)
                    while c < q.length() && used_old[q[c]] {
                      c += 1
                    }
                    if c < q.length() {
                      matched_li = q[c]
                      cursors[k] = c + 1
                    } else {
                      cursors[k] = c
                    }
                  }
                  None => ()
                }
              None => ()
            }
        }
        if matched_li >= 0 {
          used_old[matched_li] = true
          matched_old_idx[lj] = old_start + matched_li
        } else {
          match parent_live.kept.get(k) {
            Some(parked) => {
              parent_live.kept.remove(k)
              revived_kept[lj] = Some(parked)
            }
            None => ()
          }
        }
      }
      None => {
        while unkeyed_cursor < mid_old_len &&
              (
                used_old[unkeyed_cursor] ||
                old_children[old_start + unkeyed_cursor].key is Some(_)
              ) {
          unkeyed_cursor += 1
        }
        let mut li = unkeyed_cursor
        while li < mid_old_len &&
              (
                used_old[li] ||
                !ref_same_child(old_children[old_start + li], spec)
              ) {
          li += 1
        }
        if li < mid_old_len {
          used_old[li] = true
          matched_old_idx[lj] = old_start + li
        }
      }
    }
  }

  // Park or unmount all removed old children in the local edit window first.
  for li = 0; li < mid_old_len; li = li + 1 {
    if !used_old[li] {
      let old_c = old_children[old_start + li]
      match old_c.key {
        Some(k) if old_c.keep_alive =>
          ref_park_into_kept(tree, parent_host, parent_live, k, old_c)
        _ => ref_unmount_node(tree, parent_host, old_c)
      }
    }
  }

  // Compute LIS over surviving old indices in the local middle window only.
  let surviving_old : Array[Int32] = []
  let surviving_local_pos : Array[Int32] = []
  for lj = 0; lj < mid_new_len; lj = lj + 1 {
    let oi = matched_old_idx[lj]
    if oi >= 0 {
      surviving_old.push(oi)
      surviving_local_pos.push(lj)
    }
  }
  let keep_in_place = Array::make(mid_new_len, false)
  if !surviving_old.is_empty() {
    let lis_flags = @Reactive.longest_increasing_subsequence(surviving_old)
    for k = 0; k < lis_flags.length(); k = k + 1 {
      if lis_flags[k] {
        keep_in_place[surviving_local_pos[k]] = true
      }
    }
  }

  // Walk right-to-left over suffix, local middle window, and prefix.
  let next_live : Array[RefLiveNode[Node, Kind, Prop, Ev]?] = Array::make(
    next_len,
    None,
  )
  let mut cur_anchor = tail_anchor
  for j = next_len - 1; j >= new_end; j = j - 1 {
    let oi = old_end + (j - new_end)
    let (settled, _) = ref_patch_node(
      tree,
      parent_host,
      cur_anchor,
      old_children[oi],
      next_specs[j],
      true,
      j,
      next_len,
    )
    next_live[j] = Some(settled)
    if settled.portal_target is None {
      match ref_first_host_node(settled) {
        Some(n) => cur_anchor = Some(n)
        None => ()
      }
    }
  }
  for lj = mid_new_len - 1; lj >= 0; lj = lj - 1 {
    let j = new_start + lj
    let spec = next_specs[j]
    let oi = matched_old_idx[lj]
    let settled = if oi >= 0 {
      let (patched, positioned) = ref_patch_node(
        tree,
        parent_host,
        cur_anchor,
        old_children[oi],
        spec,
        keep_in_place[lj],
        j,
        next_len,
      )
      if !keep_in_place[lj] && !positioned {
        ref_move_live_before(tree, parent_host, patched, cur_anchor)
      }
      patched
    } else {
      match revived_kept[lj] {
        Some(parked) =>
          ref_revive_kept_node(
            tree, parent_host, cur_anchor, parked, spec, j, next_len,
          )
        None => ref_mount_node(tree, parent_host, cur_anchor, spec, j, next_len)
      }
    }
    next_live[j] = Some(settled)
    if settled.portal_target is None {
      match ref_first_host_node(settled) {
        Some(n) => cur_anchor = Some(n)
        None => ()
      }
    }
  }
  for j = new_start - 1; j >= 0; j = j - 1 {
    let (settled, _) = ref_patch_node(
      tree,
      parent_host,
      cur_anchor,
      old_children[j],
      next_specs[j],
      true,
      j,
      next_len,
    )
    next_live[j] = Some(settled)
    if settled.portal_target is None {
      match ref_first_host_node(settled) {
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
  ref_sync_row_positions(tree, old_children, next_len)
}

///|
/// Differential fuzz harness: every scenario runs on the optimized
/// \`LiveTree\` and on \`RefLiveTree\` (the verbatim 0.1.3 reconciler above)
/// with identical recording hosts; host operation logs, stats, focus ring,
/// refs, kept counts, row positions and event dispatch results must agree
/// after every step.

///|
priv struct PRng {
  mut s : UInt32
}

///|
fn PRng::next(self : PRng, n : Int32) -> Int32 {
  self.s = self.s * 1103515245U + 12345U
  ((self.s >> 8) % n.reinterpret_as_uint()).reinterpret_as_int()
}

///|
fn PRng::chance(self : PRng, pct : Int32) -> Bool {
  self.next(100) < pct
}

///|
priv struct PLog {
  ops : Array[String]
  mut next_id : Int32
  // With `auto_flush`: the props the host has, by node and name.
  mut shown : Map[String, String]?
}

///|
fn p_opt(n : Int32?) -> String {
  match n {
    Some(v) => v.to_string()
    None => "-"
  }
}

///|
fn p_host(
  h : PLog,
  with_ids : Bool,
  with_retire : Bool,
) -> ReconcilerHost[Int32, Int32, String, Int32] {
  ReconcilerHost::make(
    create=fn(k) {
      let id = h.next_id
      h.next_id += 1
      h.ops.push("create \{k} -> \{id}")
      id
    },
    insert_before=fn(p, c, a) { h.ops.push("insert \{p} \{c} \{p_opt(a)}") },
    insert_slot=fn(p, s, c, a) { h.ops.push("slot \{p} \{s} \{c} \{p_opt(a)}") },
    remove=fn(p, c) { h.ops.push("remove \{p} \{c}") },
    destroy=fn(n) { h.ops.push("destroy \{n}") },
    set_prop=fn(n, k, v) { h.ops.push("set \{n} \{k}=\{v}") },
    remove_prop=fn(n, k) { h.ops.push("unset \{n} \{k}") },
    set_events=fn(n, evs) {
      let names = StringBuilder()
      for e in evs {
        names.write_string(e.0)
        names.write_char(',')
      }
      h.ops.push("events \{n} \{names.to_string()}")
    },
    blur=fn(n) { h.ops.push("blur \{n}") },
    begin_commit=fn() { h.ops.push("begin") },
    end_commit=fn() { h.ops.push("end") },
    is_controlled_prop=fn(_, k) { k == "value" },
    is_virtual=fn(k, props, _, _) { k == 99 || (k == 98 && props.is_empty()) },
    node_id?=if with_ids { Some(fn(n) { n }) } else { None },
    will_unmount?=if with_retire {
      Some(fn(n) {
        h.ops.push("will_unmount \{n}")
        n % 5 == 0
      })
    } else {
      None
    },
  )
}

///|
/// Immutable scenario node; \`id\` identifies it so each tree reuses the
/// same \`SpecNode\` object for an unchanged descriptor.
priv struct PDesc {
  id : Int32
  kind : Int32
  key : String?
  ref_name : String?
  keep_alive : Bool
  slot : String?
  portal : Bool
  tab : Int32?
  hook : Bool
  props : Array[(String, String)]
  dyns : Array[(String, Int32)]
  events : Array[String]
  children : Array[PDesc]
}

///|
priv struct PSide {
  log : PLog
  graph : @Reactive.Graph
  sigs : Array[@Reactive.Signal[Int32]]
  cache : Map[Int32, SpecNode[Int32, Int32, String, Int32]]
  clicks : Ref[Int32]
}

///|
fn p_side(
  with_ids : Bool,
  with_retire : Bool,
) -> (PSide, ReconcilerHost[Int32, Int32, String, Int32]) {
  let log = { ops: [], next_id: 1, shown: None, }
  let graph = @Reactive.Graph::new()
  let sigs = Array::makei(6, fn(i) { graph.signal(i) })
  let side = { log, graph, sigs, cache: Map([]), clicks: Ref(0), }
  (side, p_host(log, with_ids, with_retire))
}

///|
fn p_build(side : PSide, d : PDesc) -> SpecNode[Int32, Int32, String, Int32] {
  match side.cache.get(d.id) {
    Some(spec) => return spec
    None => ()
  }
  let dyn_props : Array[(String, () -> String?)] = d.dyns.map(fn(p) {
    let sig = side.sigs[p.1 % side.sigs.length()]
    let mode = p.1
    (
      p.0,
      fn() {
        let v = sig.get()
        if (v + mode) % 4 == 0 {
          None
        } else {
          Some("d\{v}")
        }
      },
    )
  })
  let clicks = side.clicks
  let log = side.log
  let events : Array[(String, (Int32) -> Unit)] = d.events.map(fn(name) {
    (name, fn(x : Int32) { clicks.val += x + name.length() })
  })
  let on_mount : ((Int32) -> () -> Unit)? = if d.hook {
    Some(fn(n) {
      log.ops.push("mounted \{n}")
      fn() { log.ops.push("cleanup \{n}") }
    })
  } else {
    None
  }
  let spec = SpecNode::make(
    d.kind,
    key?=d.key,
    ref_name?=d.ref_name,
    keep_alive=d.keep_alive,
    slot?=d.slot,
    portal_target?=if d.portal { Some(900000) } else { None },
    tab_index?=d.tab,
    on_mount?,
    props=d.props,
    dyn_props~,
    events~,
    children=d.children.map(fn(c) { p_build(side, c) }),
  )
  side.cache[d.id] = spec
  spec
}

///|
priv struct PGen {
  rng : PRng
  mut next_desc : Int32
  mut next_key : Int32
  retired_keys : Array[String]
}

///|
fn PGen::row(self : PGen, depth : Int32) -> PDesc {
  let r = self.rng
  self.next_desc += 1
  let key : String? = if r.chance(85) {
    if !self.retired_keys.is_empty() && r.chance(25) {
      Some(self.retired_keys[r.next(self.retired_keys.length())])
    } else if r.chance(4) && self.next_key > 0 {
      Some("k\{r.next(self.next_key)}")
    } else {
      self.next_key += 1
      Some("k\{self.next_key}")
    }
  } else {
    None
  }
  let kind = match r.next(12) {
    0 => 99
    1 | 2 => 98
    3 => 2
    _ => 1
  }
  let props : Array[(String, String)] = []
  for name in ["class", "style", "title", "value", "data-x"] {
    if r.chance(55) {
      props.push((name, "\{name}\{r.next(3)}"))
    }
  }
  if r.chance(5) && !props.is_empty() {
    props.push((props[0].0, "dup\{r.next(2)}"))
  }
  if kind == 98 && r.chance(50) {
    // virtual until it gets props: exercises elision / materialization
    props.clear()
  }
  let dyns : Array[(String, Int32)] = []
  if r.chance(30) {
    for _ in 0..<(1 + r.next(3)) {
      let name = ["width", "hidden", "class", "value"][r.next(4)]
      dyns.push((name, r.next(12)))
    }
  }
  let events : Array[String] = []
  if r.chance(40) {
    events.push("click")
    if r.chance(40) {
      events.push("input")
    }
    if r.chance(10) {
      events.push("click")
    }
  }
  let children : Array[PDesc] = []
  if depth < 2 && r.chance(if kind == 98 { 80 } else { 45 }) {
    for _ in 0..<(1 + r.next(3)) {
      children.push(self.row(depth + 1))
    }
  }
  {
    id: self.next_desc,
    kind,
    key,
    ref_name: if r.chance(15) {
      Some("r\{r.next(6)}")
    } else {
      None
    },
    keep_alive: key is Some(_) && r.chance(30),
    slot: if r.chance(6) {
      Some("s\{r.next(2)}")
    } else {
      None
    },
    portal: r.chance(3),
    tab: if r.chance(25) {
      Some(r.next(4) - 1)
    } else {
      None
    },
    hook: r.chance(15),
    props,
    dyns,
    events,
    children,
  }
}

///|
/// Same descriptor with fresh identity and a few attributes changed.
fn PGen::tweak(self : PGen, d : PDesc) -> PDesc {
  let r = self.rng
  let fresh = self.row(1)
  self.next_desc += 1
  let children = if r.chance(50) {
    self.edit_list(d.children, 1)
  } else {
    d.children
  }
  {
    id: self.next_desc,
    kind: if r.chance(10) {
      fresh.kind
    } else {
      d.kind
    },
    key: d.key,
    ref_name: if r.chance(20) {
      fresh.ref_name
    } else {
      d.ref_name
    },
    keep_alive: if r.chance(20) {
      fresh.keep_alive
    } else {
      d.keep_alive
    },
    slot: if r.chance(5) {
      fresh.slot
    } else {
      d.slot
    },
    portal: if r.chance(3) {
      fresh.portal
    } else {
      d.portal
    },
    tab: if r.chance(20) {
      fresh.tab
    } else {
      d.tab
    },
    hook: d.hook,
    props: if d.kind == 98 && r.chance(50) {
      // toggle between elided (no props) and materialized
      if d.props.is_empty() {
        [("class", "m\{r.next(2)}")]
      } else {
        []
      }
    } else if r.chance(70) {
      fresh.props
    } else {
      d.props
    },
    dyns: if r.chance(25) {
      fresh.dyns
    } else {
      d.dyns
    },
    events: if r.chance(25) {
      fresh.events
    } else {
      d.events
    },
    children,
  }
}

///|
fn PGen::edit_list(
  self : PGen,
  rows : Array[PDesc],
  depth : Int32,
) -> Array[PDesc] {
  let r = self.rng
  let out = rows.copy()
  for _ in 0..<(1 + r.next(3)) {
    let n = out.length()
    match r.next(11) {
      0 => {
        // insert a run
        let at = r.next(n + 1)
        for k in 0..<(1 + r.next(4)) {
          out.insert(at + k, self.row(depth))
        }
      }
      1 =>
        if n > 0 {
          // delete a run
          let at = r.next(n)
          let len = (1 + r.next(4)).min(n - at)
          for _ in 0..<len {
            let gone = out.remove(at)
            if gone.key is Some(k) {
              self.retired_keys.push(k)
            }
          }
        }
      2 =>
        if n > 1 {
          // move one
          let x = out.remove(r.next(n))
          out.insert(r.next(n), x)
        }
      3 =>
        if n > 1 {
          // swap two
          let i = r.next(n)
          let j = r.next(n)
          let t = out[i]
          out[i] = out[j]
          out[j] = t
        }
      4 => out.rev_in_place()
      5 =>
        // shuffle
        for i = n - 1; i > 0; i = i - 1 {
          let j = r.next(i + 1)
          let t = out[i]
          out[i] = out[j]
          out[j] = t
        }
      6 =>
        if n > 0 {
          // tweak a few rows in place
          for _ in 0..<(1 + r.next(3)) {
            let i = r.next(n)
            out[i] = self.tweak(out[i])
          }
        }
      7 =>
        if n > 0 {
          // replace one row by a new one (same slot)
          let i = r.next(n)
          if out[i].key is Some(k) {
            self.retired_keys.push(k)
          }
          out[i] = self.row(depth)
        }
      8 =>
        // append / prepend
        if r.chance(50) {
          out.push(self.row(depth))
        } else {
          out.insert(0, self.row(depth))
        }
      9 => if r.chance(20) { out.clear() }
      _ =>
        if n > 2 {
          // rotate by one (head to tail or tail to head)
          if r.chance(50) {
            let x = out.remove(0)
            out.push(x)
          } else {
            let x = out.pop().unwrap()
            out.insert(0, x)
          }
        }
    }
  }
  if out.length() > 40 {
    out.truncate(40)
  }
  out
}

///|
fn p_root(gen : PGen, rows : Array[PDesc], root_kind : Int32) -> PDesc {
  gen.next_desc += 1
  {
    id: gen.next_desc,
    kind: root_kind,
    key: None,
    ref_name: Some("root"),
    keep_alive: false,
    slot: None,
    portal: false,
    tab: None,
    hook: false,
    props: [("class", "root")],
    dyns: [],
    events: [],
    children: rows,
  }
}

///|
fn p_join(ops : ArrayView[String]) -> String {
  let sb = StringBuilder()
  for i, op in ops {
    if i >= 12 {
      sb.write_string(" ...")
      break
    }
    sb.write_string(op)
    sb.write_string("; ")
  }
  sb.to_string()
}

///|
/// The reference commits every reactive prop by itself. One change is one commit
/// now, and a prop written twice on the way is written once. So with
/// `auto_flush` what is compared is what the host is left with: the operations on
/// nodes in their order, and the props.
fn p_settled(log : PLog) -> Array[String] {
  guard log.shown is Some(shown) else { return log.ops }
  let out : Array[String] = []
  for op in log.ops {
    if op is ("begin" | "end") {
      continue
    }
    match op.split(" ").to_array() {
      ["set", node, prop] =>
        if prop.find("=") is Some(at) {
          shown["\{node} \{prop[:at]}"] = prop[at + 1:].to_owned()
        }
      ["unset", node, prop] => shown.remove("\{node} \{prop}")
      _ => out.push(op)
    }
  }
  let props = shown.iter().map(fn(e) { "\{e.0}=\{e.1}" }).collect()
  props.sort()
  out.append(props)
  out
}

///|
fn p_check(
  step : String,
  a : LiveTree[Int32, Int32, String, Int32],
  sa : PSide,
  b : RefLiveTree[Int32, Int32, String, Int32],
  sb : PSide,
) -> Unit raise {
  let ops_a = p_settled(sa.log)
  let ops_b = p_settled(sb.log)
  if ops_a != ops_b {
    let n = ops_a.length().min(ops_b.length())
    let mut i = 0
    while i < n && ops_a[i] == ops_b[i] {
      i += 1
    }
    fail(
      "\{step}: host ops diverge at #\{i}:\nnew: \{p_join(ops_a[i:])}\nref: \{p_join(ops_b[i:])}",
    )
  }
  sa.log.ops.clear()
  sb.log.ops.clear()
  assert_eq(a.stats(), b.stats(), msg=step)
  assert_eq(a.focus_order(), b.focus_order(), msg=step)
  assert_eq(a.focused(), b.focused(), msg=step)
  assert_eq(a.kept_count(), b.kept_count(), msg=step)
  assert_eq(a.root_node(), b.root_node(), msg=step)
  assert_eq(a.has_pending_patches(), b.has_pending_patches(), msg=step)
  for i in 0..<6 {
    assert_eq(a.node_by_ref("r\{i}"), b.node_by_ref("r\{i}"), msg=step)
  }
  assert_eq(a.node_by_ref("root"), b.node_by_ref("root"), msg=step)
  assert_eq(sa.clicks.val, sb.clicks.val, msg=step)
}

///|
fn p_scenario(
  seed : UInt32,
  steps : Int32,
  with_ids : Bool,
  auto_flush : Bool,
  with_retire : Bool,
) -> Unit raise {
  let gen = { rng: { s: seed, }, next_desc: 0, next_key: 0, retired_keys: [], }
  let (sa, ha) = p_side(with_ids, with_retire)
  let (sb, hb) = p_side(with_ids, with_retire)
  if auto_flush {
    sa.log.shown = Some(Map([]))
    sb.log.shown = Some(Map([]))
  }
  let mut rows : Array[PDesc] = []
  for _ in 0..<(5 + gen.rng.next(20)) {
    rows.push(gen.row(0))
  }
  let mut root = p_root(gen, rows, 1)
  let a = LiveTree::mount(0, ha, p_build(sa, root), graph=sa.graph, auto_flush~)
  let b = RefLiveTree::mount(
    0,
    hb,
    p_build(sb, root),
    graph=sb.graph,
    auto_flush~,
  )
  let tag = "seed=\{seed} ids=\{with_ids} flush=\{auto_flush} retire=\{with_retire}"
  p_check("\{tag} mount", a, sa, b, sb)
  let positions : Array[(RowPosition, RowPosition)] = []
  for step in 0..<steps {
    let r = gen.rng
    let label = "\{tag} step=\{step}"
    match r.next(16) {
      0 | 1 | 2 | 3 | 4 | 5 => {
        rows = gen.edit_list(rows, 0)
        root = p_root(gen, rows, if r.chance(3) { 99 } else { 1 })
        a.reconcile(p_build(sa, root))
        b.reconcile(p_build(sb, root))
      }
      6 => {
        // identical root spec again (whole-tree physical-equality path)
        a.reconcile(p_build(sa, root))
        b.reconcile(p_build(sb, root))
      }
      7 | 8 => {
        let i = r.next(6)
        let v = r.next(50)
        ignore(sa.sigs[i].set(v))
        ignore(sb.sigs[i].set(v))
        if r.chance(50) {
          let j = r.next(6)
          ignore(sa.sigs[j].set(v + 1))
          ignore(sb.sigs[j].set(v + 1))
        }
        if r.chance(60) {
          assert_eq(a.flush_patches(), b.flush_patches(), msg=label)
        }
      }
      9 => {
        let k = if gen.retired_keys.is_empty() {
          "k0"
        } else {
          gen.retired_keys[r.next(gen.retired_keys.length())]
        }
        assert_eq(a.evict_kept(k), b.evict_kept(k), msg=label)
      }
      10 => {
        let node = 1 + r.next(sa.log.next_id)
        let val = "value\{r.next(4)}"
        let reject = r.chance(50)
        a.notify_controlled_change(node, "value", val, fn() {
          if !reject {
            sa.log.ops.push("model accepts")
          }
        })
        b.notify_controlled_change(node, "value", val, fn() {
          if !reject {
            sb.log.ops.push("model accepts")
          }
        })
      }
      11 => {
        let node = 1 + r.next(sa.log.next_id)
        let name = if r.chance(70) { "click" } else { "input" }
        assert_eq(
          a.dispatch_event(node, name, step),
          b.dispatch_event(node, name, step),
          msg=label,
        )
      }
      12 => {
        let node = 1 + r.next(sa.log.next_id)
        match (a.row_position(node), b.row_position(node)) {
          (Some(pa), Some(pb)) => positions.push((pa, pb))
          (None, None) => ()
          _ => fail("\{label}: row_position presence differs")
        }
      }
      13 => {
        let node = if r.chance(80) {
          Some(1 + r.next(sa.log.next_id))
        } else {
          None
        }
        a.set_focused(node)
        b.set_focused(node)
      }
      14 =>
        // nested list edit deep inside one row
        if !rows.is_empty() {
          let i = r.next(rows.length())
          rows = rows.copy()
          rows[i] = gen.tweak(rows[i])
          root = p_root(gen, rows, 1)
          a.reconcile(p_build(sa, root))
          b.reconcile(p_build(sb, root))
        }
      _ =>
        if r.chance(10) {
          a.dispose()
          b.dispose()
          p_check("\{label} dispose", a, sa, b, sb)
          return
        }
    }
    p_check(label, a, sa, b, sb)
    for p in positions {
      assert_eq(p.0.index_sig.peek(), p.1.index_sig.peek(), msg=label)
      assert_eq(p.0.count_sig.peek(), p.1.count_sig.peek(), msg=label)
    }
  }
  a.dispose()
  b.dispose()
  p_check("\{tag} final dispose", a, sa, b, sb)
}

///|
test "parity: randomized reconcile scenarios match the 0.1.3 reconciler with kinds" {
  for seed in 1U..<41U {
    p_scenario(seed * 7919U, 120, true, true, false)
    p_scenario(seed * 104729U, 120, true, false, false)
    p_scenario(seed * 15485863U, 120, false, true, true)
    p_scenario(seed * 32452843U, 120, true, false, true)
  }
}

///|
/// Long keyed lists hit the realign probe, the LIS window and the
/// insertion / deletion fast paths with real distances.
test "parity: 300-row keyed list edits match the 0.1.3 reconciler" {
  for seed in 1U..<9U {
    let gen = {
      rng: { s: seed * 2654435761U, },
      next_desc: 0,
      next_key: 0,
      retired_keys: [],
    }
    let (sa, ha) = p_side(true, false)
    let (sb, hb) = p_side(true, false)
    let mk = fn(ids : Array[Int32]) {
      gen.next_desc += 1
      let rows = ids.map(fn(i) {
        gen.next_desc += 1
        {
          id: gen.next_desc,
          kind: 1,
          key: Some("row\{i}"),
          ref_name: None,
          keep_alive: i % 9 == 0,
          slot: None,
          portal: false,
          tab: None,
          hook: false,
          props: [("class", "c\{i % 3}")],
          dyns: [],
          events: [],
          children: [],
        }
      })
      p_root(gen, rows, 1)
    }
    let mut ids = Array::makei(300, fn(i) { i })
    let root = mk(ids)
    let a = LiveTree::mount(0, ha, p_build(sa, root))
    let b = RefLiveTree::mount(0, hb, p_build(sb, root))
    p_check("long mount", a, sa, b, sb)
    let r = gen.rng
    for step in 0..<60 {
      let next = ids.copy()
      let n = next.length()
      match step % 10 {
        0 => next.insert(r.next(n + 1), 1000 + step) // single middle insert
        1 => if n > 0 { ignore(next.remove(r.next(n))) } // single delete
        2 => {
          // swap far apart
          let i = r.next(n)
          let j = r.next(n)
          let t = next[i]
          next[i] = next[j]
          next[j] = t
        }
        3 => next.rev_in_place()
        4 =>
          for i = n - 1; i > 0; i = i - 1 {
            let j = r.next(i + 1)
            let t = next[i]
            next[i] = next[j]
            next[j] = t
          }
        5 =>
          // prepend a block near the head (probe with positive delta)
          for k in 0..<(1 + r.next(70)) {
            next.insert(r.next(3), 2000 + step * 100 + k)
          }
        6 =>
          // delete a block near the head (probe with negative delta)
          for _ in 0..<(1 + r.next(70)).min(n - 1) {
            ignore(next.remove(r.next(3).min(next.length() - 1)))
          }
        7 =>
          // re-add removed keep-alive rows
          for i in 0..<30 {
            if !next.contains(i * 9) {
              next.insert(r.next(next.length() + 1), i * 9)
            }
          }
        8 => {
          // move a block from the end to the front
          let len = r.next(n / 2 + 1)
          for _ in 0..<len {
            let x = next.pop().unwrap()
            next.insert(0, x)
          }
        }
        _ => next.push(3000 + step)
      }
      ids = next
      let root = mk(ids)
      a.reconcile(p_build(sa, root))
      b.reconcile(p_build(sb, root))
      p_check("long step=\{step}", a, sa, b, sb)
    }
    a.dispose()
    b.dispose()
    p_check("long dispose", a, sa, b, sb)
  }
}

///|
fn p_run_lists(label : String, lists : Array[Array[Int32]]) -> Unit raise {
  let gen = { rng: { s: 1U, }, next_desc: 0, next_key: 0, retired_keys: [], }
  let (sa, ha) = p_side(true, false)
  let (sb, hb) = p_side(true, false)
  let mk = fn(ids : Array[Int32]) {
    let rows = ids.map(fn(i) {
      gen.next_desc += 1
      {
        id: gen.next_desc,
        kind: 1,
        key: if i < 0 {
          None
        } else {
          Some("row\{i}")
        },
        ref_name: None,
        keep_alive: false,
        slot: None,
        portal: false,
        tab: None,
        hook: false,
        props: [("n", "\{i}")],
        dyns: [],
        events: [],
        children: [],
      }
    })
    p_root(gen, rows, 1)
  }
  let first = mk(lists[0])
  let a = LiveTree::mount(0, ha, p_build(sa, first))
  let b = RefLiveTree::mount(0, hb, p_build(sb, first))
  p_check("\{label} mount", a, sa, b, sb)
  for i in 1..<lists.length() {
    let root = mk(lists[i])
    a.reconcile(p_build(sa, root))
    b.reconcile(p_build(sb, root))
    p_check("\{label} list \{i}", a, sa, b, sb)
  }
}

///|
test "parity: realign probe budget boundaries and duplicate keys" {
  let base = Array::makei(200, fn(i) { i })
  for cut in [1, 2, 62, 63, 64, 65, 66, 120, 199] {
    // Replace the first \`cut\` rows (delta = 0), insert \`cut\` rows at the
    // head (delta > 0) and drop \`cut\` head rows (delta < 0).
    let replaced = Array::makei(cut, fn(i) { 1000 + i })
    replaced.append(base[cut:].to_owned())
    let inserted = Array::makei(cut, fn(i) { 2000 + i })
    inserted.append(base)
    let dropped = base[cut:].to_owned()
    // Head row moved behind a suffix: probe must stop at the moved key.
    let moved = base[1:].to_owned()
    moved.insert((cut - 1).min(moved.length()), 0)
    p_run_lists("cut=\{cut}", [
      base, replaced, base, inserted, base, dropped, base, moved, base,
    ])
  }
  // Duplicate and unkeyed rows around the edit window.
  p_run_lists("dups", [
    [1, 2, 3, 3, 4, 5, 6],
    [9, 2, 3, 3, 4, 5, 6],
    [3, 2, 3, 4, 5, 6, 3],
    [-1, 3, 3, -1, 6, 5, 4],
    [6, -1, -1, 3, 3, 2, 1],
    [1, 1, 1, 1],
    [1, 2, 1, 2, 1],
    [],
    [-1, -1, 4],
  ])
}
