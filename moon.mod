// Host-agnostic, zero-FFI retained-tree reconciler for MoonBit (`native + js`).
// Shared by `opraying/ui`, `opraying/ui-native`, and `holt`.

name = "opraying/reconciler"

version = "0.1.1"

repository = "https://github.com/opraying/mbt-reconciler"

readme = "README.md"

license = "Apache-2.0"

keywords = [
  "reconciler",
  "ui",
  "diff",
  "lis",
  "reactive",
  "native",
  "moonbit",
]

preferred_target = "native"

supported_targets = "native+js"

description = "Host-agnostic zero-FFI retained-tree reconciler: LIS keyed diff, prop diff, per-node Reactive Owner bindings, controlled-widget guards, auto-blur on unmount, and container elision"

import {
  "opraying/reactive@0.1.2",
}
