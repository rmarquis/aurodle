# Aurodle — Module Dependency Graph

> Reflects `main` at `2f54ccd` (2026-12-02): regex search, the single-writer lock, Ctrl+C handling during builds, and the status13 file splits.
> Supersedes `module-graph_status13.md`.
> Sentrux scan: 2026-12-02, raw scan of a clean export. Quality signal **8164** raw (status13 raw: 8171). See [Measurement](ARCHITECTURE_status14.md#measurement).
>
> **Conventions:**
> - **Edges are file-level and resolved by reading the imports.** `@import("core").pacman`, and `core.pacman` through `const core = @import("core")`, are both drawn as an edge to `core/pacman.zig`. Sentrux misses these edges; this graph doesn't. Since status14 they are checked by eye, not by script.
> - **`ui/color` and `ui/output`** are imported by nearly every command and by both `main`s. Only the edges from inside `ui` are drawn. The edges from `commands/*`, `aurodle/main` and `pacsaur/main` are omitted for readability.
> - **Module roots** (`core/root.zig`, `ui/root.zig`, `commands/root.zig`) only re-export and discover tests, so they are omitted.
> - **Test-only files** (`*/tests.zig`, `*/mocks.zig`, `git/test_repo.zig`) have dashed borders and are not drawn as edge targets.
> - **Thick arrows (`==>`)** mark one longest dependency chain (depth 9). Other chains of the same length are listed below the graph.
> - **New in status14** are marked with ★ in their label.

```mermaid
flowchart TD
    %% ── External systems ──────────────────────────────────────────────────
    C_libalpm(["libalpm\n(C library)"])
    AUR_API(["AUR RPC\n(HTTPS)"])
    AUR_status(["status.archlinux.org\n(HTTPS)"])
    devtools(["devtools\nmkarchroot · makechrootpkg"])
    pacman_bin(["pacman\n(child process)"])
    C_regex(["libc regex · locale\n(C library)"])

    %% ══ core module (src/core/) — no terminal I/O ═════════════════════════
    subgraph CORE["core module · src/core/"]
        subgraph L0["Layer 0 · Primitives"]
            utils["utils\nIo · process execution\nparallelFor · buffered stdout"]
            provider["provider\nProviderCandidate\nProviderChooser"]
            source["source\nSource enum"]
            report["report\nReporter · Level"]
            lock["★ lock\nflock on aurodle.lock"]
            interrupt["★ interrupt\nSIGINT during builds"]
        end

        subgraph L1["Layer 1 · Infrastructure"]
            alpm["alpm\nlibalpm FFI · hasGroup"]
            aur["aur\nAUR HTTP client"]
            git["git\nclone / fetch\napplyUpstream"]
            auth["auth\nsudo / su wrapper\ncachesCredentials"]
            chroot["chroot\nclean chroot setup"]
            subgraph repo_grp["repo (+ clean client)"]
                repo["repo\nlocal pacman repo\nrepo-add"]
                repo_clean["★ repo/clean\nstale clones · packages\nrepo-remove"]
            end
            search_term["★ search_term\nPOSIX regex · literal runs\nper-alternative queries"]
            makepkg["makepkg\nmakepkg.conf parsing"]
            repo_conf["repo_conf\nrepo name derivation"]
            pacman_conf["pacman_conf\nPacmanConf"]
            version["version\nVersionConstraint"]
            plan["plan\nBuildPlan · SolverOptions\nstale_repo_deps"]
        end

        subgraph L2["Layer 2 · Domain"]
            subgraph pacman_grp["pacman (façade + sub-modules)"]
                pacman["pacman.zig\ninstalled / sync queries\nisOfficialGroup"]
                p_provides["pacman/provides\nProvidesIndex"]
                p_repo_deps["pacman/repo_deps\ntransitive repo deps"]
            end
            devel["devel\nVCS version check"]
            dep_spec["dep_spec\nDepSpec · parseDep"]
        end

        subgraph L3["Layer 3 · Resolution"]
            registry["registry\nmulti-source lookup"]
            subgraph solver_grp["solver (façade + sub-modules)"]
                solver["solver.zig\nBFS · plan assembly\nstale local-repo deps"]
                s_graph["solver/graph\nDepGraph"]
                s_topo["solver/topo\npostOrder · build units\ncheckBuildCycles"]
                s_conflicts["solver/conflicts\nconflict detection"]
            end
        end
    end

    %% ══ ui module (src/ui/) — imports core only ══════════════════════════
    subgraph UI["ui module · src/ui/"]
        color["color\nANSI styling"]
        output["output\nStdWriter · ErrWriter\nstderrReporter"]
        term["term\nconfirm · provider prompts"]
        display["display\ndisplayPlan · fmtSize"]
    end

    %% ══ commands module (src/commands/) — imports core + ui ═══════════════
    subgraph CMD["commands module · src/commands/ (AUR commands shared by both frontends)"]
        types["types\nFlags · solverOptions\nfilterIgnored"]
        stack["stack\nStack: repo · libalpm\nregistry · auth"]
        q_ctx["query_context\nQueryContext"]
        b_ctx["build_context\nBuildContext"]
        outdated["outdated\ncollectOutdated\n--all: uninstalled repo pkgs"]
        query["query\ninfo · search · outdated\ninstalled versions"]
        analysis["analysis\nresolve · buildorder\nwriteBuildOrder"]
        status["status\nArch status page"]
        build_cmd["build_cmd\nclone · sync · upgrade\nsystemUpgrade"]
        cmd_clean["★ clean\nclean command"]
        b_execute["build_execute\nmakepkg · makechrootpkg\nCtrl+C cleanup"]
        b_install["build_install\npacman invocations"]
        b_review["build_review\nPKGBUILD review"]
    end

    %% ══ Frontends ═════════════════════════════════════════════════════════
    subgraph FE_A["aurodle executable · src/aurodle/"]
        a_main["aurodle/main\nCLI parse · help · dispatch"]
    end
    subgraph FE_P["pacsaur executable · src/pacsaur/"]
        p_main["pacsaur/main\nrun steps: pacman, then AUR"]
        p_args["pacsaur/args\npacman argv → Invocation"]
        p_route["pacsaur/route\nInvocation → Plan\n(routing policy)"]
        p_classify["pacsaur/classify\nofficial vs AUR target"]
        p_search["★ pacsaur/search\n-Ss output without\nthe local repo"]
    end

    %% ── Test files (dashed) ──────────────────────────────────────────────
    s_tests["solver/tests\n+ solver/mocks"]
    r_tests["registry/tests\n+ registry/mocks"]
    pt["pacman/tests\n+ pacman/mocks"]
    rt["repo/tests"]
    gt["git/tests\n+ git/test_repo"]
    at["aur/tests"]

    %% ── External links ───────────────────────────────────────────────────
    alpm --> C_libalpm
    aur  --> AUR_API
    status --> AUR_status
    chroot --> devtools
    p_main --> pacman_bin
    search_term --> C_regex

    %% ── Critical path (depth 9) ──────────────────────────────────────────
    a_main ==> analysis
    analysis ==> solver
    solver ==> s_conflicts
    s_conflicts ==> registry
    registry ==> pacman
    pacman ==> dep_spec
    dep_spec ==> version
    version ==> alpm
    alpm ==> utils

    %% ── core: Layer 1 ────────────────────────────────────────────────────
    aur --> utils
    git --> utils
    auth --> utils
    chroot --> auth & report & utils
    repo --> makepkg & repo_conf & report & utils
    repo_clean --> repo & utils
    makepkg --> utils
    repo_conf --> utils
    pacman_conf --> alpm & utils
    plan --> provider & source

    %% ── core: Layer 2 ────────────────────────────────────────────────────
    pacman --> alpm & pacman_conf & provider & repo_conf & version & p_provides & p_repo_deps
    p_provides --> alpm & provider
    p_repo_deps --> provider
    devel --> git & utils

    %% ── core: Layer 3 ────────────────────────────────────────────────────
    registry --> alpm & aur & dep_spec & devel & provider & source
    solver --> aur & plan & registry & s_graph & s_topo & version
    s_graph --> aur & source
    s_topo --> s_graph
    s_conflicts --> plan & s_graph

    %% ── ui ───────────────────────────────────────────────────────────────
    output --> color & report & utils
    term --> color & provider & utils
    display --> color & output & devel & pacman & plan

    %% ── commands (edges to ui/color and ui/output omitted) ──────────────
    types --> aur & lock & plan & term
    stack --> types & b_ctx & aur & auth & pacman & registry & repo & term
    q_ctx --> types & aur & pacman & registry
    b_ctx --> types & aur & auth & pacman & registry & repo
    outdated --> types & b_ctx & devel & git & pacman & registry & utils
    query --> types & q_ctx & b_ctx & outdated & alpm & aur & devel & pacman & registry & search_term
    analysis --> types & b_ctx & display & registry & source
    status --> utils
    build_cmd --> types & b_ctx & q_ctx & b_execute & b_install & b_review & outdated & display & term & aur & devel & git & interrupt & pacman & repo & utils
    cmd_clean --> types & b_ctx & repo & repo_clean & term
    b_execute --> types & b_ctx & auth & chroot & devel & git & interrupt & plan & repo & utils
    b_install --> types & b_ctx & pacman & plan & registry & repo & term & utils
    b_review --> b_ctx & git & plan & term & utils

    %% ── frontends (edges to ui/output omitted) ───────────────────────────
    a_main --> types & stack & q_ctx & query & build_cmd & cmd_clean & status & aur & git & lock & search_term & utils
    p_main --> p_args & p_route & p_classify & p_search & types & stack & q_ctx & query & build_cmd & cmd_clean & aur & auth & git & lock & makepkg & search_term & utils
    p_search --> p_classify
    p_route --> p_args & p_classify & types & aur
    p_classify --> pacman & makepkg & repo_conf

    %% ── test file edges (dashed, not targets) ───────────────────────────
    s_tests -.-> solver
    r_tests -.-> registry
    pt -.-> pacman
    pt -.-> p_repo_deps
    rt -.-> repo
    rt -.-> repo_clean
    gt -.-> git
    at -.-> aur

    %% ── styling ──────────────────────────────────────────────────────────
    classDef external  fill:#1a1a2e,stroke:#4a4a8a,color:#aaaaff
    classDef prim      fill:#1e3a2f,stroke:#3a7a5a,color:#aaffcc
    classDef infra     fill:#2a2a1e,stroke:#7a7a3a,color:#ffffaa
    classDef domain    fill:#2a1e2a,stroke:#7a3a7a,color:#ffaaff
    classDef resolv    fill:#2a1e1e,stroke:#8a3a3a,color:#ffaaaa
    classDef uimod     fill:#1e2a2a,stroke:#3a8a8a,color:#aaffff
    classDef cmd       fill:#1e2a3a,stroke:#3a6a9a,color:#aaccff
    classDef entry     fill:#3a2a1e,stroke:#9a6a3a,color:#ffccaa
    classDef testonly  fill:#1a1a1a,stroke:#5a5a5a,color:#aaaaaa,stroke-dasharray: 5 5

    class C_libalpm,AUR_API,AUR_status,devtools,pacman_bin,C_regex external
    class utils,provider,source,report,lock,interrupt prim
    class alpm,aur,git,auth,chroot,repo,repo_clean,search_term,makepkg,repo_conf,pacman_conf,version,plan infra
    class pacman,p_provides,p_repo_deps,devel,dep_spec domain
    class registry,solver,s_graph,s_topo,s_conflicts resolv
    class color,output,term,display uimod
    class types,stack,q_ctx,b_ctx,outdated,query,analysis,status,build_cmd,cmd_clean,b_execute,b_install,b_review cmd
    class a_main,p_main,p_args,p_route,p_classify,p_search entry
    class s_tests,r_tests,pt,rt,gt,at testonly
```

## Depth chain (9 levels)

Levels count import steps from a leaf, as sentrux does, on the graph above. The longest chains are unchanged from status13: they share the core segment `registry → pacman → dep_spec → version → alpm → utils` and differ only above `registry`:

```
utils → alpm → version → dep_spec → pacman → registry →
    solver/conflicts → solver → {analysis, build_cmd} → {aurodle/main, pacsaur/main}   (drawn ==>)
    build_context → {outdated, build_execute, build_install, build_review, clean} → {build_cmd, query} → {aurodle/main, pacsaur/main}
```

Every new file sits below the files that import it, so no chain grew.

All production files by level (★ new in status14):

| Level | core | ui | commands | frontends |
|---:|---|---|---|---|
| 0 | `utils`, `provider`, `source`, `report`, ★`lock`, ★`interrupt`, ★`search_term` | `color` | | `pacsaur/args` |
| 1 | `alpm`, `aur`, `auth`, `git`, `makepkg`, `plan`, `repo_conf`, `pacman/repo_deps` | `output`, `term` | | |
| 2 | `chroot`, `devel`, `pacman_conf`, `pacman/provides`, `repo`, `solver/graph`, `version` | | `types`, `status` | |
| 3 | `dep_spec`, `solver/topo`, ★`repo/clean` | | | |
| 4 | `pacman` | | | |
| 5 | `registry` | `display` | | `pacsaur/classify` |
| 6 | `solver/conflicts` | | `build_context`, `query_context` | `pacsaur/route`, ★`pacsaur/search` |
| 7 | `solver` | | `build_execute`, `build_install`, `build_review`, `outdated`, `stack`, ★`clean` | |
| 8 | | | `analysis`, `build_cmd`, `query` | |
| 9 | | | | `aurodle/main`, `pacsaur/main` |

`search_term` imports only `std` and the translated C header `regex_c`, so it is a leaf like `lock` and `interrupt`. `commands/types` gained `→ lock` and stays at level 2.

## What changed since status13

### Structural changes

| Change | status13 | status14 |
|---|---|---|
| Repository cleaning | In `core/repo.zig` (671 lines) | `core/repo/clean.zig`, a client of `repo.zig` re-exported as `core.repo_clean`; `repo.zig` is 368 lines |
| `clean` command | In `commands/build_cmd.zig` | `commands/clean.zig` (`clean_cmd`) |
| Search terms | Substrings; first term sent to the AUR | `core/search_term.zig`: POSIX regexes through libc, longest literal run, one query per top-level alternative |
| C interop | `alpm_c` (libalpm) | + `regex_c` (`regex.h`, `locale.h`), a second `addTranslateC` in `build.zig` |
| Concurrent runs | Unguarded | `core/lock.zig`: `flock` on `aurodle.lock` in the cache root, taken by commands that change state |
| Ctrl+C during builds | Default action: aurodle dies, makepkg leaves a half-written package in `PKGDEST` | `core/interrupt.zig` catches SIGINT in the build loop; `build_execute` removes the interrupted build's files |
| `pacsaur -Ss` | pacman's output as is | `pacsaur/search.zig` drops the local AUR repository's entries |
| `pacsaur/classify` | Untested | `sourceOf` takes the pacman lookups as `anytype`; 8 tests |

### Edges added and removed

Only production edges are listed.

| Edge | Change |
|---|---|
| `repo/clean → {repo, utils}` | added (split from `repo.zig`) |
| `commands/clean → {types, build_context, repo, repo/clean, term, output}` | added (split from `build_cmd`) |
| `{aurodle/main, pacsaur/main} → commands/clean` | added (dispatch `clean` there) |
| `commands/query → {alpm, search_term}` | added (`vercmp` for installed versions; regex search) |
| `{aurodle/main, pacsaur/main} → search_term` | added (`useUserLocale` at startup) |
| `{commands/types, aurodle/main, pacsaur/main} → lock` | added |
| `{build_cmd, build_execute} → interrupt` | added |
| `pacsaur/main → pacsaur/search`, `pacsaur/search → pacsaur/classify` | added |
| `search_term → regex_c` | added (C header module) |

No edge was removed: `build_cmd` still imports `repo` for the build pipeline.

### Metric shifts (raw scans)

| Metric | status13 raw | status14 raw | Change |
|---|---|---|---|
| Quality signal | 8171 | 8164 | −7 |
| Bottleneck | Modularity | Modularity | → |
| Depth (raw) | 2 | 2 | → |
| Modularity | 0.431 | 0.437 | +0.006 |
| Equality | 0.237 | 0.245 | score 7628 → 7552 |
| Propagation cost | 7.40% | 6.29% | −1.11pp, mostly from more files (see the status doc) |
| Import edges | 148 | 160 | +12 |

### DSM (raw scan)

| Metric | status13 raw | status14 raw |
|---|---|---|
| Size | 63 | 70 |
| Above diagonal | 0 | 0 |
| Below diagonal | 148 | 160 |
| Same level | 0 | 0 |
| Clusters | 0 | 0 |
| Level breaks | 9 | 9 |

Zero cycles and zero same-level edges are held, on the raw scan and on the graph above.
