#!/usr/bin/env bash
# Formal verification runner for opraying/reconciler (`moon prove` via Why3 + SMT).
#
# Resolves an SMT solver (z3 / cvc5 / alt-ergo) via environment variables
# (`Z3PATH`, `CVC5PATH`, `ALTERGOPATH`), `PATH`, or Nix store fallback without
# hardcoding machine-local paths.
#
# Usage:
#   ./scripts/verify-prove.sh [--require-solver] [PACKAGE_OR_FILE...]
set -euo pipefail
cd "$(dirname "${BASH_SOURCE[0]}")/.."
REPO_ROOT="$(pwd)"
export PATH="${HOME}/.moon/bin:${PATH}"
if [[ -z "${MOON_HOME:-}" && -d "${REPO_ROOT}/../../mbt-platforms/local-registry/moon-home" ]]; then
  export MOON_HOME="$(cd "${REPO_ROOT}/../../mbt-platforms/local-registry/moon-home" && pwd)"
fi
unset MOON_REGISTRY_API MOONCAKES_REGISTRY

REQUIRE_SOLVER=0
ARGS=()
while [[ $# -gt 0 ]]; do
  case "$1" in
    --require-solver) REQUIRE_SOLVER=1; shift ;;
    -h|--help)
      sed -n '2,9p' "$0"
      exit 0
      ;;
    *) ARGS+=("$1"); shift ;;
  esac
done

find_solver() {
  if [[ -n "${Z3PATH:-}" && -x "${Z3PATH}" ]]; then return 0; fi
  if [[ -n "${CVC5PATH:-}" && -x "${CVC5PATH}" ]]; then return 0; fi
  if [[ -n "${ALTERGOPATH:-}" && -x "${ALTERGOPATH}" ]]; then return 0; fi
  if command -v z3 >/dev/null 2>&1; then return 0; fi
  if command -v cvc5 >/dev/null 2>&1; then return 0; fi
  if command -v alt-ergo >/dev/null 2>&1; then return 0; fi
  # Portable fallback: locate a Nix-installed z3/cvc5/alt-ergo if /nix/store exists.
  if [[ -d /nix/store ]]; then
    local cand
    cand="$(ls -1d /nix/store/*-z3-*/bin/z3 2>/dev/null | sort -V | tail -n 1 || true)"
    if [[ -n "$cand" && -x "$cand" ]]; then
      export Z3PATH="$cand"
      return 0
    fi
    cand="$(ls -1d /nix/store/*-cvc5-*/bin/cvc5 2>/dev/null | sort -V | tail -n 1 || true)"
    if [[ -n "$cand" && -x "$cand" ]]; then
      export CVC5PATH="$cand"
      return 0
    fi
  fi
  return 1
}

if ! find_solver; then
  if [[ "$REQUIRE_SOLVER" -eq 1 ]]; then
    echo "verify-prove: FAIL — no SMT solver (z3/cvc5/alt-ergo) found in PATH, Z3PATH/CVC5PATH/ALTERGOPATH, or /nix/store" >&2
    exit 1
  fi
  echo "verify-prove: SKIP — no SMT solver (z3/cvc5/alt-ergo) available (pass --require-solver to fail)"
  exit 0
fi

if [[ ${#ARGS[@]} -eq 0 ]]; then
  moon prove --deny-warn
else
  moon prove --deny-warn "${ARGS[@]}"
fi
