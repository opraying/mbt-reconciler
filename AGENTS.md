# reconciler (`mbt-reconciler`)

Host-agnostic zero-FFI retained-tree reconciler (`opraying/reconciler`, `supported_targets = "native+js"`), built on `opraying/reactive`.

## Layout

| Path | Role |
| --- | --- |
| `Reconciler/` | Core retained-tree diffing, keyed reconciliation, and per-node `@Reactive.Owner` lifecycle management (`native+js`, zero FFI) |
| `scripts/` | `ci.sh`, `pack-sdk.sh`, `test-sdk-consumer.sh` |
| `README.md` | Human introduction and architecture overview |

## Invariants

- **Strict target isolation**: Zero `extern` FFI declarations and zero OS/DOM imports; must compile with `moon check --deny-warn` and pass tests on both `--target native` and `--target js`.
- **Owner disposal**: Every `dyn_props` reactive effect lives inside a per-node `@Reactive.Owner` disposed on unmount/replacement (zero leaked graph slots).
- **Single-process checking & loop bans**: Run one `moon check --deny-warn --target native` / `--target js` invocation; never `rm -rf _build` as a first move, and never run `ci.sh` per save.
- **No machine-local paths or credentials**: Resolve tools via `PATH` and `MOON_HOME`.

## Forced Recipes

| # | Situation | Command (from repo root) | Forbidden substitutes |
| --- | --- | --- | --- |
| R1 | Format & check after a small edit | `moon fmt && moon check --deny-warn --target native && moon check --deny-warn --target js` | skipping either target |
| R2 | Refresh `.mbti` interface | `moon info --target native` then `moon check --deny-warn --target native` | hand-editing `pkg.generated.mbti` |
| R3 | Whole-module 0-warning check (`native` + `js`) | `moon check --deny-warn --target native && moon check --deny-warn --target js` | per-file loops |
| R4 | Unit tests (`native` + `js`) | `moon test --target native && moon test --target js` | testing only one target |
| R5 | Formatting check | `moon fmt --check` | skipping format check |
| R6 | Full CI gate (**once** at end) | `./scripts/ci.sh` | running `ci.sh` per save |
| R7 | Consumer SDK tarball & consumer smoke | `./scripts/pack-sdk.sh` and `./scripts/test-sdk-consumer.sh` | skipping consumer smoke |
| R14 | Clean rebuild if needed | `moon clean && ./scripts/ci.sh` | deleting `_build/` mid-loop |
| R15 | Package interface check | `moon info --target native && git diff Reconciler/pkg.generated.mbti` | — |

## Guardrails

- **Write-if-changed**: Pure-MoonBit source tree (no codegen emitter); keep `moon info` and `moonfmt` idempotent so warm `moon check` stays incremental.
- **Regression check**: After modifying build or packaging scripts, run `../../mbt-platforms/verify-script-ux.sh` and `../../mbt-platforms/bench-platforms.py --help`.

## Workspace, Temp Artifacts & Release

- **Shared external workspace (`mbt-workspace`)**: Develop, check, and test this repo as a member of the shared external workspace (`source "$HOME/.cache/mbt/workspaces/core/env.sh"`, initialized via `mbt-workspace ws init`) so all 32 `opraying/*` modules and consumers share one external `_build/` + `ccache`. Do not create or commit in-repo `_build/`, `.mooncakes/`, or `moon.work` (`mbt-workspace ws hygiene` enforces zero in-repo build artifacts); committed `moon.mod` keeps registry version pins only (never `path =` or machine-local paths).
- **Project-local temp & verification artifacts (`scratchpad/`)**: Place all agent-generated temporary files, verification logs, screenshots, recordings, and one-off scripts inside this repo's gitignored & `.moonignore`d `scratchpad/` directory — **never** write to `/tmp`, `$TMPDIR`, or `$HOME`. Never import from or commit `scratchpad/`.
- **Zero-bump daily dev & milestone releases**: Do **not** manually bump `version` in `moon.mod`, edit `pub fn version()`, tag `v*`, or run `moon publish` after edits. Use Conventional Commits (`feat:`, `fix:`, `feat!:` / `BREAKING CHANGE:` for public API removals or signature changes, `docs:`/`test:`/`chore:` for non-release commits) and keep `pkg.generated.mbti` synced (`moon info`). Versioning (`0.x`: breaking → minor, feat/fix → patch), `CHANGELOG.md`, downstream `moon work sync` pins, isolated `MOON_WORK=off` registry gate + `ci package-audit`, consumer acceptance (`holt`, `verx-studio`, `design-studio`), and publishing are automated at milestones via `mbt-workspace` (`milestone plan` → `milestone run` → `milestone remote`; see `mbt-workspace/RELEASE_FLOW.md`).
