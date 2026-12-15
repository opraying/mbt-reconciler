/// - **Overlay**: c-procedural — Formally verified dyn-patch slot capacity, quiet-frame detection, and row-position staleness kernels for `Reconciler/reconciler.mbt` (`enqueue_dyn_patch`, `sync_row_positions`) and `Reconciler/list_flip.mbt` (`is_quiet_frame`).

///|
/// Capacity of the per-node pending-patch slot table after registering
/// `slot`: strictly greater than `slot` (index-safe) and at least the old
/// length (copy-safe when growing the table in `enqueue_dyn_patch`).
#inline
pub fn pending_slot_capacity(
  slot : Int32,
  old_len : Int32,
) -> Int32 where {
  proof_require: 0 <= slot,
  proof_require: 0 <= old_len,
  proof_ensure: r => slot < r,
  proof_ensure: r => old_len <= r,
  proof_ensure: r => r == slot + 1 || r == old_len,
} {
  if slot + 1 > old_len {
    slot + 1
  } else {
    old_len
  }
}

///|
/// A frame is quiet iff it produced zero host mutations and no reactive
/// patches remain pending (matching `LiveTree::is_quiet_frame`).
#inline
pub fn quiet_frame_check(
  mutations : Int32,
  pending : Int32,
) -> Bool where {
  proof_ensure: r => r == (mutations == 0 && pending == 0),
} {
  mutations == 0 && pending == 0
}

///|
/// Whether a child's stored `RowPosition` bookkeeping is stale relative
/// to its new sibling index `i` and the new sibling count `next_len`
/// (matching the test in `sync_row_positions`).
#inline
pub fn row_position_stale(
  stored_index : Int32,
  i : Int32,
  stored_count : Int32,
  next_len : Int32,
) -> Bool where {
  proof_ensure: r => r == (stored_index != i || stored_count != next_len),
} {
  stored_index != i || stored_count != next_len
}
