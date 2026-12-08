#!/usr/bin/env bash
# Check or rewrite tracked MoonBit sources with moonfmt.
#
# Looks at tracked files plus untracked files that are not ignored, and at
# generated/**/*.generated.mbt (its own repo; the generator runs moonfmt on
# what it writes, so these must stay fmt-clean too). `moon.work` is skipped: current
# moonfmt crashes on workspace files.
#
#   scripts/check-fmt.sh          # fail if any file would change
#   scripts/check-fmt.sh write    # rewrite those files in place
set -euo pipefail
cd "$(dirname "${BASH_SOURCE[0]}")/.."
export PATH="${HOME}/.moon/bin:${PATH}"

mode="${1:-check}"
case "${mode}" in
  check | write) ;;
  *)
    echo "usage: scripts/check-fmt.sh [check|write]" >&2
    exit 2
    ;;
esac

if ! command -v moonfmt >/dev/null 2>&1; then
  echo "fmt: moonfmt is not on PATH" >&2
  exit 1
fi

list="$(mktemp)"
fail_dir="$(mktemp -d)"
trap 'rm -rf "${list}" "${fail_dir}"' EXIT

git ls-files -c -o --exclude-standard | while IFS= read -r f; do
  [[ -L "${f}" ]] && continue
  [[ -f "${f}" ]] || continue
  base="${f##*/}"
  case "${base}" in
    *.generated.mbt) continue ;;
    *.mbt | *.mbtx | moon.pkg | moon.mod) printf '%s\n' "${f}" ;;
  esac
done >"${list}"
if [[ -d generated ]]; then
  find generated -name '*.generated.mbt' >>"${list}"
fi

count="$(wc -l <"${list}" | tr -d ' ')"
if [[ "${count}" -eq 0 ]]; then
  echo "fmt: no MoonBit sources"
  exit 0
fi

if [[ "${mode}" == "write" ]]; then
  xargs -P 8 -n 1 moonfmt -w <"${list}"
  echo "fmt: wrote ${count} files"
  exit 0
fi

export FAIL_DIR="${fail_dir}"
xargs -P 8 -n 1 bash -c '
  f="$1"
  tmp="$(mktemp)"
  if ! moonfmt "${f}" -o "${tmp}" >/dev/null 2>"${tmp}.err"; then
    echo "fmt: moonfmt failed on ${f}" >&2
    cat "${tmp}.err" >&2
    : >"${FAIL_DIR}/fail"
    rm -f "${tmp}" "${tmp}.err"
    exit 0
  fi
  if ! cmp -s "${f}" "${tmp}"; then
    echo "fmt: ${f}" >&2
    : >"${FAIL_DIR}/fail"
  fi
  rm -f "${tmp}" "${tmp}.err"
' _ <"${list}"

if [[ -e "${fail_dir}/fail" ]]; then
  echo "fmt: tracked sources are not moonfmt-clean" >&2
  exit 1
fi
echo "fmt: ok (${count} files)"