# Changelog

## [0.1.8] - 2026-12-12

_Milestone m1: pin-update._

## [0.1.7] - 2026-12-12

_Changes since `860400e9ada49d24a056d2564e8fb306852ce428`_

### Features

- feat(reconciler): add ReconcilerKernel moon-prove verification; fix keep_alive dyn-owner revive and nested evict (`b91bcea`)
- feat(reconciler): add FlipQuietKind visible-span FLIP preservation and LiveTree::is_quiet_frame (`1d90b10`)
- feat(Reconciler): add will_unmount retire hook and prefix/suffix + realignBudget=64 keyed diff fast paths (`7ab904f`)

### Bug Fixes

- fix(Reconciler): virtual metadata guard, will_unmount on elision, and keep-alive revive fixes (0.1.5) (`c6f5eb7`)
- fix(reconciler): release 0.1.1 with keep_alive, unwind, elision, controlled-prop, and hot-path fixes (`8c075f0`)

### Performance & Refactors

- perf(reconciler): skip steady-state sync_row_positions, pre-size keyed_old, and zero-copy drain_pending_patches (`67a1652`)
- perf(Reconciler): lazy per-node tables, linear realign probe, allocation-free patch results and dyn-patch coalescing (`3f6eb38`)

### Other Changes

- test(reconciler): add 10k keyed list reverse/shuffle/filter extreme load test (`00a7b4b`)
- test(fuzz): add deterministic PRNG fuzz test for Reconciler keyed/unkeyed diff (`c782b50`)
- chore: correct repo description and ignore build output (`d7b66e6`)
- docs: align AGENTS, README, and CHANGELOG with the opraying notes (`6f36d06`)
- ci: check formatting with scripts/check-fmt.sh (moonfmt) (`292ea13`)
- chore(deps): reactive 0.1.3 (v0.1.3) (`9093ef7`)
- docs: unify AGENTS.md to standard mbt-* template (`48cc219`)
- docs: rewrite the README around scripts, design, and an example (`2866748`)

All notable changes to this project are documented here. The format is based on [Keep a Changelog](https://keepachangelog.com/en/1.1.0/).

## [Unreleased]

## 0.1.7

- Add `ReconcilerKernel` formal verification (`moon prove`) and fix `keep_alive` dyn-owner revive and nested evict bugs.
- Align `opraying/reactive@0.1.7`.

## 0.1.6

- Add `FlipQuietKind::{QuietReset, QuietDelta}`, `classify_flip_quiet`, `classify_flip_quiet_ranges`, `classify_spec_flip_quiet`, and `LiveTree::classify_list_flip_quiet` (`Reconciler/list_flip.mbt`) for visible-span FLIP preservation across offscreen mutations.
- Add `LiveTree::{is_quiet_frame, last_mutation_count, reconcile_quiet}` and host `frame_mutations` tracking (`Reconciler/reconciler.mbt`, `Reconciler/list_flip.mbt`) to skip redundant redraw/present on zero-diff frames.

## 0.1.5

- Fix `B-P0-03`: prevent `is_virtual` container elision whenever `ref_name`, `tab_index`, `on_mount`, `slot`, or `portal_target` is `Some(_)` across `mount_node`, `patch_node`, and `revive_kept_node` (preserving backwards-compatible `ReconcilerHost::is_virtual` signature).
- Fix `B-P0-04`: consult `ReconcilerHost::will_unmount` during in-place elision (`materialized -> virtual`) after reparenting live children out of the wrapper, clearing native event bindings and delegating retirement to the host when `will_unmount` returns `true`.
- Fix `revive_kept_node` to update `last_spec` across virtual/materialized revival transitions and register surviving refs only after reconciliation so stale pre-park `ref_name`s cannot clobber active sibling refs.
- Add dedicated `B-P0-03` / `B-P0-04` regression suites and a `StubViewTree`-style randomized differential oracle (`reconcile` vs fresh `mount`).

## 0.1.4

- Version currently recorded in `moon.mod`. Earlier changes are in the git history.


