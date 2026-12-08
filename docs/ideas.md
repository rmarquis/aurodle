# Ideas

Ideas for future development. Nothing here is scheduled; items get picked up as development resources allow.

## `--format` custom output formatting

Field-placeholder output for `info` and `search`, e.g. `{name}`, `{depends:, }`, `{modified:%Y-%m-%d}`, with array delimiters and strftime date formatting.

## `--raw` JSON output

Print the raw AUR RPC JSON for `info` and `search`, for scripting.

## Search sorting by date

`--sort` / `--rsort` by `firstsubmitted` and `lastmodified`, in addition to name, votes, and popularity.

## `buildorder --quiet` and `--resolve-deps`

`--quiet` to print only the AUR packages that need building. `--resolve-deps <deplist>` to choose which dependency types (depends, makedepends, checkdepends) are considered.

## `clone` updates and `--clean`

Make `clone` update existing clones instead of reporting them as already cloned (`sync` already fetches), and add `--clean` to remove a clone before cloning again.

## `show` improvements

Syntax highlighting for PKGBUILD display, and `--file <filename>` to show a single file from the clone.

## Build logs

Capture makepkg output to `~/.cache/aurodle/logs/<pkgbase>.log` while still displaying it in real time, report the log path on build failure, and have `clean` remove stale logs.

## `--rmdeps`

Remove makedepends after a successful build. Mostly moot with `--chroot`.

## Repository integrity check

Validate the local repository on startup, for example database entries whose package file is missing (`clean` already removes these).

## Check reused package files

A build killed outright (SIGKILL, terminal closed, power loss) while makepkg compresses a package leaves a half-written file in `$PKGDEST`; Ctrl+C already removes it. The next run takes that file for built and adds it to the repository. Before reusing a package file, compare its size with the database's `%CSIZE%` when the database lists it, or test-read it with `bsdtar -t` when it does not, and rebuild it if damaged.

## Structured error messages

A consistent `error: <category>: <issue>` structure with context and a suggested fix, and a parseable log output format.

## News integration

Display the latest Arch news (from archlinux.org news RSS) before system upgrades, so users can catch announcements that require manual intervention.

## GPG package signing

Sign built packages with GPG. This concerns the packages themselves; the local repository database is unsigned per Resolved Design Decision 6 in [requirements/aurodle-aur-helper.md](requirements/aurodle-aur-helper.md).

## PGP key import

makepkg fails on a source signed by a key listed in `validpgpkeys` that is missing from the user's keyring. After the review, check each key with `gpg --list-keys` and offer to fetch the missing ones with `gpg --recv-keys`, before any build starts. Chroot builds need this as well, since makechrootpkg checks signatures with the host user's keyring.

## Packages moved to the official repositories

A package that moved from the AUR to an official repository is reported by `outdated` as not found in the AUR, while the copy in the local repository may keep shadowing the official one, depending on repository order in `pacman.conf`. When a name missing from the AUR is in a sync database other than the local repository, say so (e.g. `now in extra`) in `outdated` and `upgrade`, and have `clean` remove the local copy.

## Trust signals in the review

Show, next to the build files, what the AUR RPC already returns: no maintainer, recently first submitted, low vote count, and, for an update, a maintainer different from the one of the version last accepted.

## `AUR_URL`

The AUR address is hard-coded for both the RPC and git. An `AUR_URL` environment variable would allow a mirror during AUR outages.
