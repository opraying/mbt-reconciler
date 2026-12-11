#!/usr/bin/env bash
# Main CI gate for pure-MoonBit opraying/reconciler.
set -euo pipefail
cd "$(dirname "${BASH_SOURCE[0]}")/.."
REPO_ROOT="$(pwd)"

export PATH="${HOME}/.moon/bin:${PATH}"
if [[ -z "${MOON_HOME:-}" && -d "${REPO_ROOT}/../../mbt-platforms/local-registry/moon-home" ]]; then
  export MOON_HOME="$(cd "${REPO_ROOT}/../../mbt-platforms/local-registry/moon-home" && pwd)"
fi
unset MOON_REGISTRY_API MOONCAKES_REGISTRY

echo "==> 1. moonfmt (tracked MoonBit sources, scripts/check-fmt.sh)"
./scripts/check-fmt.sh

echo "==> 2. 0-warning check (native + js)"
moon check --deny-warn --target native
moon check --deny-warn --target js

echo "==> 3. tests (debug: native + js)"
moon test --target native
moon test --target js

echo "==> 4. tests (release: native + js)"
moon test --release --target native
moon test --release --target js

echo "==> 5. formal verification (moon prove: ReconcilerKernel)"
./scripts/verify-prove.sh ReconcilerKernel

echo "==> 6. consumer SDK tarball & standalone check"
./scripts/pack-sdk.sh --check
./scripts/test-sdk-consumer.sh

echo "ci: ok"
