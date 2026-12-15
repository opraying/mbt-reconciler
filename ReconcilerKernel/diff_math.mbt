/// - **Overlay**: c-procedural — Formally verified keyed-diff case classification, realign-probe tail offset, edit-window lengths, and matched-index bounds for `Reconciler/reconciler.mbt::reconcile_children`.

///|
/// Classify the `reconcile_children` edit window `[old_start, old_end)` ->
/// `[new_start, new_end)`: `0` steady 1-to-1 (both empty), `1` pure
/// insertion (old empty), `2` pure deletion (new empty), `3` middle edit.
#inline
pub fn diff_case_code(
  old_start : Int32,
  old_end : Int32,
  new_start : Int32,
  new_end : Int32,
) -> Int32 where {
  proof_ensure: r => r == 0 || r == 1 || r == 2 || r == 3,
  proof_ensure: r => (r == 0) == (old_start == old_end && new_start == new_end),
  proof_ensure: r => (r == 1) == (old_start == old_end && new_start != new_end),
  proof_ensure: r => (r == 2) == (old_start != old_end && new_start == new_end),
  proof_ensure: r => (r == 3) == (old_start != old_end && new_start != new_end),
} {
  if old_start == old_end && new_start == new_end {
    0
  } else if old_start == old_end {
    1
  } else if new_start == new_end {
    2
  } else {
    3
  }
}

///|
/// Tail-alignment offset of the realign probe: aligning old index `oi`
/// pairs it with new index `oi + realign_tail_offset(old_end, new_end)`.
/// Identical to `new_start - old_start + delta` for
/// `delta = (new_end - new_start) - (old_end - old_start)`.
#inline
pub fn realign_tail_offset(
  old_end : Int32,
  new_end : Int32,
) -> Int32 where {
  proof_ensure: r => r == new_end - old_end,
} {
  new_end - old_end
}

///|
/// Length of the half-open window `[start, end)`, clamped at `0` for
/// inverted windows.
#inline
pub fn window_len(
  start : Int32,
  win_end : Int32,
) -> Int32 where {
  proof_ensure: r => 0 <= r,
  proof_ensure: r => start > win_end || r == win_end - start,
  proof_ensure: r => win_end >= start || r == 0,
} {
  if win_end < start {
    0
  } else {
    win_end - start
  }
}

///|
/// Whether a matched old index `idx` (with `-1` = unmatched sentinel) is
/// in bounds for indexing the old window `[start, end)`.
#inline
pub fn matched_index_in_window(
  idx : Int32,
  start : Int32,
  win_end : Int32,
) -> Bool where {
  proof_ensure: r => r == (idx == -1 || (start <= idx && idx < win_end)),
} {
  idx == -1 || (start <= idx && idx < win_end)
}

///|
/// Clamp `i` into the inclusive range `[lo, hi]` (requires `lo <= hi`).
#inline
pub fn clamp_to_range(
  i : Int32,
  lo : Int32,
  hi : Int32,
) -> Int32 where {
  proof_require: lo <= hi,
  proof_ensure: r => lo <= r,
  proof_ensure: r => r <= hi,
  proof_ensure: r => i >= lo || r == lo,
  proof_ensure: r => i <= hi || r == hi,
  proof_ensure: r => i < lo || i > hi || r == i,
} {
  if i < lo {
    lo
  } else if i > hi {
    hi
  } else {
    i
  }
}
