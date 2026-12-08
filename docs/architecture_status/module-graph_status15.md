# Aurodle — Module Dependency Graph

> Reflects `main` at `f7c6e95` (2026-12-08): the PGP key import, the check of reused package files, packages moved to the official repositories, trust warnings in the review, and `AUR_URL`.
> Supersedes `module-graph_status14.md`.
> Sentrux scan: 2026-12-08, raw scan of a clean export. Quality signal **8147** raw (status14 raw: 8164). See [Measurement](ARCHITECTURE_status15.md#measurement).
>
> **Conventions:**
> - **Edges are file-level and resolved by reading the imports.** `@import("core").pacman`, and `core.pacman` through `const core = @import("core")`, are both drawn as an edge to `core/pacman.zig`. Sentrux misses these edges; this graph doesn't. Since status14 they are checked by eye, not by script.
> - **`ui/color` and `ui/output`** are imported by nearly every command and by both `main`s. Only the edges from inside `ui` are drawn. The edges from `commands/*`, `aurodle/main` and `pacsaur/main` are omitted for readability.
> - **Module roots** (`core/root.zig`, `ui/root.zig`, `commands/root.zig`) only re-export and discover tests, so they are omitted.
> - **Test-only files** (`*/tests.zig`, `*/mocks.zig`, `git/test_repo.zig`) have dashed borders and are not drawn as edge targets.
> - **Thick arrows (`==>`)** mark one longest dependency chain (depth 9). Other chains of the same length are listed below the graph.
> - **New in status15** are marked with in their label.

```mermaid
flowchart TD
    %% ── External systems ──────────────────────────────────────────────────
    C_libalpm(["libalpm\n(C library)"])
    AUR_API(["AUR RPC\n(HTTPS)"])
    AUR_status(["status.archlinux.org\n(HTTPS)"])
    devtools(["devtools\nmkarchroot · makechrootpkg"])
    pacman_bin(["pacman\n(child process)"])
    C_regex(["libc regex · locale\n(C library)"])
    gpg_bin(["gpg\n(child process)"])

    %% ══ core module (src/core/) — no terminal I/O ═════════════════════════
    subgraph CORE["core module · src/core/"]
        subgraph L0["Layer 0 · Primitives"]
            utils["utils\nIo · process execution\nparallelFor · buffered stdout"]
            provider["provider\nProviderCandidate\nProviderChooser"]
            source["source\nSource enum"]
            report["report\nReporter · Level"]
            lock["lock\nflock on aurodle.lock"]
            interrupt["interrupt\nSIGINT during builds"]
            trust["★ trust\nAurFacts · assess\nno I/O"]
            aur_url["★ aur_url\nAUR_URL or the AUR"]
        end

        subgraph L1["Layer 1 · Infrastructure"]
            alpm["alpm\nlibalpm FFI · hasGroup"]
            aur["aur\nAUR HTTP client"]
            git["git\nclone / fetch · applyUpstream\nfollowAurUrl · maintainer"]
            auth["auth\nsudo / su wrapper\ncachesCredentials"]
            chroot["chroot\nclean chroot setup"]
            subgraph repo_grp["repo (+ clean, check clients)"]
                repo["repo\nlocal pacman repo\nrepo-add"]
                repo_clean["repo/clean\nstale clones · packages\nrepo-remove"]
                repo_check["★ repo/check\n%CSIZE% · bsdtar -t\ndamaged files"]
            end
            search_term["search_term\nPOSIX regex · literal runs\nper-alternative queries"]
            makepkg["makepkg\nmakepkg.conf parsing"]
            pgp["★ pgp\nvalidpgpkeys · gpg"]
            repo_conf["repo_conf\nrepo name derivation"]
            pacman_conf["pacman_conf\nPacmanConf"]
            version["version\nVersionConstraint"]
            plan["plan\nBuildPlan · SolverOptions\naur_facts"]
        end

        subgraph L2["Layer 2 · Domain"]
            subgraph pacman_grp["pacman (façade + sub-modules)"]
                pacman["pacman.zig\ninstalled / sync queries\nmovedToOfficial"]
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
        outdated["outdated\ncollectOutdated\nmoved-package warning"]
        query["query\ninfo · search · outdated\ninstalled versions"]
        analysis["analysis\nresolve · buildorder\nwriteBuildOrder"]
        status["status\nArch status page"]
        build_cmd["build_cmd\nclone · sync · upgrade\nsystemUpgrade"]
        cmd_clean["clean\nclean command"]
        b_execute["build_execute\nmakepkg · makechrootpkg\nreused-file check"]
        b_install["build_install\npacman invocations"]
        b_review["build_review\nPKGBUILD review\ntrust warnings"]
        b_pgp["★ build_pgp\nPGP key import"]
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
        p_search["pacsaur/search\n-Ss output without\nthe local repo"]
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
    pgp --> gpg_bin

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
    aur --> utils & aur_url
    git --> utils & aur_url
    auth --> utils
    chroot --> auth & report & utils
    repo --> makepkg & repo_conf & report & utils
    repo_clean --> repo & utils
    repo_check --> utils
    pgp --> utils
    makepkg --> utils
    repo_conf --> utils
    pacman_conf --> alpm & utils
    plan --> provider & source & trust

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
    query --> types & q_ctx & b_ctx & outdated & alpm & aur & aur_url & devel & pacman & registry & search_term
    analysis --> types & b_ctx & display & registry & source
    status --> utils
    build_cmd --> types & b_ctx & q_ctx & b_execute & b_install & b_review & b_pgp & outdated & display & term & aur & devel & git & interrupt & pacman & repo & utils
    cmd_clean --> types & b_ctx & repo & repo_clean & term
    b_execute --> types & b_ctx & auth & chroot & devel & git & interrupt & plan & repo & repo_check & utils
    b_install --> types & b_ctx & pacman & plan & registry & repo & term & utils
    b_review --> b_ctx & git & plan & term & trust & utils
    b_pgp --> b_ctx & git & pgp & plan & term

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
    rt -.-> repo_check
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

    class C_libalpm,AUR_API,AUR_status,devtools,pacman_bin,C_regex,gpg_bin external
    class utils,provider,source,report,lock,interrupt,trust,aur_url prim
    class alpm,aur,git,auth,chroot,repo,repo_clean,repo_check,pgp,search_term,makepkg,repo_conf,pacman_conf,version,plan infra
    class pacman,p_provides,p_repo_deps,devel,dep_spec domain
    class registry,solver,s_graph,s_topo,s_conflicts resolv
    class color,output,term,display uimod
    class types,stack,q_ctx,b_ctx,outdated,query,analysis,status,build_cmd,cmd_clean,b_execute,b_install,b_review,b_pgp cmd
    class a_main,p_main,p_args,p_route,p_classify,p_search entry
    class s_tests,r_tests,pt,rt,gt,at testonly
```

## Depth chain (9 levels)

Levels count import steps from a leaf, as sentrux does, on the graph above. The longest chains are unchanged from status14:

```
utils → alpm → version → dep_spec → pacman → registry →
    solver/conflicts → solver → {analysis, build_cmd} → {aurodle/main, pacsaur/main}   (drawn ==>)
    build_context → {outdated, build_execute, build_install, build_review, build_pgp, clean} → {build_cmd, query} → {aurodle/main, pacsaur/main}
```

Every new file sits below the files that import it, so no chain grew.

All production files by level (★ new in status15):

| Level | core | ui | commands | frontends |
|---:|---|---|---|---|
| 0 | `utils`, `provider`, `source`, `report`, `lock`, `interrupt`, `search_term`, ★`trust`, ★`aur_url` | `color` | | `pacsaur/args` |
| 1 | `alpm`, `aur`, `auth`, `git`, `makepkg`, `plan`, `repo_conf`, `pacman/repo_deps`, ★`pgp`, ★`repo/check` | `output`, `term` | | |
| 2 | `chroot`, `devel`, `pacman_conf`, `pacman/provides`, `repo`, `solver/graph`, `version` | | `types`, `status` | |
| 3 | `dep_spec`, `solver/topo`, `repo/clean` | | | |
| 4 | `pacman` | | | |
| 5 | `registry` | `display` | | `pacsaur/classify` |
| 6 | `solver/conflicts` | | `build_context`, `query_context` | `pacsaur/route`, `pacsaur/search` |
| 7 | `solver` | | `build_execute`, `build_install`, `build_review`, ★`build_pgp`, `outdated`, `stack`, `clean` | |
| 8 | | | `analysis`, `build_cmd`, `query` | |
| 9 | | | | `aurodle/main`, `pacsaur/main` |

`plan` gained `→ trust`, and `aur` and `git` gained `→ aur_url`, all leaves, so the three stay at level 1.

## What changed since status14

### Structural changes

| Change | status14 | status15 |
|---|---|---|
| PGP keys | makepkg fails on a missing key | `core/pgp.zig` (gpg) and `commands/build_pgp.zig`, a pipeline phase after the review |
| Reused package files | Taken for built if they exist | `core/repo/check.zig`: `%CSIZE%` or `bsdtar -t`; `build_execute.packagesReusable` |
| Packages moved to official repositories | No longer foreign, so unchecked | `pacman.movedToOfficial`, used by `outdated` and `clean` |
| Trust warnings | None | `core/trust.zig` (pure), `BuildEntry.aur_facts`, `build_review`, accepted maintainer in the clone's git config |
| AUR address | Hard-coded in `aur`, `git`, `commands/query` | `core/aur_url.zig`; `git.followAurUrl` re-points AUR-layout origins |

### Edges added and removed

Only production edges are listed.

| Edge | Change |
|---|---|
| `pgp → utils`, `repo/check → utils` | added (new files) |
| `{aur, git, commands/query} → aur_url` | added |
| `plan → trust`, `build_review → trust` | added |
| `build_pgp → {build_context, git, pgp, plan, term, output}` | added (new file) |
| `build_cmd → build_pgp` | added |
| `build_execute → repo/check` | added |

No edge was removed.

### Metric shifts (raw scans)

| Metric | status14 raw | status15 raw | Change |
|---|---|---|---|
| Quality signal | 8164 | 8147 | −17 |
| Bottleneck | Modularity | Modularity | → |
| Depth (raw) | 2 | 2 | → |
| Modularity | 0.437 | 0.429 | −0.008 |
| Equality | 0.245 | 0.244 | score 7552 → 7563 |
| Redundancy | 0.039 | 0.042 | score 9608 → 9580 |
| Propagation cost | 6.29% | 5.98% | −0.31pp, mostly from more files |
| Import edges | 160 | 171 | +11 |

### DSM (raw scan)

| Metric | status14 raw | status15 raw |
|---|---|---|
| Size | 70 | 75 |
| Above diagonal | 0 | 0 |
| Below diagonal | 160 | 171 |
| Same level | 0 | 0 |
| Clusters | 0 | 0 |
| Level breaks | 9 | 9 |

Zero cycles and zero same-level edges are held, on the raw scan and on the graph above.
