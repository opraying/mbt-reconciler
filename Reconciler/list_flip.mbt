///|
/// Visible-span FLIP preservation (`FlipQuietKind::{QuietReset, QuietDelta}`)
/// and quiet-frame detection (`is_quiet_frame`) for `LiveTree` (`native+js`, zero FFI).

///|
/// Classification of how a keyed list update affects active FLIP animations.
#derive(Eq, Debug)
pub(all) enum FlipQuietKind {
  QuietReset
  QuietDelta
}

///|
/// Classify a list key update from `before_keys` to `after_keys` against the
/// contiguous visible span formed by `showing ∪ before_showing`.
///
/// - Returns `QuietDelta` when every key in the contiguous span `[lo..=hi]`
///   covering `showing ∪ before_showing` appears identically and in order in
///   both `before_keys` and `after_keys`, and none of `mutated_keys` touch it.
/// - Returns `QuietReset` when any key in `showing ∪ before_showing` is added,
///   deleted, reordered, replaced, or listed in `mutated_keys`.
pub fn[K : Eq + Hash] classify_flip_quiet(
  before_keys : ArrayView[K],
  after_keys : ArrayView[K],
  before_showing : ArrayView[K],
  showing : ArrayView[K],
  mutated_keys~ : ArrayView[K] = [],
) -> FlipQuietKind {
  let span_keys : Map[K, Bool] = Map(
    [],
    capacity=before_showing.length() + showing.length(),
  )
  for k in before_showing {
    span_keys.set(k, true)
  }
  for k in showing {
    span_keys.set(k, true)
  }
  if span_keys.is_empty() {
    return QuietDelta
  }

  let mut has_mutated = false
  let mutated_set : Map[K, Bool] = if mutated_keys.is_empty() {
    Map([])
  } else {
    has_mutated = true
    let m : Map[K, Bool] = Map([], capacity=mutated_keys.length())
    for k in mutated_keys {
      if span_keys.contains(k) {
        return QuietReset
      }
      m.set(k, true)
    }
    m
  }

  let found_before : Map[K, Bool] = Map([], capacity=span_keys.length())
  let mut before_lo = -1
  let mut before_hi = -1
  for i in 0..<before_keys.length() {
    let k = before_keys[i]
    if span_keys.contains(k) {
      found_before.set(k, true)
      if before_lo < 0 {
        before_lo = i
      }
      before_hi = i
    }
  }
  if found_before.length() != span_keys.length() || before_lo < 0 {
    return QuietReset
  }

  let found_after : Map[K, Bool] = Map([], capacity=span_keys.length())
  let mut after_lo = -1
  let mut after_hi = -1
  for i in 0..<after_keys.length() {
    let k = after_keys[i]
    if span_keys.contains(k) {
      found_after.set(k, true)
      if after_lo < 0 {
        after_lo = i
      }
      after_hi = i
    }
  }
  if found_after.length() != span_keys.length() || after_lo < 0 {
    return QuietReset
  }

  let before_len = before_hi - before_lo + 1
  let after_len = after_hi - after_lo + 1
  if before_len != after_len {
    return QuietReset
  }
  for i in 0..<before_len {
    let bk = before_keys[before_lo + i]
    if bk != after_keys[after_lo + i] {
      return QuietReset
    }
    if has_mutated && mutated_set.contains(bk) {
      return QuietReset
    }
  }
  QuietDelta
}

///|
fn[K] slice_keys_range(
  keys : ArrayView[K],
  start : Int32,
  end : Int32,
) -> ArrayView[K] {
  let n = keys.length()
  if n == 0 || end <= start {
    return keys[0:0]
  }
  let lo = @ReconcilerKernel.clamp_to_range(start, 0, n)
  let hi = @ReconcilerKernel.clamp_to_range(end, lo, n)
  keys[lo:hi]
}

///|
/// Classify a list key update using half-open `[start, end)` index ranges for
/// `before_showing` (in `before_keys`) and `showing` (in `after_keys`).
pub fn[K : Eq + Hash] classify_flip_quiet_ranges(
  before_keys : ArrayView[K],
  after_keys : ArrayView[K],
  before_start : Int32,
  before_end : Int32,
  after_start : Int32,
  after_end : Int32,
  mutated_keys~ : ArrayView[K] = [],
) -> FlipQuietKind {
  let before_showing = slice_keys_range(before_keys, before_start, before_end)
  let showing = slice_keys_range(after_keys, after_start, after_end)
  classify_flip_quiet(
    before_keys,
    after_keys,
    before_showing,
    showing,
    mutated_keys~,
  )
}

///|
fn[Node, Kind : Eq, Prop : Eq, Ev] specs_visible_span_equal(
  a : SpecNode[Node, Kind, Prop, Ev],
  b : SpecNode[Node, Kind, Prop, Ev],
) -> Bool {
  if physical_equal(a, b) {
    return true
  }
  if a.kind != b.kind ||
    a.slot != b.slot ||
    a.keep_alive != b.keep_alive ||
    a.tab_index != b.tab_index ||
    a.ref_name != b.ref_name ||
    a.props.length() != b.props.length() {
    return false
  }
  for i in 0..<a.props.length() {
    if a.props[i] != b.props[i] {
      return false
    }
  }
  true
}

///|
/// Classify a `SpecNode` child list transition against `showing ∪ before_showing`
/// contiguous visible span. When `check_content` is `true`, mutating a visible
/// or boundary item's kind/props/metadata also returns `QuietReset`.
pub fn[Node, Kind : Eq, Prop : Eq, Ev] classify_spec_flip_quiet(
  before_specs : ArrayView[SpecNode[Node, Kind, Prop, Ev]],
  after_specs : ArrayView[SpecNode[Node, Kind, Prop, Ev]],
  before_showing : ArrayView[String],
  showing : ArrayView[String],
  check_content~ : Bool = false,
) -> FlipQuietKind {
  let span_keys : Map[String, Bool] = Map(
    [],
    capacity=before_showing.length() + showing.length(),
  )
  for k in before_showing {
    span_keys.set(k, true)
  }
  for k in showing {
    span_keys.set(k, true)
  }
  if span_keys.is_empty() {
    return QuietDelta
  }

  let found_before : Map[String, Bool] = Map([], capacity=span_keys.length())
  let mut before_lo = -1
  let mut before_hi = -1
  for i in 0..<before_specs.length() {
    match before_specs[i].key {
      Some(k) if span_keys.contains(k) => {
        found_before.set(k, true)
        if before_lo < 0 {
          before_lo = i
        }
        before_hi = i
      }
      _ => ()
    }
  }
  if found_before.length() != span_keys.length() || before_lo < 0 {
    return QuietReset
  }

  let found_after : Map[String, Bool] = Map([], capacity=span_keys.length())
  let mut after_lo = -1
  let mut after_hi = -1
  for i in 0..<after_specs.length() {
    match after_specs[i].key {
      Some(k) if span_keys.contains(k) => {
        found_after.set(k, true)
        if after_lo < 0 {
          after_lo = i
        }
        after_hi = i
      }
      _ => ()
    }
  }
  if found_after.length() != span_keys.length() || after_lo < 0 {
    return QuietReset
  }

  let before_len = before_hi - before_lo + 1
  let after_len = after_hi - after_lo + 1
  if before_len != after_len {
    return QuietReset
  }
  for i in 0..<before_len {
    let bs = before_specs[before_lo + i]
    let as_ = after_specs[after_lo + i]
    if bs.key != as_.key || bs.key is None {
      return QuietReset
    }
    if check_content && !specs_visible_span_equal(bs, as_) {
      return QuietReset
    }
  }
  QuietDelta
}

///|
fn[Node, Kind : Eq, Prop : Eq, Ev] live_node_matches_spec(
  live : LiveNode[Node, Kind, Prop, Ev],
  spec : SpecNode[Node, Kind, Prop, Ev],
) -> Bool {
  if live.kind != spec.kind ||
    live.slot != spec.slot ||
    live.keep_alive != spec.keep_alive ||
    live.tab_index != spec.tab_index ||
    live.ref_name != spec.ref_name ||
    live.props.length() != spec.props.length() {
    return false
  }
  for pair in spec.props {
    if live.props.get(pair.0) != Some(pair.1) {
      return false
    }
  }
  true
}

///|
/// Classify an upcoming `next_children` update on live `container` against the
/// contiguous visible span formed by `showing ∪ before_showing`.
pub fn[Node : Eq, Kind : Eq, Prop : Eq, Ev] LiveTree::classify_list_flip_quiet(
  self : LiveTree[Node, Kind, Prop, Ev],
  container : Node,
  next_children : ArrayView[SpecNode[Node, Kind, Prop, Ev]],
  before_showing : ArrayView[String],
  showing : ArrayView[String],
  check_content~ : Bool = false,
) -> FlipQuietKind {
  guard lookup_live_by_host(self, container) is Some(parent_live) else {
    return QuietReset
  }
  let span_keys : Map[String, Bool] = Map(
    [],
    capacity=before_showing.length() + showing.length(),
  )
  for k in before_showing {
    span_keys.set(k, true)
  }
  for k in showing {
    span_keys.set(k, true)
  }
  if span_keys.is_empty() {
    return QuietDelta
  }

  let old_children = parent_live.children
  let found_before : Map[String, Bool] = Map([], capacity=span_keys.length())
  let mut before_lo = -1
  let mut before_hi = -1
  for i in 0..<old_children.length() {
    match old_children[i].key {
      Some(k) if span_keys.contains(k) => {
        found_before.set(k, true)
        if before_lo < 0 {
          before_lo = i
        }
        before_hi = i
      }
      _ => ()
    }
  }
  if found_before.length() != span_keys.length() || before_lo < 0 {
    return QuietReset
  }

  let found_after : Map[String, Bool] = Map([], capacity=span_keys.length())
  let mut after_lo = -1
  let mut after_hi = -1
  for i in 0..<next_children.length() {
    match next_children[i].key {
      Some(k) if span_keys.contains(k) => {
        found_after.set(k, true)
        if after_lo < 0 {
          after_lo = i
        }
        after_hi = i
      }
      _ => ()
    }
  }
  if found_after.length() != span_keys.length() || after_lo < 0 {
    return QuietReset
  }

  let before_len = before_hi - before_lo + 1
  let after_len = after_hi - after_lo + 1
  if before_len != after_len {
    return QuietReset
  }
  for i in 0..<before_len {
    let old_c = old_children[before_lo + i]
    let next_s = next_children[after_lo + i]
    if old_c.key != next_s.key || old_c.key is None {
      return QuietReset
    }
    if check_content && !live_node_matches_spec(old_c, next_s) {
      return QuietReset
    }
  }
  QuietDelta
}

///|
/// Return `true` when the latest `reconcile` or `flush_patches` produced zero
/// host mutations and zero pending reactive patches remain, allowing hosts to
/// skip redundant redraw and present calls.
pub fn[Node, Kind, Prop, Ev] LiveTree::is_quiet_frame(
  self : LiveTree[Node, Kind, Prop, Ev],
) -> Bool {
  self.frame_mutations == 0 && self.pending_patches.is_empty()
}

///|
/// Return the number of host mutations executed during the latest `reconcile`
/// or `flush_patches`.
pub fn[Node, Kind, Prop, Ev] LiveTree::last_mutation_count(
  self : LiveTree[Node, Kind, Prop, Ev],
) -> Int32 {
  self.frame_mutations
}

///|
/// Reconcile `spec` and return `true` if the frame was quiet (`is_quiet_frame()`),
/// so callers can skip redundant redraw/present on zero-diff frames.
pub fn[Node : Eq, Kind : Eq, Prop : Eq, Ev] LiveTree::reconcile_quiet(
  self : LiveTree[Node, Kind, Prop, Ev],
  spec : SpecNode[Node, Kind, Prop, Ev],
) -> Bool {
  self.reconcile(spec)
  self.is_quiet_frame()
}

///|
/// Pure helper returning `true` when a frame produced zero reconciler mutations
/// and zero pending patches.
pub fn is_quiet_frame(
  reconcile_mutations~ : Int32 = 0,
  pending_patches~ : Int32 = 0,
) -> Bool {
  @ReconcilerKernel.quiet_frame_check(reconcile_mutations, pending_patches)
}
