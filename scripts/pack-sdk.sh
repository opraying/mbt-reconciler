#!/usr/bin/env bash
# Build a consumer-facing source SDK tarball under _release/.
set -euo pipefail
cd "$(dirname "${BASH_SOURCE[0]}")/.."
REPO_ROOT="$(pwd)"

export PATH="${HOME}/.moon/bin:${PATH}"
if [[ -z "${MOON_HOME:-}" && -d "${REPO_ROOT}/../../mbt-platforms/local-registry/moon-home" ]]; then
  export MOON_HOME="$(cd "${REPO_ROOT}/../../mbt-platforms/local-registry/moon-home" && pwd)"
fi
unset MOON_REGISTRY_API MOONCAKES_REGISTRY

DO_CHECK=0
while [[ $# -gt 0 ]]; do
  case "$1" in
    --check) DO_CHECK=1; shift ;;
    *) echo "unknown arg: $1" >&2; exit 1 ;;
  esac
done

VERSION="$(sed -n 's/^version *= *"\([^"]*\)".*/\1/p' moon.mod | head -1)"
VERSION="${VERSION:-0.1.0}"
NAME="reconciler-${VERSION}"
OUT_ROOT="_release"
TARBALL="${OUT_ROOT}/${NAME}.tar.gz"
mkdir -p "${OUT_ROOT}"
TMP="$(mktemp -d "${OUT_ROOT}/.pack.XXXXXX")"
STAGE="${TMP}/${NAME}"
trap 'rm -rf "${TMP}"' EXIT

mkdir -p "${STAGE}"
rsync -a \
  --exclude '/examples/' \
  --exclude '/bench/' \
  --exclude '/tests/' \
  --exclude '/scripts/' \
  --exclude '/node_modules/' \
  --exclude '/.mooncakes/' \
  --exclude '.git/' \
  --exclude '_build/' \
  --exclude '_cache/' \
  --exclude '_release/' \
  --exclude '**/pkg.generated.mbti' \
  --exclude '.DS_Store' \
  ./ "${STAGE}/"

if command -v pigz >/dev/null 2>&1; then
  tar -C "${TMP}" -cf - "${NAME}" | pigz -1 > "${TARBALL}"
else
  GZIP=-1 tar -C "${TMP}" -czf "${TARBALL}" "${NAME}"
fi
echo "wrote ${TARBALL}"

if [[ "${DO_CHECK}" -eq 1 ]]; then
  echo "==> moon check in staged SDK (native + js)"
  (
    cd "${STAGE}"
    moon check --deny-warn --target native
    moon check --deny-warn --target js
  )
fi
