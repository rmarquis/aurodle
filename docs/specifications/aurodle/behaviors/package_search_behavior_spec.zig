// Behavior specification for Package Search
//
// Derived from acceptance criteria in requirements.
//
// Requirements: docs/requirements/aurodle-aur-helper.md
// Traces: FR-3 (Package Search)

const std = @import("std");
const testing = std.testing;

// ============================================================================
// FR-3: Package Search — Must Have
// ============================================================================

test "given search terms when matches exist then displays name version description popularity" {
    // Given: AUR contains packages matching "terminal"
    // When: `aurodle search terminal` is executed
    // Then: Each result shows: name, version, description, popularity
    //       Results are in a readable columnar or list format
}

test "given search terms when no matches then exits 0 with no output" {
    // Given: No AUR packages match "zzzzz-nonexistent-query"
    // When: `aurodle search zzzzz-nonexistent-query` is executed
    // Then: Exit code is 0 (not an error)
    //       No output to stdout
}

// ============================================================================
// FR-3: Package Search — Should Have
// ============================================================================

test "given a regex term when searching then queries its longest literal and filters by the regex" {
    // Given: AUR packages "python-foo-git" and "python-foo"
    // When: `aurodle search '^python-.*-git$'` is executed
    // Then: The AUR is queried with "python-"
    //       Only "python-foo-git" is shown
}

test "given several terms when searching then queries the term with the longest literal" {
    // Given: Terms "qt" and "foobar"
    // When: `aurodle search qt foobar` is executed
    // Then: The AUR is queried with "foobar"
    //       Results match both terms
}

test "given a term with a top-level alternation when searching then queries each alternative" {
    // Given: AUR packages "vim-plug" and "neovim-plug"
    // When: `aurodle search 'vim-plug$|neovim-plug$'` is executed
    // Then: The AUR is queried with "vim-plug" and with "neovim-plug"
    //       Each package is shown once
}

test "given no term with a literal of 2 characters when searching then fails before querying" {
    // Given: Terms "^v" and "vim|x"
    // When: `aurodle search '^v' 'vim|x'` is executed
    // Then: No AUR request is made
    //       "search term too short" is reported and the exit code is 1
}

test "given an invalid regex when searching then fails before querying" {
    // Given: Term "lib(" has an unmatched parenthesis
    // When: `aurodle search 'lib('` is executed
    // Then: No AUR request is made
    //       The invalid regex is reported and the exit code is 1
}

test "given --literal when searching then matches terms as substrings" {
    // Given: Search term contains regex characters "lib++"
    // When: `aurodle search --literal lib++` is executed
    // Then: The AUR is queried with "lib++"
    //       Results contain "lib++" in the name or description
}

test "given a query over the AUR result cap when searching then reports too many results" {
    // Given: "vi" matches more than 5000 AUR packages
    // When: `aurodle search vi` is executed
    // Then: "too many package results" is reported and the exit code is 1
}

test "given --by provides when searching then sends the first term as-is" {
    // Given: Term "libfoo.so" contains the regex character "."
    // When: `aurodle search --by provides libfoo.so` is executed
    // Then: The AUR is queried with "libfoo.so" unchanged
}

test "given --by maintainer when searching then searches by maintainer field" {
    // Given: A maintainer "someone" maintains AUR packages
    // When: `aurodle search --by maintainer someone` is executed
    // Then: Results include only packages maintained by "someone"
}

test "given --by depends when searching then searches by dependency field" {
    // Given: Packages that depend on "python"
    // When: `aurodle search --by depends python` is executed
    // Then: Results include packages that list "python" in depends
}

test "given --sort votes when searching then sorts by votes ascending" {
    // Given: Multiple packages match the query
    // When: `aurodle search --sort votes terminal` is executed
    // Then: Results are sorted by vote count ascending
}

test "given --rsort popularity when searching then sorts descending" {
    // Given: Multiple packages match the query
    // When: `aurodle search --rsort popularity terminal` is executed
    // Then: Results are sorted by popularity descending (default behavior)
}

test "given --raw when searching then outputs raw JSON" {
    // Given: Packages match the query
    // When: `aurodle search --raw terminal` is executed
    // Then: Output is valid JSON from AUR RPC response
}

// ============================================================================
// FR-3: Package Search — Nice to Have
// ============================================================================

test "given --format with custom string then uses format for output" {
    // Given: Packages match the query
    // When: `aurodle search --format '{name} ({votes})' terminal`
    // Then: Each result uses the custom format template
}
