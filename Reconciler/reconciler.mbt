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
  // Lazily allocated: most nodes never bind events, park keep-alive
  // children, or carry controlled props.
  mut events : Map[String, (Ev) -> Unit]?
  mut event_names : Array[String]
  children : Array[LiveNode[Node, Kind, Prop, Ev]]
  mut kept : Map[String, LiveNode[Node, Kind, Prop, Ev]]?
  mut controlled_wanted : Map[String, Prop]?
  mut controlled_actual : Map[String, Prop]?
  mut syncing : Bool
  mut dyn_owner : @Reactive.Owner?
  mut pos_owner : @Reactive.Owner?
  mut position : RowPosition?
  mut row_index : Int32
  mut sibling_count : Int32
  // Index into `LiveTree::pending_patches` of this node's queued patch per
  // dyn-prop slot (`-1` = none). A slot is the first binding position of a
  // key, so repeated keys coalesce exactly like a per-key map would.
  mut pending_slots : Array[Int32]?
  mut last_spec : SpecNode[Node, Kind, Prop, Ev]?
  mut parked : Bool
  mut disposed : Bool
}

///|
priv struct PendingPatchBuf[Node, Kind, Prop, Ev] {
  lives : Array[LiveNode[Node, Kind, Prop, Ev]]
  hnodes : Array[Node]
  keys : Array[String]
  vals : Array[Prop?]
}

///|
fn[Node, Kind, Prop, Ev] PendingPatchBuf::new() -> PendingPatchBuf[
  Node,
  Kind,
  Prop,
  Ev,
] {
  { lives: [], hnodes: [], keys: [], vals: [], }
}

///|
#inline
fn[Node, Kind, Prop, Ev] PendingPatchBuf::is_empty(
  self : PendingPatchBuf[Node, Kind, Prop, Ev],
) -> Bool {
  self.lives.is_empty()
}

///|
#inline
fn[Node, Kind, Prop, Ev] PendingPatchBuf::length(
  self : PendingPatchBuf[Node, Kind, Prop, Ev],
) -> Int32 {
  self.lives.length()
}

///|
fn[Node, Kind, Prop, Ev] PendingPatchBuf::clear(
  self : PendingPatchBuf[Node, Kind, Prop, Ev],
) -> Unit {
  self.lives.clear()
  self.hnodes.clear()
  self.keys.clear()
  self.vals.clear()
}

///|
priv struct FocusRank[Node] {
  node : Node
  tab : Int32
  seq : Int32
}

///|
/// Shared empty `event_names` for nodes without events. Never mutated:
/// `sync_events` installs a fresh array whenever the names change.
let no_event_names : Array[String] = []

///|
#inline
fn[K : Hash + Eq, V] lazy_get(m : Map[K, V]?, k : K) -> V? {
  match m {
    Some(m) => m.get(k)
    None => None
  }
}

///|
#inline
fn[K : Hash + Eq, V] lazy_remove(m : Map[K, V]?, k : K) -> Unit {
  match m {
    Some(m) => m.remove(k)
    None => ()
  }
}

///|
#inline
fn[K, V] lazy_clear(m : Map[K, V]?) -> Unit {
  match m {
    Some(m) => m.clear()
    None => ()
  }
}

///|
#inline
fn[K, V] lazy_is_empty(m : Map[K, V]?) -> Bool {
  match m {
    Some(m) => m.is_empty()
    None => true
  }
}

///|
fn[Node, Kind, Prop, Ev] kept_map(
  live : LiveNode[Node, Kind, Prop, Ev],
) -> Map[String, LiveNode[Node, Kind, Prop, Ev]] {
  match live.kept {
    Some(m) => m
    None => {
      let m = Map([])
      live.kept = Some(m)
      m
    }
  }
}

///|
fn[Node, Kind, Prop, Ev] controlled_wanted_map(
  live : LiveNode[Node, Kind, Prop, Ev],
) -> Map[String, Prop] {
  match live.controlled_wanted {
    Some(m) => m
    None => {
      let m = Map([])
      live.controlled_wanted = Some(m)
      m
    }
  }
}

///|
fn[Node, Kind, Prop, Ev] controlled_actual_map(
  live : LiveNode[Node, Kind, Prop, Ev],
) -> Map[String, Prop] {
  match live.controlled_actual {
    Some(m) => m
    None => {
      let m = Map([])
      live.controlled_actual = Some(m)
      m
    }
  }
}

///|
/// Retained mirror tree reconciling `SpecNode` snapshots onto any `ReconcilerHost`.
pub struct LiveTree[Node, Kind, Prop, Ev] {
  priv root_container : Node
  priv host : ReconcilerHost[Node, Kind, Prop, Ev]
  priv graph : @Reactive.Graph
  priv mut in_commit : Bool
  priv mut pending_patches : PendingPatchBuf[Node, Kind, Prop, Ev]
  priv mut pending_scratch : PendingPatchBuf[Node, Kind, Prop, Ev]
  priv refs : Map[String, Node]
  priv live_dense : Array[LiveNode[Node, Kind, Prop, Ev]?]
  priv mut live_sparse : Map[Int32, LiveNode[Node, Kind, Prop, Ev]]?
  priv mut root_live : LiveNode[Node, Kind, Prop, Ev]?
  priv mut focused : Node?
  priv mut disposed : Bool
  // With `auto_flush`: stop flushing after each round of the graph.
  priv mut stop_flush : () -> Unit
  // Second result of the latest `patch_node` call: `true` when it already
  // placed the node (remount / materialize / elide). Kept here instead of a
  // returned tuple so patching a node allocates nothing.
  priv mut patch_positioned : Bool
  priv mut frame_mutations : Int32
}

///|
/// Mount a new `LiveTree` into `root_container` with the initial `spec`.
/// With `auto_flush` the reactive `dyn_props` that one change (or batch) touches are
/// written in one commit, at once. Set `auto_flush=false` to coalesce them into
/// `flush_patches()` per display frame.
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
    in_commit: false,
    pending_patches: PendingPatchBuf::new(),
    pending_scratch: PendingPatchBuf::new(),
    refs: Map([]),
    live_dense: [],
    live_sparse: None,
    root_live: None,
    focused: None,
    disposed: false,
    stop_flush: () => (),
    patch_positioned: false,
    frame_mutations: 0,
  }
  if auto_flush {
    tree.stop_flush = g.on_schedule(() => {
      if tree.has_pending_patches() {
        ignore(tree.flush_patches())
      }
    })
  }
  tree.in_commit = true
  defer {
    tree.in_commit = false
  }
  (tree.host.begin_commit)()
  defer (tree.host.end_commit)()
  let live = mount_node(tree, root_container, None, spec, 0, 1)
  tree.root_live = Some(live)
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
  self.frame_mutations = 0
  let outer_commit = self.in_commit
  if !outer_commit {
    self.in_commit = true
  }
  defer (if !outer_commit { self.in_commit = false })
  if !outer_commit {
    (self.host.begin_commit)()
  }
  defer (if !outer_commit { (self.host.end_commit)() })
  ignore(drain_pending_patches(self))
  match self.root_live {
    Some(old) => {
      let next = patch_node(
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
      let live = mount_node(self, self.root_container, None, spec, 0, 1)
      self.root_live = Some(live)
    }
  }
}

///|
/// Return `true` when queued reactive `dyn_props` patches are waiting for `flush_patches()`.
#inline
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
    self.frame_mutations = 0
    return 0
  }
  self.frame_mutations = 0
  let outer_commit = self.in_commit
  if !outer_commit {
    self.in_commit = true
  }
  defer (if !outer_commit { self.in_commit = false })
  if !outer_commit {
    (self.host.begin_commit)()
  }
  defer (if !outer_commit { (self.host.end_commit)() })
  drain_pending_patches(self)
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
  match lazy_get(live.events, event_name) {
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
  let positive : Array[FocusRank[Node]] = []
  let natural : Array[Node] = []
  let mut seq : Int32 = 0
  fn walk(live : LiveNode[Node, Kind, Prop, Ev]) {
    if live.parked || live.disposed {
      return
    }
    match (live.host_node, live.tab_index) {
      (Some(hnode), Some(ti)) if ti > 0 => {
        positive.push({ node: hnode, tab: ti, seq, })
        seq += 1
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
  if positive.is_empty() {
    return natural
  }
  positive.sort_by(fn(a, b) {
    if a.tab != b.tab {
      a.tab.compare(b.tab)
    } else {
      a.seq.compare(b.seq)
    }
  })
  let out : Array[Node] = Array(capacity=positive.length() + natural.length())
  for item in positive {
    out.push(item.node)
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
#locals(on_event)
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
  controlled_actual_map(live)[prop_key] = actual_val
  on_event()
  if live.disposed || live.parked {
    return
  }
  match lazy_get(live.controlled_wanted, prop_key) {
    Some(wanted) =>
      if lazy_get(live.controlled_actual, prop_key) != Some(wanted) {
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
        self.frame_mutations += 1
        controlled_actual_map(live)[prop_key] = wanted
        live.props[prop_key] = wanted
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
  (self.stop_flush)()
  for live in self.pending_patches.lives {
    clear_pending_slots(live)
  }
  self.pending_patches.clear()
  let outer_commit = self.in_commit
  if !outer_commit {
    self.in_commit = true
  }
  defer {
    self.live_dense.clear()
    lazy_clear(self.live_sparse)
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
      unmount_node(self, self.root_container, live)
    }
    None => ()
  }
}

///|
const DENSE_ID_LIMIT : Int32 = 4096

///|
fn[Node, Kind, Prop, Ev] index_host_node(
  tree : LiveTree[Node, Kind, Prop, Ev],
  live : LiveNode[Node, Kind, Prop, Ev],
  hnode : Node,
) -> Unit {
  match tree.host.node_id {
    Some(id_fn) => {
      let id = id_fn(hnode)
      let cur = tree.live_dense.length()
      if id >= 0 && id < DENSE_ID_LIMIT && (id < 256 || id <= cur * 4 + 256) {
        if id >= cur {
          let double_cap = if cur > 0 { cur * 2 } else { 16 }
          let mut target = if id + 1 > double_cap { id + 1 } else { double_cap }
          if target > DENSE_ID_LIMIT {
            target = DENSE_ID_LIMIT
          }
          while tree.live_dense.length() < target {
            tree.live_dense.push(None)
          }
        }
        tree.live_dense[id] = Some(live)
      } else {
        let sparse = match tree.live_sparse {
          Some(m) => m
          None => {
            let m : Map[Int32, LiveNode[Node, Kind, Prop, Ev]] = Map([])
            tree.live_sparse = Some(m)
            m
          }
        }
        sparse[id] = live
      }
    }
    None => ()
  }
}

///|
fn[Node, Kind, Prop, Ev] unindex_host_node(
  tree : LiveTree[Node, Kind, Prop, Ev],
  hnode : Node,
) -> Unit {
  if tree.disposed {
    return
  }
  match tree.host.node_id {
    Some(id_fn) => {
      let id = id_fn(hnode)
      if id >= 0 && id < tree.live_dense.length() {
        tree.live_dense[id] = None
      } else {
        lazy_remove(tree.live_sparse, id)
      }
    }
    None => ()
  }
}

///|
fn[Node : Eq, Kind, Prop, Ev] lookup_live_by_host(
  tree : LiveTree[Node, Kind, Prop, Ev],
  target : Node,
) -> LiveNode[Node, Kind, Prop, Ev]? {
  match tree.host.node_id {
    Some(id_fn) => {
      let id = id_fn(target)
      let found = if id >= 0 && id < tree.live_dense.length() {
        tree.live_dense[id]
      } else {
        lazy_get(tree.live_sparse, id)
      }
      match found {
        Some(live) if !live.disposed && live.host_node == Some(target) =>
          Some(live)
        _ => None
      }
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
        tree.frame_mutations += 1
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
  match live.pos_owner {
    Some(owner) => owner.park()
    None => ()
  }
  for c in live.children {
    park_owners_recursive(c)
  }
  if live.kept is Some(kept) {
    for _, k in kept {
      park_owners_recursive(k)
    }
  }
}

///|
fn[Node, Kind, Prop, Ev] unpark_owners_recursive(
  live : LiveNode[Node, Kind, Prop, Ev],
) -> Unit {
  live.parked = false
  match live.pos_owner {
    Some(owner) => owner.unpark()
    None => ()
  }
  for c in live.children {
    unpark_owners_recursive(c)
  }
}

///|
/// Resume dyn-prop owners left parked by `park_owners_recursive` whose
/// revive patch took a `physical_equal` fast path (reused `SpecNode`
/// object) and therefore skipped the dispose+rebind in `patch_node`.
/// Called only after revive patching completes: owners that were rebound
/// are fresh and clean (unpark is a no-op flush), while fast-pathed owners
/// flush the updates deferred while parked with their (still current)
/// closure. Stale closures of rebound nodes were already disposed during
/// patching, so they never flush.
fn[Node, Kind, Prop, Ev] resume_dyn_owners_recursive(
  live : LiveNode[Node, Kind, Prop, Ev],
) -> Unit {
  match live.dyn_owner {
    Some(owner) => owner.unpark()
    None => ()
  }
  for c in live.children {
    resume_dyn_owners_recursive(c)
  }
}

///|
fn[Node, Kind, Prop, Ev] count_kept_recursive(
  live : LiveNode[Node, Kind, Prop, Ev],
) -> Int32 {
  guard live.kept is Some(kept) else {
    let mut total = 0
    for c in live.children {
      total += count_kept_recursive(c)
    }
    return total
  }
  let mut total = kept.length()
  for c in live.children {
    total += count_kept_recursive(c)
  }
  for _, k in kept {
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
  match lazy_get(live.kept, key) {
    Some(parked) => {
      lazy_remove(live.kept, key)
      destroy_parked_subtree(tree, parked)
      count += 1
    }
    None => ()
  }
  for c in live.children {
    count += evict_kept_recursive(tree, c, key)
  }
  // Parked subtrees are not reachable via `children`, but `kept_count`
  // counts them (including kept entries nested inside parked subtrees),
  // so eviction must search parked subtrees too.
  if live.kept is Some(kept) {
    for _, k in kept {
      count += evict_kept_recursive(tree, k, key)
    }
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
  live.last_spec = None
  clear_pending_slots(live)
  run_mount_cleanup(live)
  dispose_dyn_owner(live)
  dispose_pos_owner(live)
  if live.kept is Some(kept) {
    for _, k in kept {
      destroy_parked_subtree(tree, k)
    }
    kept.clear()
  }
  for c in live.children {
    destroy_parked_subtree(tree, c)
  }
  live.children.clear()
  match live.host_node {
    Some(hnode) => {
      unindex_host_node(tree, hnode)
      (tree.host.destroy)(hnode)
      tree.frame_mutations += 1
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
      tree.frame_mutations += 1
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
fn[Node : Eq, Kind, Prop, Ev] park_into_kept(
  tree : LiveTree[Node, Kind, Prop, Ev],
  parent_host : Node,
  parent_live : LiveNode[Node, Kind, Prop, Ev],
  k : String,
  old_c : LiveNode[Node, Kind, Prop, Ev],
) -> Unit {
  match lazy_get(parent_live.kept, k) {
    Some(prev) => {
      lazy_remove(parent_live.kept, k)
      destroy_parked_subtree(tree, prev)
    }
    None => ()
  }
  park_live_node(tree, parent_host, old_c)
  kept_map(parent_live)[k] = old_c
}

///|
fn[Node, Kind, Prop : Eq, Ev] apply_single_dyn_patch(
  tree : LiveTree[Node, Kind, Prop, Ev],
  live : LiveNode[Node, Kind, Prop, Ev],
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
        controlled_wanted_map(live)[key] = v
      }
      let prop_changed = match live.props.get(key) {
        Some(prev) => prev != v
        None => true
      }
      let needs_write = if is_ctrl {
        prop_changed ||
        (match lazy_get(live.controlled_actual, key) {
          Some(prev) => prev != v
          None => true
        })
      } else {
        prop_changed
      }
      if needs_write {
        live.props[key] = v
        if is_ctrl {
          controlled_actual_map(live)[key] = v
        }
        live.syncing = true
        defer {
          live.syncing = false
        }
        (tree.host.set_prop)(hnode, key, v)
        tree.frame_mutations += 1
        true
      } else {
        false
      }
    }
    None =>
      if live.props.contains(key) {
        live.props.remove(key)
        lazy_remove(live.controlled_wanted, key)
        lazy_remove(live.controlled_actual, key)
        (tree.host.remove_prop)(hnode, key)
        tree.frame_mutations += 1
        true
      } else {
        lazy_remove(live.controlled_wanted, key)
        lazy_remove(live.controlled_actual, key)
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
  let snap = tree.pending_patches
  tree.pending_patches = tree.pending_scratch
  tree.pending_patches.clear()
  let n = snap.length()
  for i in 0..<n {
    clear_pending_slots(snap.lives[i])
  }
  let mut applied = 0
  for i in 0..<n {
    if apply_single_dyn_patch(
        tree,
        snap.lives[i],
        snap.hnodes[i],
        snap.keys[i],
        snap.vals[i],
      ) {
      applied += 1
    }
  }
  snap.clear()
  tree.pending_scratch = snap
  applied
}

///|
fn[Node, Kind, Prop, Ev] clear_pending_slots(
  live : LiveNode[Node, Kind, Prop, Ev],
) -> Unit {
  match live.pending_slots {
    Some(a) => a.fill(-1)
    None => ()
  }
}

///|
fn[Node, Kind, Prop, Ev] enqueue_dyn_patch(
  tree : LiveTree[Node, Kind, Prop, Ev],
  live : LiveNode[Node, Kind, Prop, Ev],
  hnode : Node,
  key : String,
  slot : Int32,
  val : Prop?,
) -> Unit {
  let slots = match live.pending_slots {
    Some(a) if slot < a.length() => a
    prev => {
      let old_len = match prev {
        Some(p) => p.length()
        None => 0
      }
      let a = Array::make(
        @ReconcilerKernel.pending_slot_capacity(slot, old_len),
        -1,
      )
      if prev is Some(p) {
        for i, v in p {
          a[i] = v
        }
      }
      live.pending_slots = Some(a)
      a
    }
  }
  let idx = slots[slot]
  if idx >= 0 {
    // Coalesce: the queued entry belongs to this node and key.
    tree.pending_patches.hnodes[idx] = hnode
    tree.pending_patches.vals[idx] = val
  } else {
    slots[slot] = tree.pending_patches.length()
    tree.pending_patches.lives.push(live)
    tree.pending_patches.hnodes.push(hnode)
    tree.pending_patches.keys.push(key)
    tree.pending_patches.vals.push(val)
  }
}

///|
fn[Node, Kind, Prop : Eq, Ev] bind_dyn_props(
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
    for i, pair in dyn_props {
      let key = pair.0
      let compute = pair.1
      let mut slot = i
      if i > 0 {
        for j in 0..<i {
          if dyn_props[j].0 == key {
            slot = j
            break
          }
        }
      }
      ignore(
        tree.graph.render_effect(fn() {
          if live.disposed || live.parked {
            return
          }
          let next_val = compute()
          if tree.in_commit {
            ignore(apply_single_dyn_patch(tree, live, hnode, key, next_val))
          } else {
            enqueue_dyn_patch(tree, live, hnode, key, slot, next_val)
          }
        }),
      )
    }
  })
  live.dyn_owner = Some(owner)
}

///|

///|
fn[Node, Kind, Prop : Eq, Ev] apply_props_diff(
  tree : LiveTree[Node, Kind, Prop, Ev],
  live : LiveNode[Node, Kind, Prop, Ev],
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
      controlled_wanted_map(live)[k] = v
    }
    let prop_changed = match live.props.get(k) {
      Some(prev) => prev != v
      None => true
    }
    let needs_write = if is_ctrl {
      prop_changed ||
      (match lazy_get(live.controlled_actual, k) {
        Some(prev) => prev != v
        None => true
      })
    } else {
      prop_changed
    }
    if needs_write {
      live.props[k] = v
      if is_ctrl {
        controlled_actual_map(live)[k] = v
      }
      live.syncing = true
      defer {
        live.syncing = false
      }
      (tree.host.set_prop)(hnode, k, v)
      tree.frame_mutations += 1
    }
  }
  if !had_props {
    return
  }
  if next_props.length() <= 1 &&
    next_dyn_props.is_empty() &&
    live.props.length() == next_props.length() {
    return
  }
  if next_props.length() + next_dyn_props.length() <= 8 &&
    props_covered_by(live.props, next_props, next_dyn_props) {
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
        lazy_remove(live.controlled_wanted, k)
        lazy_remove(live.controlled_actual, k)
        (tree.host.remove_prop)(hnode, k)
        tree.frame_mutations += 1
      }
    None => ()
  }
}

///|
/// `true` when every key of `props` is named by `next_props` or
/// `next_dyn_props`, i.e. the removal scan of `apply_props_diff` would find
/// nothing. Counts the distinct listed keys present in `props` (no iterator
/// over the map, no allocation); only used for short lists.
fn[Prop] props_covered_by(
  props : Map[String, Prop],
  next_props : ArrayView[(String, Prop)],
  next_dyn_props : ArrayView[(String, () -> Prop?)],
) -> Bool {
  let total = props.length()
  if total > next_props.length() + next_dyn_props.length() {
    return false
  }
  let mut covered = 0
  for i in 0..<next_props.length() {
    let k = next_props[i].0
    let mut dup = false
    for j in 0..<i {
      if next_props[j].0 == k {
        dup = true
        break
      }
    }
    if !dup {
      // Every key in `next_props` was just written into `props` above.
      covered += 1
    }
  }
  for i in 0..<next_dyn_props.length() {
    let k = next_dyn_props[i].0
    let mut dup = false
    for j in 0..<next_props.length() {
      if next_props[j].0 == k {
        dup = true
        break
      }
    }
    if !dup {
      for j in 0..<i {
        if next_dyn_props[j].0 == k {
          dup = true
          break
        }
      }
    }
    if !dup && props.contains(k) {
      covered += 1
    }
  }
  covered == total
}

///|
fn[Node, Kind, Prop, Ev] sync_events(
  tree : LiveTree[Node, Kind, Prop, Ev],
  live : LiveNode[Node, Kind, Prop, Ev],
  next_events : ArrayView[(String, (Ev) -> Unit)],
  force_host : Bool,
) -> Unit {
  let next_len = next_events.length()
  if next_len == 0 && live.event_names.is_empty() {
    if force_host {
      match live.host_node {
        Some(hnode) => {
          (tree.host.set_events)(hnode, next_events)
          tree.frame_mutations += 1
        }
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
    // `next_len > 0` here, so the names (and the table) were installed before.
    let events = live.events.unwrap()
    for pair in next_events {
      events[pair.0] = pair.1
    }
    if force_host {
      match live.host_node {
        Some(hnode) => {
          (tree.host.set_events)(hnode, next_events)
          tree.frame_mutations += 1
        }
        None => ()
      }
    }
    return
  }
  lazy_clear(live.events)
  if next_len == 0 {
    live.event_names = no_event_names
  } else {
    let events = match live.events {
      Some(m) => m
      None => {
        let m = Map([])
        live.events = Some(m)
        m
      }
    }
    let names = Array(capacity=next_len)
    for pair in next_events {
      events[pair.0] = pair.1
      names.push(pair.0)
    }
    live.event_names = names
  }
  match live.host_node {
    Some(hnode) => {
      (tree.host.set_events)(hnode, next_events)
      tree.frame_mutations += 1
    }
    None => ()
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
  tree.frame_mutations += 1
  match slot {
    Some(s) => (tree.host.insert_slot)(parent_host, s, child, anchor)
    None => (tree.host.insert_before)(parent_host, child, anchor)
  }
}

///|
/// Return `true` only when the host permits eliding `spec` and `spec` carries
/// no host-node-bound metadata (`ref_name`, `tab_index`, `on_mount`, `slot`,
/// or `portal_target`) that would be silently dropped if no host node were
/// materialized.
fn[Node, Kind, Prop, Ev] is_spec_virtual(
  tree : LiveTree[Node, Kind, Prop, Ev],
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
fn[Node : Eq, Kind, Prop : Eq, Ev] mount_node(
  tree : LiveTree[Node, Kind, Prop, Ev],
  parent_host : Node,
  anchor : Node?,
  spec : SpecNode[Node, Kind, Prop, Ev],
  row_index : Int32,
  sibling_count : Int32,
) -> LiveNode[Node, Kind, Prop, Ev] {
  let effective_parent = match spec.portal_target {
    Some(pt) => pt
    None => parent_host
  }
  let effective_anchor = match spec.portal_target {
    Some(_) => None
    None => anchor
  }
  let virtual_elided = is_spec_virtual(tree, spec)
  let host_node : Node? = if virtual_elided {
    None
  } else {
    tree.frame_mutations += 1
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
    props: Map([], capacity=spec.props.length() + spec.dyn_props.length()),
    events: None,
    event_names: no_event_names,
    children: Array(capacity=spec.children.length()),
    kept: None,
    controlled_wanted: None,
    controlled_actual: None,
    syncing: false,
    dyn_owner: None,
    pos_owner: None,
    position: None,
    row_index,
    sibling_count,
    pending_slots: None,
    last_spec: Some(spec),
    parked: false,
    disposed: false,
  }
  let mut inserted = false
  let mut mounted_ok = false
  defer (if !mounted_ok {
    live.disposed = true
    dispose_dyn_owner(live)
    dispose_pos_owner(live)
    match live.host_node {
      Some(hnode) => {
        if tree.focused == Some(hnode) {
          (tree.host.blur)(hnode)
          tree.focused = None
        }
        unregister_ref(tree, live.ref_name, Some(hnode))
        unindex_host_node(tree, hnode)
        for c in live.children {
          unmount_node(tree, hnode, c)
        }
        live.children.clear()
        if inserted {
          (tree.host.remove)(effective_parent, hnode)
        }
        (tree.host.destroy)(hnode)
      }
      None => {
        for c in live.children {
          unmount_node(tree, effective_parent, c)
        }
        live.children.clear()
      }
    }
  })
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
        let child_live = mount_node(
          tree,
          hnode,
          None,
          child_spec,
          i,
          child_count,
        )
        live.children.push(child_live)
      }
      insert_node_in_host(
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
        let child_live = mount_node(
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
fn[Node : Eq, Kind, Prop, Ev] unmount_node(
  tree : LiveTree[Node, Kind, Prop, Ev],
  parent_host : Node,
  live : LiveNode[Node, Kind, Prop, Ev],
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
      tree.frame_mutations += 1
      tree.focused = None
    }
    _ => ()
  }
  unregister_ref(tree, live.ref_name, live.host_node)
  live.disposed = true
  live.last_spec = None
  clear_pending_slots(live)
  run_mount_cleanup(live)
  dispose_dyn_owner(live)
  dispose_pos_owner(live)
  if live.kept is Some(kept) {
    for _, k in kept {
      destroy_parked_subtree(tree, k)
    }
    kept.clear()
  }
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
        (!lazy_is_empty(live.events) || !live.event_names.is_empty()) {
        lazy_clear(live.events)
        live.event_names = no_event_names
        (tree.host.set_events)(hnode, [][:])
        tree.frame_mutations += 1
      } else {
        lazy_clear(live.events)
        live.event_names = no_event_names
      }
      unindex_host_node(tree, hnode)
      for c in live.children {
        unmount_node(tree, hnode, c, retired=node_retired)
      }
      live.children.clear()
      if !node_retired {
        (tree.host.remove)(effective_parent, hnode)
        (tree.host.destroy)(hnode)
        tree.frame_mutations += 1
      }
    }
    None => {
      lazy_clear(live.events)
      live.event_names = no_event_names
      for c in live.children {
        unmount_node(tree, effective_parent, c, retired=effective_retired)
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
        tree.frame_mutations += 1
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
  in_place : Bool,
  row_index : Int32,
  sibling_count : Int32,
) -> LiveNode[Node, Kind, Prop, Ev] {
  if lazy_is_empty(old.controlled_wanted) {
    match old.last_spec {
      Some(prev_spec) if physical_equal(prev_spec, next) => {
        tree.patch_positioned = false
        return old
      }
      _ => ()
    }
  }
  old.keep_alive = next.keep_alive
  old.tab_index = next.tab_index
  if old.kind != next.kind ||
    old.slot != next.slot ||
    old.portal_target != next.portal_target {
    unmount_node(tree, parent_host, old)
    let mounted = mount_node(
      tree, parent_host, anchor, next, row_index, sibling_count,
    )
    tree.patch_positioned = true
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
  let next_virtual = is_spec_virtual(tree, next)
  let old_virtual = old.host_node is None

  if old_virtual && !next_virtual {
    // In-place materialization: create host node and reparent existing children without destroying them!
    old.row_index = row_index
    old.sibling_count = sibling_count
    let hnode = (tree.host.create)(next.kind)
    tree.frame_mutations += 1
    let insert_anchor = if in_place {
      match first_host_node(old) {
        Some(n) => Some(n)
        None => effective_anchor
      }
    } else {
      effective_anchor
    }
    old.host_node = Some(hnode)
    index_host_node(tree, old, hnode)
    old.ref_name = next.ref_name
    register_ref(tree, old.ref_name, Some(hnode))
    dispose_dyn_owner(old)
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
    old.last_spec = Some(next)
    tree.patch_positioned = true
    return old
  }

  if !old_virtual && next_virtual {
    // In-place elision: reparent existing children out to `effective_parent`, then retire or destroy the wrapper node!
    let hnode = old.host_node.unwrap()
    unregister_ref(tree, old.ref_name, Some(hnode))
    old.ref_name = next.ref_name
    let reparent_anchor = if in_place { Some(hnode) } else { effective_anchor }
    reparent_live_children(
      tree,
      hnode,
      effective_parent,
      old.children,
      reparent_anchor,
    )
    // Only blur if the wrapper itself held focus (children remain mounted!).
    if tree.focused == Some(hnode) {
      (tree.host.blur)(hnode)
      tree.frame_mutations += 1
      tree.focused = None
    }
    run_mount_cleanup(old)
    dispose_dyn_owner(old)
    clear_pending_slots(old)
    old.props.clear()
    let had_events = !lazy_is_empty(old.events) || !old.event_names.is_empty()
    lazy_clear(old.events)
    old.event_names = no_event_names
    lazy_clear(old.controlled_wanted)
    lazy_clear(old.controlled_actual)
    unindex_host_node(tree, hnode)
    old.host_node = None
    let node_retired = match tree.host.will_unmount {
      Some(hook) => hook(hnode)
      None => false
    }
    if node_retired {
      if had_events {
        (tree.host.set_events)(hnode, [][:])
        tree.frame_mutations += 1
      }
    } else {
      (tree.host.remove)(effective_parent, hnode)
      (tree.host.destroy)(hnode)
      tree.frame_mutations += 1
    }
    reconcile_children(
      tree,
      effective_parent,
      effective_anchor,
      old,
      next.children[:],
    )
    old.last_spec = Some(next)
    tree.patch_positioned = true
    return old
  }

  match old.host_node {
    Some(hnode) => {
      if old.ref_name != next.ref_name {
        unregister_ref(tree, old.ref_name, Some(hnode))
        old.ref_name = next.ref_name
        register_ref(tree, old.ref_name, Some(hnode))
      }
      if old.dyn_owner is Some(_) {
        dispose_dyn_owner(old)
      }
      apply_props_diff(tree, old, next.props[:], next.dyn_props[:])
      if !next.dyn_props.is_empty() {
        bind_dyn_props(tree, old, next.dyn_props[:])
      }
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
  old.last_spec = Some(next)
  tree.patch_positioned = false
  old
}

///|
fn[Node : Eq, Kind : Eq, Prop : Eq, Ev] revive_kept_node(
  tree : LiveTree[Node, Kind, Prop, Ev],
  parent_host : Node,
  cur_anchor : Node?,
  parked : LiveNode[Node, Kind, Prop, Ev],
  spec : SpecNode[Node, Kind, Prop, Ev],
  row_index : Int32,
  sibling_count : Int32,
) -> LiveNode[Node, Kind, Prop, Ev] {
  if parked.kind != spec.kind ||
    parked.slot != spec.slot ||
    parked.portal_target != spec.portal_target {
    destroy_parked_subtree(tree, parked)
    return mount_node(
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
  let next_virtual = is_spec_virtual(tree, spec)
  match (parked.host_node, next_virtual) {
    (Some(hnode), true) => {
      // Revived materialized node elides immediately: reparent children out without attaching `hnode` first.
      parked.keep_alive = spec.keep_alive
      parked.tab_index = spec.tab_index
      parked.ref_name = spec.ref_name
      reparent_live_children(
        tree,
        hnode,
        effective_parent,
        parked.children,
        effective_anchor,
      )
      attach_nested_portals(tree, parked)
      unpark_owners_recursive(parked)
      if tree.focused == Some(hnode) {
        (tree.host.blur)(hnode)
        tree.focused = None
      }
      run_mount_cleanup(parked)
      dispose_dyn_owner(parked)
      clear_pending_slots(parked)
      parked.props.clear()
      lazy_clear(parked.events)
      parked.event_names = no_event_names
      lazy_clear(parked.controlled_wanted)
      lazy_clear(parked.controlled_actual)
      unindex_host_node(tree, hnode)
      (tree.host.destroy)(hnode)
      tree.frame_mutations += 1
      parked.host_node = None
      reconcile_children(
        tree,
        effective_parent,
        effective_anchor,
        parked,
        spec.children[:],
      )
      for c in parked.children {
        register_refs_recursive(tree, c)
      }
      parked.last_spec = Some(spec)
      resume_dyn_owners_recursive(parked)
      parked
    }
    (None, false) => {
      // Revived virtual node materializes immediately without attaching children to `effective_parent` first.
      parked.keep_alive = spec.keep_alive
      parked.tab_index = spec.tab_index
      parked.row_index = row_index
      parked.sibling_count = sibling_count
      unpark_owners_recursive(parked)
      let hnode = (tree.host.create)(spec.kind)
      tree.frame_mutations += 1
      parked.host_node = Some(hnode)
      index_host_node(tree, parked, hnode)
      parked.ref_name = spec.ref_name
      register_ref(tree, parked.ref_name, Some(hnode))
      dispose_dyn_owner(parked)
      apply_props_diff(tree, parked, spec.props[:], spec.dyn_props[:])
      bind_dyn_props(tree, parked, spec.dyn_props[:])
      sync_events(tree, parked, spec.events[:], true)
      for c in parked.children {
        attach_physical(tree, hnode, c, None)
      }
      insert_node_in_host(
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
      reconcile_children(tree, hnode, None, parked, spec.children[:])
      for c in parked.children {
        register_refs_recursive(tree, c)
      }
      parked.last_spec = Some(spec)
      resume_dyn_owners_recursive(parked)
      parked
    }
    _ => {
      attach_physical(tree, parent_host, parked, cur_anchor)
      if parked.ref_name == spec.ref_name {
        register_ref(tree, parked.ref_name, parked.host_node)
      }
      unpark_owners_recursive(parked)
      let patched = patch_node(
        tree, parent_host, cur_anchor, parked, spec, true, row_index, sibling_count,
      )
      register_refs_recursive(tree, patched)
      resume_dyn_owners_recursive(patched)
      patched
    }
  }
}

///|
const REALIGN_BUDGET : Int32 = 64

///|
fn[Node, Kind, Prop, Ev] sync_row_positions(
  tree : LiveTree[Node, Kind, Prop, Ev],
  children : Array[LiveNode[Node, Kind, Prop, Ev]],
  next_len : Int32,
) -> Unit {
  let mut any_pos_changed = false
  for i, child in children {
    if @ReconcilerKernel.row_position_stale(
        child.row_index,
        i,
        child.sibling_count,
        next_len,
      ) {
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
/// Anchor for the sibling placed before `settled`: its first host node, or
/// `cur` when it renders none here (portals, empty virtual nodes).
#inline
fn[Node, Kind, Prop, Ev] anchor_before(
  settled : LiveNode[Node, Kind, Prop, Ev],
  cur : Node?,
) -> Node? {
  if settled.portal_target is None {
    match first_host_node(settled) {
      Some(n) => return Some(n)
      None => ()
    }
  }
  cur
}

///|
/// Patch `next_specs[from..<to]` right-to-left in place against
/// `children[old_from + (j - from)]`, storing settled nodes back at the same offset.
fn[Node : Eq, Kind : Eq, Prop : Eq, Ev] patch_kept_run_inplace_at(
  tree : LiveTree[Node, Kind, Prop, Ev],
  parent_host : Node,
  anchor : Node?,
  children : Array[LiveNode[Node, Kind, Prop, Ev]],
  old_from : Int32,
  next_specs : ArrayView[SpecNode[Node, Kind, Prop, Ev]],
  from : Int32,
  to : Int32,
  next_len : Int32,
) -> Node? {
  let mut cur_anchor = anchor
  for j = to - 1; j >= from; j = j - 1 {
    let idx = old_from + (j - from)
    let settled = patch_node(
      tree,
      parent_host,
      cur_anchor,
      children[idx],
      next_specs[j],
      true,
      j,
      next_len,
    )
    children[idx] = settled
    cur_anchor = anchor_before(settled, cur_anchor)
  }
  cur_anchor
}

///|
/// Whether `next` may stand for `old` where the two lists agree. A key says so;
/// without one the kind has to: a button added after a text field must not
/// take the field's place, which would end the edit in it.
fn[Node, Kind : Eq, Prop, Ev] same_child(
  old : LiveNode[Node, Kind, Prop, Ev],
  next : SpecNode[Node, Kind, Prop, Ev],
) -> Bool {
  old.key == next.key && (old.key is Some(_) || old.kind == next.kind)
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
        Some(k) if old_c.keep_alive =>
          park_into_kept(tree, parent_host, parent_live, k, old_c)
        _ => unmount_node(tree, parent_host, old_c)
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
      if !lazy_is_empty(c.controlled_wanted) {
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
      if same_child(old_children[old_start], next_specs[new_start]) {
        old_start += 1
        new_start += 1
      } else {
        head_done = true
        // Realign probe: when front mismatches before tail finishes, probe up to REALIGN_BUDGET
        // steps ahead at the length delta to snap the edit window without scanning the tail backwards.
        if !tail_done {
          let rem_old = old_end - old_start
          let rem_new = new_end - new_start
          let delta = rem_new - rem_old
          // Probe `a` pairs old index `oi` with new index `oi + off` (the same
          // offset for every probe) and succeeds when the keys agree on all of
          // `[oi, old_end)`. The first success is therefore just past the last
          // disagreeing old index: one backward scan instead of re-matching the
          // whole suffix for each of up to REALIGN_BUDGET probes.
          let (oi_lo, limit) = if delta >= 0 {
            (
              old_start,
              if rem_old < REALIGN_BUDGET {
                rem_old
              } else {
                REALIGN_BUDGET
              },
            )
          } else {
            (
              old_start - delta,
              if rem_new < REALIGN_BUDGET {
                rem_new
              } else {
                REALIGN_BUDGET
              },
            )
          }
          let off = @ReconcilerKernel.realign_tail_offset(old_end, new_end)
          let mut oi = old_end
          while oi > oi_lo &&
                same_child(old_children[oi - 1], next_specs[oi - 1 + off]) {
            oi -= 1
          }
          if oi < old_end && oi - oi_lo < limit && oi + off < new_end {
            old_end = oi
            new_end = oi + off
            tail_done = true
          }
        }
      }
    } else if !tail_done {
      let tail = old_children[old_end - 1]
      let dup_conflict = match tail.key {
        Some(_) => old_children[old_start].key == tail.key
        None => false
      }
      if !dup_conflict && same_child(tail, next_specs[new_end - 1]) {
        // Children without keys go by their place from the front, so one added
        // at the end is the new one. Only what the front leaves is matched here.
        if tail.key is Some(_) || head_done {
          old_end -= 1
          new_end -= 1
        }
      } else {
        tail_done = true
      }
    }
    check_head = !check_head
  }

  let diff_case = @ReconcilerKernel.diff_case_code(
    old_start, old_end, new_start, new_end,
  )

  // Case 1: Steady-state 1-to-1 key match (empty edit window, zero temp allocations).
  if diff_case == 0 {
    let mut cur_anchor = tail_anchor
    for j = next_len - 1; j >= 0; j = j - 1 {
      let settled = patch_node(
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
      cur_anchor = anchor_before(settled, cur_anchor)
    }
    return
  }

  // Case 2: Pure insertion window (in-place growth/shift, zero next_live, zero hash map, zero LIS).
  if diff_case == 1 {
    let ins = new_end - new_start
    if old_len > 0 {
      let dummy = old_children[0]
      for _ in 0..<ins {
        old_children.push(dummy)
      }
      if old_end < old_len {
        for k = old_len - 1; k >= old_end; k = k - 1 {
          old_children[k + ins] = old_children[k]
        }
      }
      let mut cur_anchor = tail_anchor
      // Patch suffix [new_end ..< next_len]
      cur_anchor = patch_kept_run_inplace_at(
        tree, parent_host, cur_anchor, old_children, new_end, next_specs, new_end,
        next_len, next_len,
      )
      // Mount or revive newly inserted window [new_start ..< new_end]
      for j = new_end - 1; j >= new_start; j = j - 1 {
        let spec = next_specs[j]
        let settled = match spec.key {
          Some(k) =>
            match lazy_get(parent_live.kept, k) {
              Some(parked) => {
                lazy_remove(parent_live.kept, k)
                revive_kept_node(
                  tree, parent_host, cur_anchor, parked, spec, j, next_len,
                )
              }
              None =>
                mount_node(tree, parent_host, cur_anchor, spec, j, next_len)
            }
          None => mount_node(tree, parent_host, cur_anchor, spec, j, next_len)
        }
        old_children[j] = settled
        cur_anchor = anchor_before(settled, cur_anchor)
      }
      // Patch prefix [0 ..< new_start]
      ignore(
        patch_kept_run_inplace_at(
          tree, parent_host, cur_anchor, old_children, 0, next_specs, 0, new_start,
          next_len,
        ),
      )
    } else {
      // Fresh children population: mount last item first to avoid Option boxing.
      let last_idx = next_len - 1
      let last_spec = next_specs[last_idx]
      let last = match last_spec.key {
        Some(k) =>
          match lazy_get(parent_live.kept, k) {
            Some(parked) => {
              lazy_remove(parent_live.kept, k)
              revive_kept_node(
                tree, parent_host, tail_anchor, parked, last_spec, last_idx, next_len,
              )
            }
            None =>
              mount_node(
                tree, parent_host, tail_anchor, last_spec, last_idx, next_len,
              )
          }
        None =>
          mount_node(
            tree, parent_host, tail_anchor, last_spec, last_idx, next_len,
          )
      }
      for _ in 0..<next_len {
        old_children.push(last)
      }
      let mut cur_anchor = anchor_before(last, tail_anchor)
      for j = next_len - 2; j >= 0; j = j - 1 {
        let spec = next_specs[j]
        let settled = match spec.key {
          Some(k) =>
            match lazy_get(parent_live.kept, k) {
              Some(parked) => {
                lazy_remove(parent_live.kept, k)
                revive_kept_node(
                  tree, parent_host, cur_anchor, parked, spec, j, next_len,
                )
              }
              None =>
                mount_node(tree, parent_host, cur_anchor, spec, j, next_len)
            }
          None => mount_node(tree, parent_host, cur_anchor, spec, j, next_len)
        }
        old_children[j] = settled
        cur_anchor = anchor_before(settled, cur_anchor)
      }
    }
    sync_row_positions(tree, old_children, next_len)
    return
  }

  // Case 3: Pure deletion window (in-place shift + truncate, zero next_live, zero hash map, zero LIS).
  if diff_case == 2 {
    for i = old_start; i < old_end; i = i + 1 {
      let old_c = old_children[i]
      match old_c.key {
        Some(k) if old_c.keep_alive =>
          park_into_kept(tree, parent_host, parent_live, k, old_c)
        _ => unmount_node(tree, parent_host, old_c)
      }
    }
    let del = old_end - old_start
    for k = old_end; k < old_len; k = k + 1 {
      old_children[k - del] = old_children[k]
    }
    old_children.truncate(next_len)
    let mut cur_anchor = tail_anchor
    cur_anchor = patch_kept_run_inplace_at(
      tree, parent_host, cur_anchor, old_children, new_end, next_specs, new_end,
      next_len, next_len,
    )
    ignore(
      patch_kept_run_inplace_at(
        tree, parent_host, cur_anchor, old_children, 0, next_specs, 0, new_start,
        next_len,
      ),
    )
    sync_row_positions(tree, old_children, next_len)
    return
  }

  // Case 4: Local middle edit window [old_start..old_end) -> [new_start..new_end).
  // Index ONLY the local old window preserving FIFO order for duplicate keys.
  let mid_old_len = @ReconcilerKernel.window_len(old_start, old_end)
  let mid_new_len = @ReconcilerKernel.window_len(new_start, new_end)
  let mut keyed_old : Map[String, Int32]? = None
  let mut dup_old : Map[String, Array[Int32]]? = None
  for li = 0; li < mid_old_len; li = li + 1 {
    let i = old_start + li
    match old_children[i].key {
      Some(k) => {
        let km = match keyed_old {
          Some(m) => m
          None => {
            let m : Map[String, Int32] = Map([], capacity=mid_old_len)
            keyed_old = Some(m)
            m
          }
        }
        if km.contains(k) {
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
          km[k] = li
        }
      }
      None => ()
    }
  }
  let mut dup_cursor : Map[String, Int32]? = None
  let used_old = Array::make(mid_old_len, false)
  let matched_old_idx : Array[Int32] = Array::make(mid_new_len, -1)
  let mut revived_kept : Array[LiveNode[Node, Kind, Prop, Ev]?]? = None
  let mut unkeyed_cursor = 0

  for lj = 0; lj < mid_new_len; lj = lj + 1 {
    let spec = next_specs[new_start + lj]
    match spec.key {
      Some(k) => {
        let mut matched_li = -1
        match keyed_old {
          Some(km) =>
            match km.get(k) {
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
          None => ()
        }
        if matched_li >= 0 {
          used_old[matched_li] = true
          matched_old_idx[lj] = old_start + matched_li
        } else {
          match lazy_get(parent_live.kept, k) {
            Some(parked) => {
              lazy_remove(parent_live.kept, k)
              let rk = match revived_kept {
                Some(arr) => arr
                None => {
                  let arr : Array[LiveNode[Node, Kind, Prop, Ev]?] = Array::make(
                    mid_new_len,
                    None,
                  )
                  revived_kept = Some(arr)
                  arr
                }
              }
              rk[lj] = Some(parked)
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
        // The next one of its kind: what was between them has gone.
        let mut li = unkeyed_cursor
        while li < mid_old_len &&
              (used_old[li] || !same_child(old_children[old_start + li], spec)) {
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
          park_into_kept(tree, parent_host, parent_live, k, old_c)
        _ => unmount_node(tree, parent_host, old_c)
      }
    }
  }

  // Monotonic O(mid_new_len) fast path: if all matched old indices strictly increase,
  // every survivor stays in place without allocating LIS auxiliary arrays.
  let mut all_inc = true
  let mut prev_oi = -1
  for v in matched_old_idx {
    if v >= 0 {
      if v <= prev_oi {
        all_inc = false
        break
      }
      prev_oi = v
    }
  }
  let keep_in_place : Array[Bool]? = if all_inc {
    None
  } else {
    Some(@Reactive.longest_increasing_subsequence(matched_old_idx))
  }

  // Walk right-to-left over suffix (in place), local middle window (`mid_settled`), and prefix (in place).
  let mid_settled : Array[LiveNode[Node, Kind, Prop, Ev]?] = Array::make(
    mid_new_len,
    None,
  )
  let mut cur_anchor = tail_anchor
  cur_anchor = patch_kept_run_inplace_at(
    tree, parent_host, cur_anchor, old_children, old_end, next_specs, new_end, next_len,
    next_len,
  )
  for lj = mid_new_len - 1; lj >= 0; lj = lj - 1 {
    let j = new_start + lj
    let spec = next_specs[j]
    let oi = matched_old_idx[lj]
    let settled = if oi >= 0 {
      let stay = match keep_in_place {
        None => true
        Some(mask) => mask[lj]
      }
      let patched = patch_node(
        tree,
        parent_host,
        cur_anchor,
        old_children[oi],
        spec,
        stay,
        j,
        next_len,
      )
      if !stay && !tree.patch_positioned {
        move_live_before(tree, parent_host, patched, cur_anchor)
      }
      patched
    } else {
      let revived = match revived_kept {
        Some(rk) => rk[lj]
        None => None
      }
      match revived {
        Some(parked) =>
          revive_kept_node(
            tree, parent_host, cur_anchor, parked, spec, j, next_len,
          )
        None => mount_node(tree, parent_host, cur_anchor, spec, j, next_len)
      }
    }
    mid_settled[lj] = Some(settled)
    cur_anchor = anchor_before(settled, cur_anchor)
  }
  ignore(
    patch_kept_run_inplace_at(
      tree, parent_host, cur_anchor, old_children, 0, next_specs, 0, new_start, next_len,
    ),
  )

  // Splice `mid_settled` into `old_children` in place replacing `[old_start..old_end)`.
  if mid_new_len > mid_old_len {
    let grow = mid_new_len - mid_old_len
    let dummy = mid_settled[0].unwrap()
    for _ in 0..<grow {
      old_children.push(dummy)
    }
    if old_end < old_len {
      for k = old_len - 1; k >= old_end; k = k - 1 {
        old_children[k + grow] = old_children[k]
      }
    }
    for lj = 0; lj < mid_new_len; lj = lj + 1 {
      old_children[new_start + lj] = mid_settled[lj].unwrap()
    }
  } else if mid_new_len < mid_old_len {
    let shrink = mid_old_len - mid_new_len
    for lj = 0; lj < mid_new_len; lj = lj + 1 {
      old_children[new_start + lj] = mid_settled[lj].unwrap()
    }
    for k = old_end; k < old_len; k = k + 1 {
      old_children[k - shrink] = old_children[k]
    }
    old_children.truncate(next_len)
  } else {
    for lj = 0; lj < mid_new_len; lj = lj + 1 {
      old_children[new_start + lj] = mid_settled[lj].unwrap()
    }
  }
  sync_row_positions(tree, old_children, next_len)
}
