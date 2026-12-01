# reconciler (`mbt-reconciler`)

Host-agnostic zero-FFI retained-tree reconciler (`opraying/reconciler`, `supported_targets = "native+js"`).

## Invariants
- Zero `extern` FFI declarations and zero OS/DOM imports.
- Must compile with `moon check --deny-warn` and pass tests on BOTH `--target native` and `--target js`.
- Every `dyn_props` reactive effect lives inside a per-node `@Reactive.Owner` disposed on unmount/replacement (zero leaked graph slots).
