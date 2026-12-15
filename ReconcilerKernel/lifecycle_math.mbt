/// - **Overlay**: c-procedural — Formally verified mount/park/revive/unmount lifecycle transition table for `Reconciler/reconciler.mbt` (`mount_node`, `park_live_node`, `revive_kept_node`, `unmount_node`, `destroy_parked_subtree`).

///|
/// Lifecycle states: `0 = Mounted`, `1 = Parked` (`keep_alive` offscreen),
/// `2 = Disposed`. Events: `0 = Park`, `1 = Revive`, `2 = Unmount`,
/// `3 = Evict` (destroy a parked subtree).
#inline
pub fn lifecycle_next(
  state : Int32,
  event : Int32,
) -> Int32 where {
  proof_require: 0 <= state,
  proof_require: state < 3,
  proof_require: 0 <= event,
  proof_require: event < 4,
  proof_ensure: r => 0 <= r,
  proof_ensure: r => r < 3,
  proof_ensure: r => state != 2 || r == 2,
  proof_ensure: r => event != 2 || r == 2,
  proof_ensure: r => event != 0 || state != 0 || r == 1,
  proof_ensure: r => event != 0 || state != 1 || r == 1,
  proof_ensure: r => event != 0 || r == 1 || r == 2,
  proof_ensure: r => event != 1 || state != 1 || r == 0,
  proof_ensure: r => event != 1 || state != 0 || r == 0,
  proof_ensure: r => event != 3 || state != 1 || r == 2,
} {
  if event == 2 {
    2
  } else if event == 3 {
    if state == 1 {
      2
    } else {
      state
    }
  } else if event == 0 {
    if state == 0 {
      1
    } else {
      state
    }
  } else if state == 1 {
    0
  } else {
    state
  }
}

///|
/// Verify the lifecycle laws: disposed is terminal, unmount always lands
/// in disposed (and stays there), and park/revive are idempotent.
pub fn lifecycle_laws_check(
  state : Int32,
  event : Int32,
) -> Bool where {
  proof_require: 0 <= state,
  proof_require: state < 3,
  proof_require: 0 <= event,
  proof_require: event < 4,
  proof_ensure: r => r == true,
} {
  let n1 = lifecycle_next(state, event)
  let n2 = lifecycle_next(n1, event)
  let unmounted = lifecycle_next(state, 2)
  let after_unmount_park = lifecycle_next(unmounted, 0)
  (state != 2 || n1 == 2) &&
  (event != 2 || n1 == 2) &&
  (event != 0 || n2 == n1) &&
  (event != 1 || n2 == n1) &&
  unmounted == 2 &&
  after_unmount_park == 2
}
