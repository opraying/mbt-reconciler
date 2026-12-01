#!/usr/bin/env bash
# Unpack a packed SDK tarball into a temporary workspace and verify a standalone
# consumer app via moon.work on both --target native and --target js.
set -euo pipefail
cd "$(dirname "${BASH_SOURCE[0]}")/.."

export PATH="${HOME}/.moon/bin:${PATH}"
ROOT="$(pwd)"
if [[ -z "${MOON_HOME:-}" && -d "${ROOT}/../../mbt-platforms/local-registry/moon-home" ]]; then
  export MOON_HOME="$(cd "${ROOT}/../../mbt-platforms/local-registry/moon-home" && pwd)"
fi
unset MOON_REGISTRY_API MOONCAKES_REGISTRY

VERSION="$(sed -n 's/^version *= *"\([^"]*\)".*/\1/p' moon.mod | head -1)"
WORK="$(mktemp -d "${TMPDIR:-/tmp}/mbt-reconciler-sdk-consumer.XXXXXX")"
trap 'rm -rf "${WORK}"' EXIT

mkdir -p _release
TARBALL="${ROOT}/_release/reconciler-${VERSION}.tar.gz"
./scripts/pack-sdk.sh

SDK="reconciler-${VERSION}"
tar -xzf "${TARBALL}" -C "${WORK}"

DEMO="${WORK}/hello-consumer"
mkdir -p "${DEMO}"

cat > "${WORK}/moon.work" <<EOF
members = [
  "${SDK}",
  "hello-consumer",
]
EOF

cat > "${DEMO}/moon.mod" <<EOF
name = "demo/hello_consumer"
version = "0.1.0"
import {
  "opraying/reconciler@${VERSION}",
}
preferred_target = "native"
supported_targets = "native+js"
EOF

cat > "${DEMO}/moon.pkg" <<'EOF'
import {
  "opraying/reconciler/Reconciler",
}

pkgtype(kind: "executable")

supported_targets = "native+js"
EOF

cat > "${DEMO}/main.mbt" <<'EOF'
///|
fn main {
  let mock : @Reconciler.MockHost[String, String, Unit] = @Reconciler.MockHost::new()
  let tree = @Reconciler.LiveTree::mount(
    mock.root_id(),
    mock.to_reconciler_host(),
    @Reconciler.SpecNode::make("root", ref_name="r", children=[
      @Reconciler.SpecNode::make("item", key="a", props=[("v", "42")]),
    ]),
  )
  let s = tree.stats()
  tree.dispose()
  println("mbt-reconciler sdk consumer: ok (nodes=" + s.materialized_nodes.to_string() + ", live_after=" + mock.live_node_count().to_string() + ")")
}
EOF

EXPECTED="mbt-reconciler sdk consumer: ok (nodes=2, live_after=0)"

echo "==> native consumer check + run"
NATIVE_OUT="$(cd "${DEMO}" && moon check . --target native --deny-warn >/dev/null && moon run . --target native)"
if [[ "${NATIVE_OUT}" != "${EXPECTED}" ]]; then
  echo "error: native output mismatch: ${NATIVE_OUT}" >&2
  exit 1
fi

echo "==> js consumer check + run"
JS_OUT="$(cd "${DEMO}" && moon check . --target js --deny-warn >/dev/null && moon run . --target js)"
if [[ "${JS_OUT}" != "${EXPECTED}" ]]; then
  echo "error: js output mismatch: ${JS_OUT}" >&2
  exit 1
fi

echo "mbt-reconciler sdk consumer: ok (native + js)"
