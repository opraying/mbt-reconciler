/// - **Overlay**: c-procedural — Formally verified LIS kernels for `Reconciler/reconciler.mbt::reconcile_children` (Case 4 move plan over `matched_old_idx`, mirroring `Reactive.longest_increasing_subsequence` tails search): stay-mask soundness and tails lower-bound correctness.

///|
/// Move plan for a keyed middle window: of `matched` surviving children,
/// `stay` are marked in-place by the LIS mask and the remaining `moves`
/// must be physically re-inserted before their anchor.
#valtype
#unsafe_cycle_free
#derive(Eq, Debug)
pub(all) struct MovePlan {
  moves : Int32
  stay : Int32
}

///|
/// Build the `MovePlan` for `matched` surviving children with `stay`
/// LIS-marked in place.
#inline
pub fn move_plan(
  matched : Int32,
  stay : Int32,
) -> MovePlan where {
  proof_require: 0 <= stay,
  proof_require: stay <= matched,
  proof_ensure: r => r.moves == matched - stay,
  proof_ensure: r => r.stay == stay,
  proof_ensure: r => 0 <= r.moves,
  proof_ensure: r => r.stay + r.moves == matched,
} {
  { moves: matched - stay, stay, }
}

///|
/// Soundness of the LIS "already increasing" fast path: when this returns
/// `true`, the non-negative entries of `matched` (old indices, `-1` =
/// unmatched) are strictly increasing — exactly the precondition under
/// which `longest_increasing_subsequence` marks every survivor as staying
/// in place.
pub fn increasing_nonneg_run(
  matched : ReadOnlyArray[Int32],
) -> Bool where {
  proof_ensure: found => found == false || strictly_increasing_nonneg(matched),
} {
  let n = matched.length()
  for i = 0, last = -1; i < n; {
    let v = matched[i]
    if v >= 0 && v <= last {
      break false
    } else if v >= 0 {
      continue i + 1, v
    } else {
      continue i + 1, last
    }
  } nobreak {
    true
  } where {
    proof_invariant: 0 <= i && i <= n,
    proof_invariant: nonneg_prefix_increasing(matched, i),
    proof_invariant: prefix_max_le(matched, i, last),
    proof_yield: found => found == false || strictly_increasing_nonneg(matched),
    proof_reasoning: (
      #| i strictly increases; `last` tracks the greatest non-negative entry of the processed prefix, whose non-negative entries stay strictly increasing until a violation breaks with `false`
    ),
  }
}

///|
/// Lower-bound search over the ascending LIS `tails` values (old indices):
/// returns the first index whose tail is `>= v`, i.e. the slot the classic
/// O(N log N) LIS patience-sorting step replaces (or appends at `length`).
pub fn lis_tail_lower_bound(
  tails : ReadOnlyArray[Int32],
  v : Int32,
) -> Int32 where {
  proof_require: sorted_asc(tails),
  proof_ensure: idx => 0 <= idx,
  proof_ensure: idx => idx <= tails.length(),
  proof_ensure: idx => prefix_lt(tails, idx, v),
  proof_ensure: idx => suffix_ge(tails, idx, v),
} {
  let n = tails.length()
  for lo = 0, hi = n; lo < hi; {
    let mid = lo + (hi - lo) / 2
    if tails[mid] < v {
      continue mid + 1, hi
    } else {
      continue lo, mid
    }
  } nobreak {
    lo
  } where {
    proof_invariant: 0 <= lo && lo <= hi && hi <= n,
    proof_invariant: prefix_lt(tails, lo, v),
    proof_invariant: suffix_ge(tails, hi, v),
    proof_reasoning: (
      #| hi - lo strictly decreases each step; sortedness extends the `< v` prefix and `>= v` suffix over the excluded midpoint
    ),
  }
}
