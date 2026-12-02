# Aurodle — Architecture Status 14

> Reflects `main` at `2f54ccd` (2026-12-02): 27 commits after status13, 16 of them touching `src/` or `build.zig`.
> They cover the two file splits status13 recommended, installed versions in search and info, regex search terms, a single-writer lock, and Ctrl+C handling during builds.
> Supersedes `ARCHITECTURE_status13.md`.

**Module dependency graph:** [`docs/architecture_status/module-graph_status14.md`](module-graph_status14.md)

---

## Measurement

Status13 found that sentrux doesn't see imports by module name (`@import("core")` and the like), so its raw scans miss every cross-module edge. As decided there, this round doesn't resolve those imports:

- **The numbers are raw scans** of clean exports (`git archive`) of `main`, compared with status13's raw numbers. They track trends, not exact values.
- **What the raw scan can't see is checked by eye:** new cross-module imports, cycles, depth and file sizes. The module graph draws every edge, from reading the imports.
- **The baseline reproduces.** A raw scan of `deafaaf` gives the status13 raw numbers again: QS 8171, 148 edges, depth 2, propagation 7.40%.

---

## Sentrux health metrics

| Dimension | status13 *raw* | status14 *raw* | Assessment |
|---|---|---|---|
| **Quality Signal** | 0.8171 | **0.8164** | → −7, flat |
| **Bottleneck** | Modularity | Modularity | → |
| **Acyclicity** | 1.000 | 1.000 | → Still perfect; also on the full graph, checked by eye |
| **Depth** | 2 | 2 | → 9 on the full graph, unchanged |
| **Modularity** | 0.431 (6210) | 0.437 (6248) | ↑ New files sit in their module's directory |
| **File Size Equality** | 0.237 (7628) | 0.245 (7552) | ↓ The only dimension that dropped: small new files, growing `build_execute` and `query` |
| **Redundancy** | 0.039 | 0.039 | → Stable |
| **Cross-Module Edges** | 38 / 148 | 41 / 160 | → |
| **Test Coverage (sentrux)** | 26 / 106 (24.5%) | 27 / 113 (23.9%) | Still misleading, see [Test coverage](#test-coverage) |
| **Propagation Cost** | 7.40% | 6.29% | ↓ −1.11pp, but see below |

Raw scan: 150 files · 160 import edges · DSM size 70 · 41,343 lines

**Summary:**
- **The structure held.** Four features and two file splits moved the quality signal by 7 points, all from file-size equality.
- **The two splits status13 asked for landed.** `repo.zig` went from 671 to 368 production lines and `build_cmd.zig` from 602 to 528. Only `pacman` and `solver`, accepted at 619 and 602, remain at the 600-line trigger.
- **The drop in propagation cost overstates the improvement.** The raw scan sees the new files but not most of their edges, which are cross-module. More files with few visible edges dilute the cost. The new edges all point to leaf files or sit below existing levels, so the real cost is about flat.
- **Depth is 9 on the full graph**, as in status13. Every new file sits below the files that import it.

---

## Commit-by-commit metrics (raw scans)

| Commit | Change | QS | Equality | Modularity | Propagation | Edges | Files |
|---|---|---:|---:|---:|---:|---:|---:|
| `deafaaf` | status13 baseline | 8171 | 0.237 | 0.431 | 7.40% | 148 | 141 |
| `99679bb` | Test `pacsaur/classify` | 8174 | 0.236 | 0.431 | 7.40% | 148 | 143 |
| `fa1d726` | `repo/clean` and `commands/clean` splits | 8172 | 0.236 | 0.430 | 7.14% | 154 | 145 |
| `dc517ba` | Installed versions; `pacsaur -Ss` without the local repo | 8185 | 0.237 | 0.440 | 6.97% | 156 | 146 |
| `17179f6` | Regex search terms (`search_term`, `regex_c`) | 8175 | 0.241 | 0.439 | 6.63% | 158 | 148 |
| `f1d96d1` | `--`, locale, help; single-writer lock | 8167 | 0.245 | 0.438 | 6.46% | 159 | 149 |
| `2f54ccd` | Ctrl+C during builds (`interrupt`), docs | 8164 | 0.245 | 0.437 | 6.29% | 160 | 150 |

What moved the numbers:
- **The splits were neutral** (8174 → 8172). They added 6 visible edges, all inside `core/` or inside `commands/`.
- **`pacsaur/search` raised modularity** (0.431 → 0.440): a new file inside `pacsaur/` whose edge to `classify` stays in the directory.
- **Each new core file lowered equality a little.** `lock` (38 production lines) and `interrupt` (46) are small next to the 400–600-line files, and `search_term` added 344.

---

## Source layout

Only changed and new files are listed:

```
src/
├── core/
│   ├── root.zig              40   + interrupt, lock, repo_clean, search_term
│   ├── regex_c.h              2   NEW  <locale.h>, <regex.h> for translate-c
│   ├── search_term.zig      455   NEW  regex terms: Filter, longestLiteral, pickQuery
│   ├── lock.zig              56   NEW  Lock.acquire: non-blocking flock
│   ├── interrupt.zig         57   NEW  catchInterrupts, requested
│   ├── aur.zig              429   + TooManyResults, SearchField.matchesSubstring
│   ├── repo.zig             368   − clean logic (moved to repo/clean)
│   └── repo/clean.zig       304   NEW  findStale, findAll, execute (a client of repo.zig)
├── commands/
│   ├── root.zig              20   + clean_cmd
│   ├── clean.zig             85   NEW  the clean command
│   ├── build_cmd.zig        602   − clean; exit 130 on Ctrl+C
│   ├── build_execute.zig    635   + SIGINT catch, removeInterruptedOutput
│   ├── query.zig            502   + installed versions, regex search, merged queries
│   └── types.zig            271   + Flags.literal, ExitCode.interrupted, lockCacheRoot
├── aurodle/main.zig         735   + --, --literal, lock, locale, help
└── pacsaur/
    ├── main.zig             323   + lock before the first step, -Ss filtering, locale
    ├── route.zig            603   + AurOp.changesState, Plan.changesAurState
    ├── classify.zig         164   sourceOf over anytype lookups, + tests
    └── search.zig           115   NEW  withoutLocalRepo for pacman -Ss output
```

`build.zig` now has two `addTranslateC` steps: `alpm_c` (libalpm) and `regex_c` (libc regex and locale). Both are imports of `core` only.

### Production size

Production lines are the lines before a file's first `test` block, as in status13. This table lists every production file above 350 lines:

| File | Production | Total | status13 production | Note |
|---|---:|---:|---:|---|
| `core/pacman.zig` | 619 | 741 | 619 | Accepted above 600 |
| `core/solver.zig` | 602 | 602 | 602 | Accepted at 600 |
| `commands/build_execute.zig` | 555 | 635 | 502 | **+53:** Ctrl+C handling. Next to watch |
| `core/registry.zig` | 539 | 539 | 539 | |
| `commands/build_cmd.zig` | 528 | 602 | 602 | **−74:** `clean` moved to `commands/clean` |
| `ui/display.zig` | 506 | 605 | 506 | |
| `aurodle/main.zig` | 455 | 735 | 424 | +31: `--`, `--literal`, lock |
| `core/aur.zig` | 429 | 429 | 418 | |
| `core/chroot.zig` | 423 | 581 | 423 | |
| `commands/query.zig` | 412 | 502 | 357 | **+55:** installed versions, regex search |
| `pacsaur/args.zig` | 401 | 554 | 401 | |
| `pacsaur/route.zig` | 386 | 603 | 360 | |
| `core/repo.zig` | 368 | 368 | 671 | **−303:** clean logic moved to `repo/clean` |

`core/search_term.zig` counts 344 by this rule; 336 lines come before its tests section, which starts with a test helper.

---

## Layers

The layers are unchanged and still enforced by the compiler: a file can import a module only if `build.zig` gives it that import.

```
┌──────────────────────────────────────────────────────────────────────┐
│  Frontends          aurodle/main.zig        pacsaur/{main, route,     │
│  (executables)                              args, classify, search}  │
├──────────────────────────────────────────────────────────────────────┤
│  commands module    stack · types · query_context · build_context    │
│  (AUR commands,     query · outdated · analysis · status · clean     │
│   shared)           build_cmd · build_{execute, install, review}     │
├──────────────────────────────────────────────────────────────────────┤
│  ui module          color · output · term · display                  │
├──────────────────────────────────────────────────────────────────────┤
│  core module                                                         │
│   Layer 3 · Resolution   solver (+ graph, topo, conflicts) · registry│
│   Layer 2 · Domain       pacman (+ provides, repo_deps) · devel      │
│                          dep_spec                                    │
│   Layer 1 · Infra        alpm · aur · git · auth · chroot · repo     │
│                          (+ clean) · search_term · makepkg           │
│                          repo_conf · pacman_conf · version · plan    │
│   Layer 0 · Primitives   utils · provider · source · report          │
│                          lock · interrupt                            │
└──────────────────────────────────────────────────────────────────────┘
```

New cross-module edges, which the raw scan doesn't see:

| From | To (`core`) | Why |
|---|---|---|
| `commands/query` | `alpm`, `search_term` | `vercmp` for installed versions; regex filtering |
| `commands/types` | `lock` | `lockCacheRoot`, shared by both frontends |
| `commands/build_cmd`, `build_execute` | `interrupt` | Catch SIGINT in the build loop; exit 130 |
| `commands/clean` | `repo`, `repo_clean` | The clean command, split from `build_cmd` |
| `aurodle/main`, `pacsaur/main` | `lock`, `search_term` | Take the lock; set the locale at startup |

Every edge still points down or sideways within a module. `core` imports nothing outside itself, and `ui` imports only `core`.

**Process-wide state in `core`.** `interrupt` holds the SIGINT flag in a global, and `search_term.useUserLocale` changes the locale for the whole process. Both are set by the frontends or the build loop, and neither prints, so `core` still has no terminal I/O.

---

## Depth chain (9 levels)

```
utils            level 0   (core L0)          lock, interrupt, search_term  level 0
alpm             level 1   (core L1)
version          level 2   (core L1)
dep_spec         level 3   (core L2)          repo/clean  level 3
pacman           level 4   (core L2)
registry         level 5   (core L3)          pacsaur/classify  level 5
solver/conflicts level 6   (core L3)          build_context  level 6, pacsaur/search  level 6
solver           level 7   (core L3)          outdated, build_{execute,install,review}, stack, clean  level 7
analysis         level 8   (commands)         build_cmd, query  level 8
aurodle/main     level 9   (frontend)         pacsaur/main  level 9
```

The chain is the same as in status13. The status13 rules still hold:
- `build_context` and `query_context` sit below `solver`.
- `types` imports nothing from Layer 3. Its new import, `lock`, is a leaf.

---

## What changed

### Status13 follow-ups

**Commits:** `99679bb`, `bc3ca41`, `fa1d726`, `f04f698`

| Recommendation | Done |
|---|---|
| #1 Test `pacsaur/classify` | `sourceOf` takes the four pacman lookups as `anytype`, as `pacman/repo_deps` does, and is tested with a mock (8 tests) |
| #2 Split `repo.zig` | `repo/clean.zig` (304 lines) holds the clean logic; `repo.zig` dropped to 368 |
| #2 Split `build_cmd.zig` | `commands/clean.zig` (85 lines) holds the clean command |
| #2 Split `pacman.zig`, `solver.zig` | Not done, by decision: their seams are methods of duck-typed interfaces, so a split would cost forwarders and `anytype` for ~35–60 lines. Both are accepted as they are |

`repo/clean.zig` imports `repo.zig`, while `repo.zig` doesn't import it: it's a client in a subdirectory, re-exported by `core/root.zig` as `repo_clean`, not a sub-module behind the `repo` façade. This keeps acyclicity, but differs from the `pacman/` and `solver/` families. See [Minor structural observations](#minor-structural-observations).

### Search

**Commits:** `83ff256`, `dc517ba`, `00493ce`, `17179f6`, `43585c9`, `b70413c`, `e59da6a`, `fc9cc11`

| Change | Effect on structure |
|---|---|
| Search and info show the installed version, colored by `vercmp` | `commands/query → core/alpm` |
| `pacsaur -Ss` drops the local AUR repository from pacman's output | New `pacsaur/search.zig`, tested (5 tests) |
| Terms are POSIX extended regexes, matched like `pacman -Ss` | New `core/search_term.zig` with libc's `regcomp`/`regexec` through a second translate-c module, `regex_c` |
| The AUR is queried with the longest literal run, once per top-level alternative, and every term filters | `search_term.pickQuery`, `Filter`; `query.search` merges the results |
| `SearchField.matchesSubstring` says which fields the AUR matches by substring | The AUR rule lives in `core/aur`, not in the command |
| The AUR's result cap is `error.TooManyResults` | `registry` treats it like other rejected provider searches |
| `--` ends aurodle's options; the locale comes from the environment | `aurodle/main` parser; `search_term.useUserLocale` from both `main`s |

`regex_t` is opaque to Zig's translate-c, so `search_term` keeps compiled patterns in a 128-byte buffer (the struct is 64 bytes on glibc and musl), on the heap so they never move.

### Single-writer lock

**Commit:** `f1d96d1`

`core/lock.zig` takes a non-blocking exclusive `flock` on `aurodle.lock` in the cache root. The kernel releases it when the process ends, however it ends. Which commands take it is decided at the edges:
- `aurodle/main`: `Operation.changesState(flags)`.
- `pacsaur/route`: `AurOp.changesState` and `Plan.changesAurState`. `pacsaur/main` takes the lock before its first step.
- `commands/types.lockCacheRoot` reports the failure for both.

### Ctrl+C during builds

**Commit:** `df56438`

makepkg writes packages straight into `PKGDEST`, the repository directory, and leaves a half-written file when interrupted; the next run took it for built. `core/interrupt.zig` catches SIGINT for the duration of `buildLoop`, with `SA_RESTART`, so waits for children continue. `build_execute.removeInterruptedOutput` deletes the files the interrupted build wrote. Prompts and the review keep the default action.

---

## Test coverage

`zig build test`: **520 / 520** pass, in five binaries:

| Binary | status13 | status14 |
|---|---:|---:|
| `core` | 340 | 363 |
| `ui` | 22 | 22 |
| `commands` | 41 | 43 |
| `aurodle` | 33 | 37 |
| `pacsaur` | 40 | 55 |

| Status | Files |
|---|---|
| **Well tested** | As in status13, plus **`core/search_term`** (18), **`pacsaur/classify`** (8), **`pacsaur/search`** (5), `core/repo/clean` (through `repo/tests`), `core/lock`, `core/interrupt` |
| **Partially tested** | `commands/build_cmd`, `build_execute` (+ `removeInterruptedOutput`), `build_install`, `query` (sorting and installed versions, not `search` itself), `types`, `stack` |
| **No tests** | `commands/status` (161), `commands/build_review` (144), **`commands/clean`** (85). All three are mostly I/O and prompts. |
| **No tests needed** | `provider`, `source`, `plan` (type definitions), `ui/output` (writers), `pacman/provides` |

`pacsaur/classify` moved from "No tests" to "Well tested". `query.search` has no test because it calls the concrete `aur.Client`. Its decisions (query choice, filtering) are in `search_term` and `aur.SearchField`, which are tested.

Sentrux's 23.9% reflects how the tool detects tests, not real coverage. Inline `test` blocks are not counted.

---

## What is stable and well-structured

- **Zero dependency cycles**, on the raw scan and on the full graph.
- **Perfect acyclicity score** (10000), held since status10.
- **Depth 9** on the full graph, unchanged with five new files.
- **No production file above 600 lines** besides the two accepted ones.
- **Compiler-enforced boundaries:** `core` → nothing, `ui` → `core`, `commands` → `core` + `ui`.
- **C interop stays in `core`**, one translate-c module per C library, each wrapped by one file: `alpm`, `search_term`.
- **Policy stays at the edges.** Which commands lock is decided in each frontend's command model (`Operation`, `AurOp`); `core/lock` only knows how.

---

## Minor structural observations

Closed:
- **`pacsaur/classify` untested.** Done in `99679bb`.
- **Four files at or above 600 production lines.** `repo` and `build_cmd` were split; `pacman` and `solver` are accepted.

By design:
- **`core/devel.zig → core/git/test_repo.zig`** is imported only by tests. Sentrux counts it as a production edge.
- **Buffered stdout lives in `core/utils`.** See status13.
- **`repo/clean` imports its parent `repo.zig`.** It's a client of `repo`, not a sub-module behind it, so the rule "sub-modules must not import their façade" doesn't apply. It would become a cycle only if `repo.zig` ever imported `repo/clean`.
- **`commands/query → core/alpm`.** A command reaching the FFI layer directly, for `vercmp`, which is a pure function.

New:
- **`commands/build_execute.zig` is at 555 production lines** and grew by 53 this round. Its package-file helpers (`packageList`, `allPackagesBuilt`, `existingPaths`, `collectBuiltPackagePaths`, `removeInterruptedOutput`, about 150 lines) form a natural seam.
- **`commands/query.zig` grew by 55** to 412, from installed versions and search.
- **Process-wide state in `core`:** the SIGINT flag and the locale. See [Layers](#layers).

---

## Recommended next steps

### Immediate (Low Effort)

None. The status13 follow-ups are done or accepted.

### Medium Term

1. **Split `build_execute.zig` when it crosses 600.** Move the package-file helpers into `commands/build_files.zig`; the build loop keeps the control flow.
2. **Test `query.search` when next touching it.** Make it generic over the AUR client type, as `RegistryImpl` is, so a mock client can stand in, and test the query choice, the merging of per-alternative results and the filtering in one place.

### Long Term / Monitor

3. **Keep `build_context`, `query_context`, `stack` and `types` below `solver`.** New plan settings go into `SolverOptions` and `Flags.solverOptions()`.
4. **Keep frontends thin.** New pacman-style behaviour belongs in `pacsaur/route` (policy) or `commands` (execution), not in `pacsaur/main`.
5. **Keep acyclicity at 0.** New sub-modules must not import their façade, and a façade must not import a client such as `repo/clean`.
6. **Keep process-wide state small and explicit.** Signal handling and the locale are set from one place each; new global state should follow that pattern.
7. **Don't chase modularity or equality.** Small focused files like `lock` and `interrupt` lower equality slightly; that is fine.
8. **Measure trends with a raw scan** of a clean export, compared with this round's raw numbers (QS 8164, 160 edges, depth 2, propagation 6.29%). Check cycles, file sizes and new cross-module imports by eye.

---

## Appendix: Sentrux raw data

```
Scanned:            2026-12-02, raw scans of git archive exports

HEAD (2f54ccd):
  Files:              150
  Import edges:       160
  Lines:              41,343
  Quality signal:     0.8164
  Root causes:
    Acyclicity:       1.000  (raw 0)
    Modularity:       0.437  (score 6248)  → BOTTLENECK
    Depth:            2      (score 8000)
    Equality:         0.245  (score 7552)
    Redundancy:       0.039  (score 9608)
  Cross-module edges: 41
  Coverage:           27 / 113 source files (23.9%), 37 test files
  DSM:
    Size:             70
    Above diagonal:   0      (no cycles)
    Below diagonal:   160
    Same level:       0
    Clusters:         0
    Density:          3.31%
    Propagation cost: 6.29%
    Level breaks:     9

Baseline (deafaaf), rescanned:
  QS 0.8171, 148 edges, depth 2, modularity 0.431, equality 0.237,
  propagation 7.40%, DSM size 63. Same as status13 raw, except the file
  count: 141 here, 143 in status13. Edges and every score are identical.

Raw edges added (+12):
  core/root → {interrupt, lock, repo/clean, search_term}   (re-exports)
  commands/root → clean
  core/repo/clean → {repo, utils}
  core/repo/tests → repo/clean                               (test-only)
  commands/clean → {types, build_context}
  pacsaur/main → search
  pacsaur/search → classify

Git (90 days):
  Commits analysed:    138
  Files with churn:    69
  Hotspots:            30
  Coupling pairs:      42
  Single-author ratio: 1.0

Commit scans (raw):
  deafaaf  QS 0.8171  mod 0.431  eq 0.237  prop 7.40%  141 files  148 edges
  99679bb  QS 0.8174  mod 0.431  eq 0.236  prop 7.40%  143 files  148 edges
  fa1d726  QS 0.8172  mod 0.430  eq 0.236  prop 7.14%  145 files  154 edges
  dc517ba  QS 0.8185  mod 0.440  eq 0.237  prop 6.97%  146 files  156 edges
  17179f6  QS 0.8175  mod 0.439  eq 0.241  prop 6.63%  148 files  158 edges
  f1d96d1  QS 0.8167  mod 0.438  eq 0.245  prop 6.46%  149 files  159 edges
  2f54ccd  QS 0.8164  mod 0.437  eq 0.245  prop 6.29%  150 files  160 edges
```
