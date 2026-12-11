///|
test "diff_case_code classification" {
  assert_eq(@ReconcilerKernel.diff_case_code(0, 0, 0, 0), 0)
  assert_eq(@ReconcilerKernel.diff_case_code(2, 2, 0, 0), 0)
  assert_eq(@ReconcilerKernel.diff_case_code(0, 0, 0, 3), 1)
  assert_eq(@ReconcilerKernel.diff_case_code(1, 4, 2, 2), 2)
  assert_eq(@ReconcilerKernel.diff_case_code(0, 2, 0, 5), 3)
  assert_eq(@ReconcilerKernel.diff_case_code(3, 9, 1, 4), 3)
}

///|
test "realign_tail_offset and window_len" {
  assert_eq(@ReconcilerKernel.realign_tail_offset(10, 3), -7)
  assert_eq(@ReconcilerKernel.realign_tail_offset(3, 10), 7)
  assert_eq(@ReconcilerKernel.realign_tail_offset(5, 5), 0)
  assert_eq(@ReconcilerKernel.window_len(2, 9), 7)
  assert_eq(@ReconcilerKernel.window_len(5, 5), 0)
  assert_eq(@ReconcilerKernel.window_len(9, 2), 0)
}

///|
test "matched_index_in_window bounds" {
  assert_true(@ReconcilerKernel.matched_index_in_window(-1, 2, 9))
  assert_true(@ReconcilerKernel.matched_index_in_window(2, 2, 9))
  assert_true(@ReconcilerKernel.matched_index_in_window(8, 2, 9))
  assert_false(@ReconcilerKernel.matched_index_in_window(9, 2, 9))
  assert_false(@ReconcilerKernel.matched_index_in_window(1, 2, 9))
  assert_false(@ReconcilerKernel.matched_index_in_window(-2, 2, 9))
}

///|
test "clamp_to_range" {
  assert_eq(@ReconcilerKernel.clamp_to_range(-3, 0, 10), 0)
  assert_eq(@ReconcilerKernel.clamp_to_range(42, 0, 10), 10)
  assert_eq(@ReconcilerKernel.clamp_to_range(7, 0, 10), 7)
  assert_eq(@ReconcilerKernel.clamp_to_range(7, 5, 5), 5)
}

///|
test "pending_slot_capacity grows past slot and never shrinks" {
  assert_eq(@ReconcilerKernel.pending_slot_capacity(0, 0), 1)
  assert_eq(@ReconcilerKernel.pending_slot_capacity(3, 0), 4)
  assert_eq(@ReconcilerKernel.pending_slot_capacity(2, 8), 8)
  assert_eq(@ReconcilerKernel.pending_slot_capacity(7, 8), 8)
  assert_eq(@ReconcilerKernel.pending_slot_capacity(8, 8), 9)
}

///|
test "quiet_frame_check" {
  assert_true(@ReconcilerKernel.quiet_frame_check(0, 0))
  assert_false(@ReconcilerKernel.quiet_frame_check(1, 0))
  assert_false(@ReconcilerKernel.quiet_frame_check(0, 2))
  assert_false(@ReconcilerKernel.quiet_frame_check(-1, 0))
}

///|
test "row_position_stale" {
  assert_false(@ReconcilerKernel.row_position_stale(2, 2, 5, 5))
  assert_true(@ReconcilerKernel.row_position_stale(2, 3, 5, 5))
  assert_true(@ReconcilerKernel.row_position_stale(2, 2, 5, 6))
}

///|
test "lifecycle transitions and laws" {
  // states: 0 Mounted, 1 Parked, 2 Disposed; events: 0 Park, 1 Revive, 2 Unmount, 3 Evict
  assert_eq(@ReconcilerKernel.lifecycle_next(0, 0), 1)
  assert_eq(@ReconcilerKernel.lifecycle_next(1, 0), 1)
  assert_eq(@ReconcilerKernel.lifecycle_next(1, 1), 0)
  assert_eq(@ReconcilerKernel.lifecycle_next(0, 1), 0)
  assert_eq(@ReconcilerKernel.lifecycle_next(0, 2), 2)
  assert_eq(@ReconcilerKernel.lifecycle_next(1, 2), 2)
  assert_eq(@ReconcilerKernel.lifecycle_next(1, 3), 2)
  assert_eq(@ReconcilerKernel.lifecycle_next(0, 3), 0)
  assert_eq(@ReconcilerKernel.lifecycle_next(2, 0), 2)
  assert_eq(@ReconcilerKernel.lifecycle_next(2, 1), 2)
  assert_eq(@ReconcilerKernel.lifecycle_next(2, 3), 2)
  for s in 0..<3 {
    for e in 0..<4 {
      assert_true(@ReconcilerKernel.lifecycle_laws_check(s, e))
    }
  }
}

///|
test "move_plan counts" {
  let p = @ReconcilerKernel.move_plan(10, 4)
  assert_eq(p.moves, 6)
  assert_eq(p.stay, 4)
  assert_eq(@ReconcilerKernel.move_plan(0, 0).moves, 0)
  assert_eq(@ReconcilerKernel.move_plan(7, 7).moves, 0)
}

///|
test "increasing_nonneg_run soundness and completeness" {
  let empty : ReadOnlyArray[Int32] = []
  assert_true(@ReconcilerKernel.increasing_nonneg_run(empty))
  let sentinels : ReadOnlyArray[Int32] = [-1, -1]
  assert_true(@ReconcilerKernel.increasing_nonneg_run(sentinels))
  let inc : ReadOnlyArray[Int32] = [0, 2, 5, 9]
  assert_true(@ReconcilerKernel.increasing_nonneg_run(inc))
  let sparse : ReadOnlyArray[Int32] = [-1, 0, -1, 3, 4]
  assert_true(@ReconcilerKernel.increasing_nonneg_run(sparse))
  let dup : ReadOnlyArray[Int32] = [1, 1]
  assert_false(@ReconcilerKernel.increasing_nonneg_run(dup))
  let dec : ReadOnlyArray[Int32] = [3, 1]
  assert_false(@ReconcilerKernel.increasing_nonneg_run(dec))
  let zig : ReadOnlyArray[Int32] = [0, 4, 2, 9]
  assert_false(@ReconcilerKernel.increasing_nonneg_run(zig))
  let dup_sparse : ReadOnlyArray[Int32] = [-1, 5, -1, 5]
  assert_false(@ReconcilerKernel.increasing_nonneg_run(dup_sparse))
}

///|
test "lis_tail_lower_bound insertion points" {
  let empty : ReadOnlyArray[Int32] = []
  let tails : ReadOnlyArray[Int32] = [1, 3, 5, 9]
  assert_eq(@ReconcilerKernel.lis_tail_lower_bound(empty, 5), 0)
  assert_eq(@ReconcilerKernel.lis_tail_lower_bound(tails, 0), 0)
  assert_eq(@ReconcilerKernel.lis_tail_lower_bound(tails, 1), 0)
  assert_eq(@ReconcilerKernel.lis_tail_lower_bound(tails, 4), 2)
  assert_eq(@ReconcilerKernel.lis_tail_lower_bound(tails, 9), 3)
  assert_eq(@ReconcilerKernel.lis_tail_lower_bound(tails, 10), 4)
}
