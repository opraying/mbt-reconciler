# Changelog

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
