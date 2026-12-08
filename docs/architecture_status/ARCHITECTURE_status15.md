# Aurodle — Architecture Status 15

> Reflects `main` at `f7c6e95` (2026-12-08): 18 commits after status14, 5 of them touching `src/`.
> They cover the PGP key import, the check of reused package files, packages moved to the official repositories, trust warnings in the review, and `AUR_URL`.
> Supersedes `ARCHITECTURE_status14.md`.

**Module dependency graph:** [`docs/architecture_status/module-graph_status15.md`](module-graph_status15.md)

---

## Measurement

As in status14:

- **The numbers are raw scans** of clean exports (`git archive`) of `main`, compared with status14's raw numbers. They track trends, not exact values.
- **What the raw scan can't see is checked by eye:** new cross-module imports, cycles, depth and file sizes. The module graph draws every edge, from reading the imports.
- **The baseline reproduces.** A raw scan of `2f54ccd` gives the status14 raw numbers again: QS 8164, 160 edges, depth 2, propagation 6.29%, DSM size 70.

---

## Sentrux health metrics

| Dimension | status14 *raw* | status15 *raw* | Assessment |
|---|---|---|---|
| **Quality Signal** | 0.8164 | **0.8147** | → −17, flat |
| **Bottleneck** | Modularity | Modularity | → |
| **Acyclicity** | 1.000 | 1.000 | → Still perfect; also on the full graph, checked by eye |
| **Depth** | 2 | 2 | → 9 on the full graph, unchanged |
| **Modularity** | 0.437 (6248) | 0.429 (6192) | ↓ Most new edges go to `core/utils` and `core/aur_url` |
| **File Size Equality** | 0.245 (7552) | 0.244 (7563) | → |
| **Redundancy** | 0.039 | 0.042 | ↓ A slice-contains helper now exists five times, see [Minor structural observations](#minor-structural-observations) |
| **Cross-Module Edges** | 41 / 160 | 43 / 171 | → |
| **Test Coverage (sentrux)** | 27 / 113 (23.9%) | 29 / 120 (24.2%) | Still misleading, see [Test coverage](#test-coverage) |
| **Propagation Cost** | 6.29% | 5.98% | ↓ −0.31pp, from more files, as in status14 |

Raw scan: 157 files · 171 import edges · DSM size 75 · 42,888 lines

**Summary:**
- **The structure held.** Five features moved the quality signal by 17 points, mostly from modularity and redundancy.
- **Every new core file is a leaf or near one.** `trust` and `aur_url` import only `std`; `pgp` and `repo/check` import only `utils`. Depth stays at 9.
- **The two files status14 watched grew again.** `build_execute.zig` is at 577 production lines (+22), `build_cmd.zig` at 542 (+14). The first will cross 600 with the next feature it takes.
- **The accepted files grew too.** `pacman.zig` is at 648 (+29, `movedToOfficial`), `solver.zig` at 607 (+5, trust facts on build entries).
- **Small duplication crept in:** five private copies of "does this slice of strings contain a name", three of them new.

---

## Commit-by-commit metrics (raw scans)

| Commit | Change | QS | Equality | Modularity | Redundancy | Propagation | Edges | Files |
|---|---|---:|---:|---:|---:|---:|---:|---:|
| `2f54ccd` | status14 baseline | 8164 | 0.245 | 0.437 | 0.039 | 6.29% | 160 | 150 |
| `3adc47b` | PGP key import (`pgp`, `build_pgp`) | 8171 | 0.244 | 0.441 | 0.040 | 6.06% | 164 | 154 |
| `c63aaff` | Damaged package files (`repo/check`) | 8161 | 0.242 | 0.433 | 0.040 | 5.94% | 166 | 155 |
| `47ccd01` | Packages moved to official repositories | 8158 | 0.241 | 0.433 | 0.043 | 5.94% | 166 | 155 |
| `d9bb4a9` | Trust warnings (`trust`) | 8150 | 0.244 | 0.431 | 0.042 | 5.87% | 168 | 156 |
| `b7f7a69` | `AUR_URL` (`aur_url`) | 8147 | 0.244 | 0.429 | 0.042 | 5.98% | 171 | 157 |

The file count at `3adc47b` includes the two status14 documents, committed after `2f54ccd`.

What moved the numbers:
- **`build_pgp` raised modularity** (0.437 → 0.441): a new file inside `commands/` whose visible edge, to `build_context`, stays in the directory.
- **`repo/check` lowered it** (→ 0.433): its one visible edge, `../utils`, leaves its directory.
- **`47ccd01` raised redundancy** (0.040 → 0.043) without adding an edge: it added `outdated.containsName`, a copy of `build_cmd.containsName`.
- **`aur_url` added three edges** (`aur`, `git`, `core/root` → `aur_url`), the only commit to raise propagation.

---

## Source layout

Only changed and new files are listed:

```
src/
├── core/
│   ├── root.zig              44   + aur_url, pgp, repo_check, trust
│   ├── aur_url.zig           32   NEW  base(): AUR_URL or the official AUR
│   ├── pgp.zig               85   NEW  collectValidPgpKeys, isInKeyring, receiveKeys
│   ├── trust.zig             98   NEW  AurFacts, assess → Signals
│   ├── repo/check.zig       176   NEW  DbSizes (%CSIZE%), isComplete, deleteWithSignature
│   ├── aur.zig              429   RPC URLs from aur_url
│   ├── git.zig              395   + cloneUrl, followAurUrl, accepted/recordMaintainer
│   ├── pacman.zig           770   + movedToOfficial
│   ├── plan.zig             122   + BuildEntry.aur_facts
│   └── solver.zig           607   + fills aur_facts
├── commands/
│   ├── build_pgp.zig        104   NEW  importMissingKeys (Phase 4.3)
│   ├── build_cmd.zig        616   + record maintainers, PGP phase
│   ├── build_execute.zig    657   + packagesReusable
│   ├── build_review.zig     173   + warnTrustSignals
│   ├── outdated.zig         544   + warnMovedToOfficial
│   ├── clean.zig             94   + moved packages count as stale
│   └── query.zig            503   AUR page from aur_url
```

### Production size

Production lines are the lines before a file's first `test` block, as in status14. This table lists every production file above 350 lines:

| File | Production | Total | status14 production | Note |
|---|---:|---:|---:|---|
| `core/pacman.zig` | 648 | 770 | 619 | +29: `movedToOfficial`. Accepted above 600 |
| `core/solver.zig` | 607 | 607 | 602 | +5: trust facts. Accepted at 600 |
| `commands/build_execute.zig` | 577 | 657 | 555 | **+22:** `packagesReusable`. Next to cross 600 |
| `commands/build_cmd.zig` | 542 | 616 | 528 | **+14:** maintainer recording, PGP phase call |
| `core/registry.zig` | 539 | 539 | 539 | |
| `ui/display.zig` | 506 | 605 | 506 | |
| `aurodle/main.zig` | 455 | 735 | 455 | |
| `core/aur.zig` | 429 | 429 | 429 | |
| `core/chroot.zig` | 423 | 581 | 423 | |
| `commands/query.zig` | 413 | 503 | 412 | |
| `pacsaur/args.zig` | 401 | 554 | 401 | |
| `pacsaur/route.zig` | 386 | 603 | 386 | |
| `core/git.zig` | 386 | 395 | 320 | **+66:** `AUR_URL`, maintainer record. See below |
| `core/repo.zig` | 368 | 368 | 368 | |
| `commands/outdated.zig` | 360 | 544 | 337 | +23: moved-package warning |

`core/git.zig` has one inline test, for `isAurLayoutUrl`, in the middle of the file, so the rule cuts it at 317; without that test it has 386 production lines. Its other tests are in `git/tests.zig`.

---

## Layers

The layers are unchanged and still enforced by the compiler.

```
┌──────────────────────────────────────────────────────────────────────┐
│  Frontends          aurodle/main.zig        pacsaur/{main, route,     │
│  (executables)                              args, classify, search}  │
├──────────────────────────────────────────────────────────────────────┤
│  commands module    stack · types · query_context · build_context    │
│  (AUR commands,     query · outdated · analysis · status · clean     │
│   shared)           build_cmd · build_{execute, install, review, pgp}│
├──────────────────────────────────────────────────────────────────────┤
│  ui module          color · output · term · display                  │
├──────────────────────────────────────────────────────────────────────┤
│  core module                                                         │
│   Layer 3 · Resolution   solver (+ graph, topo, conflicts) · registry│
│   Layer 2 · Domain       pacman (+ provides, repo_deps) · devel      │
│                          dep_spec                                    │
│   Layer 1 · Infra        alpm · aur · git · auth · chroot · repo     │
│                          (+ clean, check) · search_term · makepkg    │
│                          pgp · repo_conf · pacman_conf · version     │
│                          plan                                        │
│   Layer 0 · Primitives   utils · provider · source · report          │
│                          lock · interrupt · trust · aur_url          │
└──────────────────────────────────────────────────────────────────────┘
```

New cross-module edges, which the raw scan doesn't see:

| From | To (`core`) | Why |
|---|---|---|
| `commands/build_pgp` | `git`, `pgp`, `plan` | Read `.SRCINFO` from the clones; look up and import keys |
| `commands/build_execute` | `repo_check` | Check package files before reusing them |
| `commands/build_review` | `trust` | Assess the AUR facts of each build entry |
| `commands/query` | `aur_url` | The AUR page in `info` |

`commands/outdated` and `commands/clean` call the new `pacman.movedToOfficial` through edges they already had. Every edge still points down or sideways within a module.

**State kept in the clones.** `git.recordMaintainer` writes `aurodle.maintainer` into each clone's git config once its build files are accepted, and the review reads it back. It's per-package state that lives and dies with the clone, like the accepted `HEAD`, so `clean` needs no change for it.

---

## Depth chain (9 levels)

```
utils            level 0   (core L0)          lock, interrupt, search_term, trust, aur_url  level 0
alpm             level 1   (core L1)          pgp, repo/check  level 1
version          level 2   (core L1)
dep_spec         level 3   (core L2)          repo/clean  level 3
pacman           level 4   (core L2)
registry         level 5   (core L3)          pacsaur/classify  level 5
solver/conflicts level 6   (core L3)          build_context  level 6, pacsaur/search  level 6
solver           level 7   (core L3)          outdated, build_{execute,install,review,pgp}, stack, clean  level 7
analysis         level 8   (commands)         build_cmd, query  level 8
aurodle/main     level 9   (frontend)         pacsaur/main  level 9
```

The chain is the same as in status14. The new imports of existing files are all of leaves: `plan → trust` keeps `plan` at level 1, and `aur`, `git → aur_url` keep both at level 1.

---

## What changed

### PGP key import

**Commit:** `3adc47b`

`core/pgp.zig` parses `validpgpkeys` from a `.SRCINFO` and wraps `gpg --list-keys` and `gpg --recv-keys`. The prompt lives in `commands/build_pgp.zig`, a new pipeline phase after the review, in the pattern of `build_review` and `build_install`. `core` decides nothing and prints nothing.

### Reused package files

**Commit:** `c63aaff`

`core/repo/check.zig` reads `%CSIZE%` per file name from the repository database and checks a package file against it, or with `bsdtar -t` when the database doesn't list it. Like `repo/clean`, it's a client of the repository, re-exported as `core.repo_check`; unlike it, it doesn't import `repo.zig`. `build_execute.packagesReusable` wraps the existing `allPackagesBuilt` at its three call sites.

### Packages moved to the official repositories

**Commit:** `47ccd01`

`pacman.movedToOfficial` lists the local repository's packages that an official database also has. `outdated.collectOutdated` warns about them, and `commands/clean` adds them to the names `repo_clean.findStale` already takes. No new module or edge.

### Trust warnings

**Commit:** `d9bb4a9`

`core/trust.zig` is pure: `assess(facts, accepted, now)` returns the signals, with no I/O. `solver` copies the AUR facts onto `BuildEntry.aur_facts`, `build_review` prints the warnings, and `git` stores the accepted maintainer.

### `AUR_URL`

**Commit:** `b7f7a69`

`core/aur_url.zig` replaces the hard-coded address in `aur`, `git` and `commands/query`. `git.followAurUrl` re-points an origin with the AUR layout before each fetch and leaves other origins alone.

---

## Test coverage

`zig build test`: **537 / 537** pass, in five binaries:

| Binary | status14 | status15 |
|---|---:|---:|
| `core` | 363 | 380 |
| `ui` | 22 | 22 |
| `commands` | 43 | 43 |
| `aurodle` | 37 | 37 |
| `pacsaur` | 55 | 55 |

| Status | Files |
|---|---|
| **Well tested** | As in status14, plus **`core/trust`** (4), **`core/repo/check`** (5), **`core/pgp`** (3), **`core/aur_url`** (2); `git.recordMaintainer`/`acceptedMaintainer` and `isAurLayoutUrl` (1 each) |
| **Partially tested** | `core/pacman` (`movedToOfficial`: one invariant test against the real databases), `commands/build_cmd`, `build_execute` (not `packagesReusable`), `build_install`, `query`, `types`, `stack` |
| **No tests** | `commands/status` (161), `commands/build_review` (173), **`commands/build_pgp`** (104), `commands/clean` (94). All mostly I/O and prompts. |
| **No tests needed** | `provider`, `source`, `plan` (type definitions), `ui/output` (writers), `pacman/provides` |

All new decisions are in `core` and tested there: what counts as a signal (`trust`), complete (`repo/check`), a key (`pgp`), or an AUR-layout origin (`git`). What's untested is the glue that prints and prompts. The exception is `build_pgp`'s bookkeeping, which matches keys to the packages that want them; it calls gpg directly, so it can't be tested without a lookup it can swap out.

Sentrux's 24.2% reflects how the tool detects tests, not real coverage.

---

## What is stable and well-structured

- **Zero dependency cycles**, on the raw scan and on the full graph.
- **Perfect acyclicity score** (10000), held since status10.
- **Depth 9** on the full graph, unchanged with five new files.
- **Compiler-enforced boundaries:** `core` → nothing, `ui` → `core`, `commands` → `core` + `ui`.
- **Decisions in pure functions.** `trust.assess`, `repo_check.parseDbSizes`, `pgp.collectValidPgpKeys` and `aur_url.baseFrom` take values and return values; the commands do the I/O around them.
- **Pipeline phases as files.** The PGP import is its own `build_pgp.zig`, as the review and install phases are, instead of growing `build_cmd`.

---

## Minor structural observations

Closed:
- None of status14's observations was acted on this round.

By design:
- **`core/devel.zig → core/git/test_repo.zig`**, buffered stdout in `core/utils`, `repo/clean → repo`, `commands/query → core/alpm`: see status14.
- **`repo/check` is a second client of the repository** next to `repo/clean`, but it doesn't import `repo.zig`: it takes the database path as a value.
- **Accepted-maintainer state in each clone's git config.** See [Layers](#layers).

New:
- **Five copies of a slice-contains helper:** `pacsaur/classify.contains`, `build_cmd.containsName`, `outdated.containsName`, `build_pgp.containsKey`, `pgp.contains`. Three were added this round; they are the main cause of the redundancy rise.
- **An inline test in the middle of `core/git.zig`.** The `isAurLayoutUrl` test sits between helpers, so the production-line rule cuts the file at 317. `git.zig` keeps its other tests in `git/tests.zig`.
- **`build_execute.zig` at 577** and **`build_cmd.zig` at 542**, both growing every round.
- **`pacman.zig` at 648.** Accepted above 600 in status14, at 619; it grew by 29 this round.

---

## Recommended next steps

### Immediate (Low Effort)

1. **Share one slice-contains helper.** Put it in `core/utils`, for example `containsString(names, name)`, and replace the five copies.
2. **Move the `isAurLayoutUrl` test** to the end of `git.zig`, or make the function public and test it in `git/tests.zig`, as `git` does for everything else.

### Medium Term

3. **Split `build_execute.zig` now.** The package-file helpers (`packageList`, `allPackagesBuilt`, `packagesReusable`, `existingPaths`, `collectBuiltPackagePaths`, `removeInterruptedOutput`, about 180 lines) move into `commands/build_files.zig`; the build loop keeps the control flow. This was status14's recommendation #1, and the file is 23 lines from the trigger.
4. **Keep `build_cmd.zig` to orchestration.** New pipeline steps get their own phase file, as `build_pgp` does. The maintainer recording could move into `build_review`, next to the warnings that read it.
5. **Test `build_pgp`'s key bookkeeping** by passing the keyring lookup in, as `pacsaur/classify` takes its lookups as `anytype`.
6. **Test `query.search` when next touching it.** Status14's #2, still open.

### Long Term / Monitor

7. **Watch `pacman.zig`.** It's accepted above 600, but it grew 29 lines in one round. If it keeps growing, the local-repository queries (`uninstalledAurpkgs`, `uninstalledAurRepoPackages`, `movedToOfficial`, `aurRepoPkgbase`, `aurRepoDepends`) form a seam.
8. **Keep new decisions pure and in `core`.** This round's features all did; new ones should follow `trust` and `repo/check`.
9. **Keep acyclicity at 0, frontends thin, and build/query contexts below `solver`.** As in status14.
10. **Measure trends with a raw scan** of a clean export, compared with this round's raw numbers (QS 8147, 171 edges, depth 2, propagation 5.98%). Check cycles, file sizes and new cross-module imports by eye.

---

## Appendix: Sentrux raw data

```
Scanned:            2026-12-08, raw scans of git archive exports

HEAD (f7c6e95):
  Files:              157
  Import edges:       171
  Lines:              42,888
  Quality signal:     0.8147
  Root causes:
    Acyclicity:       1.000  (raw 0)
    Modularity:       0.429  (score 6192)  → BOTTLENECK
    Depth:            2      (score 8000)
    Equality:         0.244  (score 7563)
    Redundancy:       0.042  (score 9580)
  Cross-module edges: 43
  Coverage:           29 / 120 source files (24.2%), 37 test files
  DSM:
    Size:             75
    Above diagonal:   0      (no cycles)
    Below diagonal:   171
    Same level:       0
    Clusters:         0
    Density:          3.08%
    Propagation cost: 5.98%
    Level breaks:     9

Baseline (2f54ccd), rescanned:
  QS 0.8164, 150 files, 160 edges, depth 2, modularity 0.437, equality 0.245,
  redundancy 0.039, propagation 6.29%, DSM size 70. Identical to status14 raw.

Raw edges added (+11):
  core/root → {aur_url, pgp, repo/check, trust}   (re-exports)
  core/aur → aur_url
  core/git → aur_url
  core/plan → trust
  core/pgp → utils
  core/repo/check → utils
  commands/build_cmd → build_pgp
  commands/build_pgp → build_context

Git (90 days, working tree):
  Commits analysed:    156
  Files with churn:    85
  Hotspots:            30
  Coupling pairs:      45
  Single-author ratio: 1.0

Commit scans (raw):
  2f54ccd  QS 0.8164  mod 0.437  eq 0.245  red 0.039  prop 6.29%  150 files  160 edges
  3adc47b  QS 0.8171  mod 0.441  eq 0.244  red 0.040  prop 6.06%  154 files  164 edges
  c63aaff  QS 0.8161  mod 0.433  eq 0.242  red 0.040  prop 5.94%  155 files  166 edges
  47ccd01  QS 0.8158  mod 0.433  eq 0.241  red 0.043  prop 5.94%  155 files  166 edges
  d9bb4a9  QS 0.8150  mod 0.431  eq 0.244  red 0.042  prop 5.87%  156 files  168 edges
  b7f7a69  QS 0.8147  mod 0.429  eq 0.244  red 0.042  prop 5.98%  157 files  171 edges
  f7c6e95  identical to b7f7a69 (documentation only)
```
