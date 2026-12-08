const std = @import("std");
const output = @import("ui").output;
const Allocator = std.mem.Allocator;
const aur = @import("core").aur;
const aur_url = @import("core").aur_url;
const registry_mod = @import("core").registry;
const devel = @import("core").devel;
const pacman_mod = @import("core").pacman;
const alpm = @import("core").alpm;
const search_term = @import("core").search_term;
const types = @import("types.zig");
const query_ctx = @import("query_context.zig");
const build_ctx = @import("build_context.zig");
const outdated_mod = @import("outdated.zig");
const color = @import("ui").color;

const QueryContext = query_ctx.QueryContext;
const BuildContext = build_ctx.BuildContext;
const ExitCode = types.ExitCode;
const Flags = types.Flags;
const SortField = types.SortField;
const OutdatedEntry = types.OutdatedEntry;
const OutdatedList = types.OutdatedList;
const getStdout = output.getStdout;
const printError = types.printError;

pub const collectOutdated = outdated_mod.collectOutdated;
pub const checkDevelPackages = outdated_mod.checkDevelPackages;

// ── Info Command ─────────────────────────────────────────────────────

/// Display detailed info for AUR packages.
pub fn info(self: *QueryContext, targets: []const []const u8) !ExitCode {
    const packages = self.aur_client.multiInfo(targets) catch |err| {
        printError(err, self.err_writer, self.stderr_color);
        return .general_error;
    };
    defer self.allocator.free(packages);

    // Check for missing packages
    var found_names: std.StringHashMapUnmanaged(void) = .empty;
    defer found_names.deinit(self.allocator);
    for (packages) |pkg| {
        try found_names.put(self.allocator, pkg.name, {});
    }

    const ec = self.stderr_color;
    var any_missing = false;
    for (targets) |target| {
        if (!found_names.contains(target)) {
            self.err_writer.print("{s}error:{s} package '{s}' was not found\n", .{ ec.red, ec.reset, target });
            any_missing = true;
        }
    }

    var owned: ?pacman_mod.Pacman = null;
    defer if (owned) |*p| p.deinit();
    const pacman = self.pacman orelse openPacman(self.allocator, &owned);

    const c = self.stdout_color;
    for (packages) |pkg| {
        const installed_version = if (pacman) |pm| pm.installedVersion(pkg.name) else null;
        displayInfo(pkg, installed_version, c);
    }

    return if (any_missing) .general_error else .success;
}

// ── Search Command ───────────────────────────────────────────────────

/// Search AUR and display the packages that match every term.
/// Terms are regexes, or substrings with --literal. When the AUR matches
/// substrings, it is queried with the longest literal run of any term, and
/// every term filters the results. Otherwise it matches the first term
/// exactly, and the others filter by name or description.
pub fn search(self: *QueryContext, terms: []const []const u8) !ExitCode {
    const by_field = self.flags.by orelse .name_desc;
    const by_text = by_field.matchesSubstring();
    const ec = self.stderr_color;

    var diag: search_term.Diagnostic = .{};
    var filter = search_term.Filter.init(self.allocator, if (by_text) terms else terms[1..], self.flags.literal, &diag) catch |err| switch (err) {
        error.InvalidRegex => {
            self.err_writer.print("{s}error:{s} invalid regex '{s}': {s}\n", .{ ec.red, ec.reset, diag.term, diag.message() });
            return .general_error;
        },
        else => |e| return e,
    };
    defer filter.deinit();

    const query: ?search_term.Query = if (by_text)
        try search_term.pickQuery(self.allocator, terms, self.flags.literal) orelse {
            self.err_writer.print("{s}error:{s} search term too short: '{s}'\n", .{ ec.red, ec.reset, terms[0] });
            return .general_error;
        }
    else
        null;
    defer if (query) |q| q.deinit(self.allocator);
    const first = [_][]const u8{terms[0]};
    const queries: []const []const u8 = if (query) |q| q.texts else &first;

    // A package found by several queries is listed once.
    var seen: std.StringHashMapUnmanaged(void) = .empty;
    defer seen.deinit(self.allocator);
    var filtered: std.ArrayList(*aur.Package) = .empty;
    defer filtered.deinit(self.allocator);
    for (queries) |text| {
        const packages = self.aur_client.search(text, by_field) catch |err| {
            printError(err, self.err_writer, ec);
            return .general_error;
        };
        defer self.allocator.free(packages);
        for (packages) |pkg| {
            if ((try seen.getOrPut(self.allocator, pkg.name)).found_existing) continue;
            if (try filter.matchesAll(pkg.name, pkg.description, by_field == .name)) {
                try filtered.append(self.allocator, pkg);
            }
        }
    }

    if (filtered.items.len == 0) {
        return .success; // FR-3: exit 0 with no output
    }

    // Sort results
    const sorted = try sortPackages(self.allocator, self.flags, filtered.items);
    defer self.allocator.free(sorted);

    var owned: ?pacman_mod.Pacman = null;
    defer if (owned) |*p| p.deinit();
    const pacman = if (self.flags.quiet) null else self.pacman orelse openPacman(self.allocator, &owned);

    displaySearchResults(sorted, self.stdout_color, pacman, self.flags.quiet);

    return .success;
}

// ── Installed Versions ───────────────────────────────────────────────

/// Open pacman into `owned` to look up installed versions. Null if it
/// can't be opened; nothing is then shown as installed.
fn openPacman(allocator: Allocator, owned: *?pacman_mod.Pacman) ?*pacman_mod.Pacman {
    owned.* = pacman_mod.Pacman.init(allocator, "") catch return null;
    return &owned.*.?;
}

/// How the installed version of a package compares with the AUR's.
const InstalledStatus = enum { same, newer, older };

fn installedStatus(installed: []const u8, aur_version: []const u8) InstalledStatus {
    const cmp = alpm.vercmp(installed, aur_version);
    if (cmp > 0) return .newer;
    if (cmp < 0) return .older;
    return .same;
}

/// " [installed]", or " [installed: X]" with X green when newer than the
/// AUR version and red when older.
fn writeInstalled(stdout: output.StdWriter, installed: []const u8, aur_version: []const u8, c: color.Style) void {
    const ver_color = switch (installedStatus(installed, aur_version)) {
        .same => return stdout.writeAll(" [installed]"),
        .newer => c.green,
        .older => c.red,
    };
    stdout.print(" [installed: {s}{s}{s}]", .{ ver_color, installed, c.reset });
}

// ── Outdated Command ─────────────────────────────────────────────────

/// List installed AUR packages with newer versions available.
pub fn outdated(self: *BuildContext, filter: []const []const u8) !ExitCode {
    const result = (try outdated_mod.collectOutdated(self, filter, false)) orelse return .general_error;
    defer result.deinit(self.allocator);

    // Preserve historical exit semantics:
    // - nothing to check (no foreign pkgs matched) → success
    // - checked but none outdated → general_error
    if (result.total_checked == 0) return .success;
    if (result.entries.len == 0) return .general_error;

    formatOutdated(result.entries, self.stdout_color, self.flags.quiet);
    return .success;
}

// ── Sorting ──────────────────────────────────────────────────────────

pub fn sortPackages(allocator: Allocator, flags: Flags, packages: []const *aur.Package) ![]const *aur.Package {
    const sorted = try allocator.alloc(*aur.Package, packages.len);
    @memcpy(sorted, @as([]const *aur.Package, packages));

    if (flags.rsort) |field| {
        std.mem.sort(*aur.Package, sorted, SortContext{ .field = field, .reverse = true }, SortContext.lessThan);
    } else {
        const field = flags.sort orelse .popularity;
        const reverse = flags.sort == null; // default popularity is descending
        std.mem.sort(*aur.Package, sorted, SortContext{ .field = field, .reverse = reverse }, SortContext.lessThan);
    }

    return sorted;
}

const SortContext = struct {
    field: SortField,
    reverse: bool,

    fn lessThan(ctx: SortContext, a: *aur.Package, b: *aur.Package) bool {
        if (ctx.reverse) {
            return switch (ctx.field) {
                .name => std.mem.order(u8, b.name, a.name) == .lt,
                .votes => b.votes < a.votes,
                .popularity => b.popularity < a.popularity,
            };
        } else {
            return switch (ctx.field) {
                .name => std.mem.order(u8, a.name, b.name) == .lt,
                .votes => a.votes < b.votes,
                .popularity => a.popularity < b.popularity,
            };
        }
    }
};

// ── Display Helpers ──────────────────────────────────────────────────

fn displayInfo(pkg: *aur.Package, installed_version: ?[]const u8, c: color.Style) void {
    const stdout = getStdout();

    const write = struct {
        fn field(writer: anytype, label: []const u8, value: []const u8) void {
            writer.print("{s:<16}: {s}\n", .{ label, value });
        }

        fn optionalField(writer: anytype, label: []const u8, value: ?[]const u8) void {
            const v = value orelse return;
            writer.print("{s:<16}: {s}\n", .{ label, v });
        }

        fn sliceField(writer: anytype, label: []const u8, values: []const []const u8) void {
            if (values.len == 0) {
                return;
            } else {
                writer.print("{s:<16}:", .{label});
                for (values, 0..) |v, i| {
                    if (i > 0) {
                        writer.writeAll("  ");
                    } else {
                        writer.writeAll(" ");
                    }
                    writer.writeAll(v);
                }
                writer.writeAll("\n");
            }
        }

        fn numField(writer: anytype, label: []const u8, value: anytype) void {
            writer.print("{s:<16}: {d}\n", .{ label, value });
        }

        fn floatField(writer: anytype, label: []const u8, value: f64) void {
            writer.print("{s:<16}: {d:.2}\n", .{ label, value });
        }

        fn timestampField(writer: anytype, label: []const u8, timestamp: i64) void {
            if (timestamp == 0) return;
            const epoch = std.time.epoch;
            const es = epoch.EpochSeconds{ .secs = @intCast(@as(u64, @intCast(timestamp))) };
            const epoch_day = es.getEpochDay();
            const year_day = epoch_day.calculateYearDay();
            const month_day = year_day.calculateMonthDay();
            const day_secs = es.getDaySeconds();
            writer.print("{s:<16}: {d}-{d:0>2}-{d:0>2}T{d:0>2}:{d:0>2}:{d:0>2}Z\n", .{
                label,
                year_day.year,
                month_day.month.numeric(),
                @as(u6, month_day.day_index) + 1,
                day_secs.getHoursIntoDay(),
                day_secs.getMinutesIntoHour(),
                day_secs.getSecondsIntoMinute(),
            });
        }
    };

    stdout.print("{s:<16}: {s}aur{s}\n", .{ "Repository", c.magenta, c.reset });
    write.field(stdout, "Name", pkg.name);
    if (!std.mem.eql(u8, pkg.name, pkg.pkgbase)) {
        write.field(stdout, "Package Base", pkg.pkgbase);
    }
    const is_ood = pkg.out_of_date != null;
    const ver_color = if (is_ood) c.red else c.green;
    stdout.print("{s:<16}: {s}{s}{s}", .{ "Version", ver_color, pkg.version, c.reset });
    if (installed_version) |iv| writeInstalled(stdout, iv, pkg.version, c);
    stdout.writeByte('\n');
    write.optionalField(stdout, "Description", pkg.description);
    if (pkg.url) |url| {
        stdout.print("{s:<16}: {s}{s}{s}\n", .{ "URL", c.cyan, url, c.reset });
    }
    stdout.print("{s:<16}: {s}{s}/packages/{s}{s}\n", .{ "AUR Page", c.cyan, aur_url.base(), pkg.name, c.reset });
    write.sliceField(stdout, "Licenses", pkg.licenses);
    write.sliceField(stdout, "Groups", pkg.groups);
    write.sliceField(stdout, "Provides", pkg.provides);
    write.sliceField(stdout, "Depends On", pkg.depends);
    write.sliceField(stdout, "Make Deps", pkg.makedepends);
    write.sliceField(stdout, "Check Deps", pkg.checkdepends);
    write.sliceField(stdout, "Optional Deps", pkg.optdepends);
    write.sliceField(stdout, "Conflicts With", pkg.conflicts);
    write.sliceField(stdout, "Replaces", pkg.replaces);
    write.sliceField(stdout, "Keywords", pkg.keywords);
    write.optionalField(stdout, "Maintainer", pkg.maintainer);
    write.optionalField(stdout, "Submitter", pkg.submitter);
    write.sliceField(stdout, "Co-Maintainers", pkg.comaintainers);
    write.numField(stdout, "Votes", pkg.votes);
    write.floatField(stdout, "Popularity", pkg.popularity);
    write.timestampField(stdout, "Submitted", pkg.first_submitted);
    write.timestampField(stdout, "Last Modified", pkg.last_modified);

    if (pkg.out_of_date) |_| {
        stdout.print("{s:<16}: {s}Yes{s}\n", .{ "Out Of Date", c.red, c.reset });
    } else {
        write.field(stdout, "Out Of Date", "No");
    }

    stdout.writeByte('\n');
}

fn displaySearchResults(packages: []const *aur.Package, c: color.Style, pm: ?*pacman_mod.Pacman, quiet: bool) void {
    const stdout = getStdout();

    for (packages) |pkg| {
        if (quiet) {
            stdout.print("{s}\n", .{pkg.name});
            continue;
        }

        const ver_color = if (pkg.out_of_date != null) c.red else c.green;
        stdout.print("{s}aur/{s}{s} {s}{s}{s} (+{d}, {d:.2})", .{
            c.magenta,
            c.reset,
            pkg.name,
            ver_color,
            pkg.version,
            c.reset,
            pkg.votes,
            pkg.popularity,
        });

        if (pm) |pacman| {
            if (pacman.installedVersion(pkg.name)) |iv| writeInstalled(stdout, iv, pkg.version, c);
        }

        stdout.writeByte('\n');

        if (pkg.description) |desc| {
            stdout.print("    {s}\n", .{desc});
        }
    }
}

pub fn formatOutdated(entries: []const OutdatedEntry, c: color.Style, quiet: bool) void {
    const stdout = getStdout();
    for (entries) |entry| {
        if (quiet) {
            stdout.print("{s}\n", .{entry.name});
            continue;
        }
        stdout.print("{s} {s}{s}{s} -> {s}{s}{s}{s}{s}\n", .{
            entry.name,
            c.red,
            entry.installed_version,
            c.reset,
            c.green,
            entry.aur_version,
            c.reset,
            if (entry.installed) "" else " [not installed]",
            if (entry.ignored) " [ignored]" else "",
        });
    }
}

// ── Tests ────────────────────────────────────────────────────────────

const testing = std.testing;

fn makeTestPackage(name: []const u8, votes: u32, popularity: f64) aur.Package {
    return .{
        .id = 0,
        .name = name,
        .pkgbase = name,
        .pkgbase_id = 0,
        .version = "1.0-1",
        .description = null,
        .url = null,
        .url_path = null,
        .maintainer = null,
        .submitter = null,
        .votes = votes,
        .popularity = popularity,
        .first_submitted = 0,
        .last_modified = 0,
        .out_of_date = null,
        .depends = &.{},
        .makedepends = &.{},
        .checkdepends = &.{},
        .optdepends = &.{},
        .provides = &.{},
        .conflicts = &.{},
        .replaces = &.{},
        .groups = &.{},
        .keywords = &.{},
        .licenses = &.{},
        .comaintainers = &.{},
    };
}

test "sortPackages: default sort is popularity descending" {
    var pkg_a = makeTestPackage("alpha", 10, 1.0);
    var pkg_b = makeTestPackage("beta", 20, 5.0);
    var pkg_c = makeTestPackage("gamma", 15, 3.0);

    var packages = [_]*aur.Package{ &pkg_a, &pkg_b, &pkg_c };
    const sorted = try sortPackages(testing.allocator, .{}, &packages);
    defer testing.allocator.free(sorted);

    try testing.expectEqualStrings("beta", sorted[0].name);
    try testing.expectEqualStrings("gamma", sorted[1].name);
    try testing.expectEqualStrings("alpha", sorted[2].name);
}

test "sortPackages: --sort name ascending" {
    var pkg_a = makeTestPackage("cherry", 10, 1.0);
    var pkg_b = makeTestPackage("apple", 20, 5.0);
    var pkg_c = makeTestPackage("banana", 15, 3.0);

    var packages = [_]*aur.Package{ &pkg_a, &pkg_b, &pkg_c };
    const sorted = try sortPackages(testing.allocator, .{ .sort = .name }, &packages);
    defer testing.allocator.free(sorted);

    try testing.expectEqualStrings("apple", sorted[0].name);
    try testing.expectEqualStrings("banana", sorted[1].name);
    try testing.expectEqualStrings("cherry", sorted[2].name);
}

test "sortPackages: --sort votes ascending" {
    var pkg_a = makeTestPackage("a", 30, 1.0);
    var pkg_b = makeTestPackage("b", 10, 5.0);
    var pkg_c = makeTestPackage("c", 20, 3.0);

    var packages = [_]*aur.Package{ &pkg_a, &pkg_b, &pkg_c };
    const sorted = try sortPackages(testing.allocator, .{ .sort = .votes }, &packages);
    defer testing.allocator.free(sorted);

    try testing.expectEqual(@as(u32, 10), sorted[0].votes);
    try testing.expectEqual(@as(u32, 20), sorted[1].votes);
    try testing.expectEqual(@as(u32, 30), sorted[2].votes);
}

test "sortPackages: --rsort popularity descending" {
    var pkg_a = makeTestPackage("a", 10, 1.0);
    var pkg_b = makeTestPackage("b", 20, 5.0);
    var pkg_c = makeTestPackage("c", 15, 3.0);

    var packages = [_]*aur.Package{ &pkg_a, &pkg_b, &pkg_c };
    const sorted = try sortPackages(testing.allocator, .{ .rsort = .popularity }, &packages);
    defer testing.allocator.free(sorted);

    try testing.expect(sorted[0].popularity > sorted[1].popularity);
    try testing.expect(sorted[1].popularity > sorted[2].popularity);
}

test "sortPackages: empty input returns empty slice" {
    const packages: []const *aur.Package = &.{};
    const sorted = try sortPackages(testing.allocator, .{}, packages);
    defer testing.allocator.free(sorted);

    try testing.expectEqual(@as(usize, 0), sorted.len);
}

test "SortField.fromString valid fields" {
    try testing.expectEqual(SortField.name, SortField.fromString("name").?);
    try testing.expectEqual(SortField.votes, SortField.fromString("votes").?);
    try testing.expectEqual(SortField.popularity, SortField.fromString("popularity").?);
}

test "SortField.fromString returns null for unknown" {
    try testing.expect(SortField.fromString("invalid") == null);
}

test "OutdatedEntry struct has required fields" {
    const entry = OutdatedEntry{
        .name = "foo",
        .installed_version = "1.0-1",
        .aur_version = "2.0-1",
    };
    try testing.expectEqualStrings("foo", entry.name);
    try testing.expectEqualStrings("1.0-1", entry.installed_version);
    try testing.expectEqualStrings("2.0-1", entry.aur_version);
}

test "installedStatus compares with pacman's version ordering" {
    try testing.expectEqual(InstalledStatus.same, installedStatus("1.0-1", "1.0-1"));
    try testing.expectEqual(InstalledStatus.newer, installedStatus("r419.f04f698-1", "r414.deafaaf-1"));
    try testing.expectEqual(InstalledStatus.older, installedStatus("1.9-1", "1.10-1"));
    try testing.expectEqual(InstalledStatus.newer, installedStatus("1:1.0-1", "2.0-1"));
}
