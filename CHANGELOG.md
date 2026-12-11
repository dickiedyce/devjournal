# Changelog

All notable changes to DevJournal will be documented in this file.

The format is based on [Keep a Changelog](https://keepachangelog.com/en/1.1.0/),
and this project adheres to [Semantic Versioning](https://semver.org/spec/v2.0.0.html).

## [Unreleased]

## [0.7.0] - 2026-12-11

### Added

- **`kind`, `icon`, and `vis` in `[project_meta]`.** The per-project config now carries the full project identity alongside `description`/`repo`/`tech`/`status`: `kind` (e.g. `cli`, `macos`, `web`), `icon` (repo-relative `.png`/`.svg` path), and `vis` (cached GitHub visibility: `public` / `private` / `local`). `config.parse` reads them, `config.serialize` writes them back in a stable order, and `devjournal relocate` round-trips them without loss — so DevJournal and the projects-page generator agree on one authoritative schema per project. README and the man page document the new keys and their allowed values. This closes the four Schema backlog items: metadata lives in each repo's own `.devjournal.toml` (one place per project), no side-file sync, and cached `vis` lets the generator skip its per-repo `gh api` call.

### Changed

- **`build.zig.zon` now carries the release version.** The `.version` field was stale at `0.6.0` while the binary reported `0.6.2`; it is now the release's source of truth, bumped in the release commit alongside the changelog.

## [0.6.2] - 2026-12-08

### Added

- **Automatic hydration of iCloud-evicted files.** When a read fails because a file's content is *dataless* (evicted by iCloud Drive or another file provider), `io.readFromDir` resolves the file's real path, runs `brctl download <path>` to ask the file provider to materialize the content, and polls the read until the download lands (up to ~2.5s) before giving up. Since `brctl download` returns as soon as the download is *queued*, the polling is what makes recovery reliable: a read that races the materialization no longer errors out. If hydration succeeds the caller reads normally (no error, no manual `brctl download` step); if it fails — offline, non-CloudDocs path, or non-macOS — the read degrades to a friendly "stored in iCloud, contents could not be downloaded" message. Hydration is macOS-only (where `brctl` exists); `io.hydrate` exposes the same mechanism for callers that want to warm a path before reading (it now also waits for the materialization to land). The `brctl` call is bounded by a 10s timeout so a wedged CloudDocs daemon can never hang the CLI, and `io.isDatalessError` lets callers recognise the recoverable error.
- **Dataless-file hints in `search` and `dashboard`.** Tree-walking operations that can't stop at the first iCloud-evicted file now count dataless reads and surface a one-line `note: N file(s) skipped — stored in iCloud but their contents could not be downloaded…` hint (text output; `dataless_skipped` field in JSON), so partial results are never silently incomplete. The hint no longer tells the user to run `brctl download` manually — DevJournal already does that itself.

### Fixed

- **"Run 'brctl download'" error instead of self-recovery.** `brctl download` reports success as soon as the download is *queued*, so the single immediate retry in `io.readFromDir` could still hit the dataless file and fail, surfacing an error that told the user to run `brctl download` themselves — even though DevJournal had just run it. Reads now poll the file until the materialization lands (bounded window), so an evicted file is virtually always read transparently; the user-facing message only appears when the content genuinely cannot be downloaded (offline), and it no longer suggests manual `brctl` steps.
- **`backlog list` printed free-form error text on `--json`.** The error path wrote `error: …` prose to stderr regardless of output mode; it now emits a `{"error":…,"context":…}` object when `--json` is active, so machine consumers never see unparseable output.
- **Session notes had `project: Project` instead of the journal's real project name.** `session create` (CLI) and `devjournal_session_create` (MCP) hardcoded `"Project"` in the session note's frontmatter, because nothing ever resolved the project name — it lives in the journal's `overview.md` frontmatter (`project:` key), not in `.devjournal.toml`'s `[project_meta]`. A new `projectName` resolver reads it from `overview.md` and both call sites now use it (falling back to `Project` only when the overview is missing or unparsable).

## [0.6.0] - 2026-12-08

### Added

- **`zig build` now installs to `~/.local/bin` automatically.** The default install step copies the binary and man page to the user's local prefix (and re-signs the binary on macOS), so the binary on `PATH` stays in sync with the source without a separate `install-local` step. `zig build install-local` remains as an explicit alias for the same copy. Version is now easy to check staleness with `devjournal version`.
- **`adr write`, `adr edit`, and `adr show` for ADR bodies.** Previously `adr create` only stubbed the ADR file — there was no way to write the body content through the CLI, requiring a manual file edit. Now:
  - `adr show <id>` prints an ADR's full content. The id accepts `1`, `001`, `ADR-1`, `ADR-001`, or `ADR-001.md`.
  - `adr write <id> [--body <text>] [--context <text>] [--decision <text>]` replaces the Context/Decision(/Consequences) sections. Body text comes from `--body` or piped stdin. `--context`/`--decision` set those sections directly and `--body` fills Consequences.
  - `adr edit <id> --section <context|decision|consequences> --body <text>` replaces just one named section, leaving the rest of the document untouched. Section name is case-insensitive.
  - Both write paths honour the atomic write + mtime conflict guard. Three new MCP tools (`devjournal_adr_show`, `devjournal_adr_write`, `devjournal_adr_edit`) expose the same capability to agents.
- **`--section`/`--body` parsing and stdin piping for ADR bodies** mirror `note create`'s conventions, so agents can pipe body text via stdin or pass it inline.

### Fixed

- **Stack-trace spam on `error.Unexpected` from unmapped errnos (e.g. `EDEADLK`).** `std.posix.unexpectedErrno` unconditionally dumps a stack trace in debug builds before returning `error.Unexpected`, so even code that recovered gracefully (like `io.readFromDir`'s iCloud-evicted-file handling) still spammed stderr with a scary trace. A root `std_options.unexpected_error_tracing = false` declaration now suppresses the noise; `io.readFromDir` also maps all non-`OutOfMemory` read errors to the recoverable `error.WouldBlock` instead of leaking `error.Unexpected` to callers.
- **`adr edit --section` was case-sensitive and failed on `## Consequences`.** `replaceSection` built the heading search string verbatim from the user's input (`## consequences`) which didn't match the document's actual `## Consequences` heading. The section name is now normalized (first letter capitalized, rest lowercased) to match heading conventions.
- **`devjournal init` created `adr/` and `notes/` at the project root instead of under the journal.** `cmdInit` only created `daily/` and `sessions/` under `journal_path`, but `adr create`/`list`/`write` and `note create` read/write under `{journal}/adr/` and `{journal}/notes/`. `init` (and the `devjournal_project_create` MCP tool) now create all four subdirectories in the correct location, matching where the adr/note commands look.
- **`backlog add` panicked (index out of bounds) when `backlog.md` had no trailing newline.** `insertAfterLastOpenItem` assumed every line was followed by `\n` and computed an insertion position one past the end of the file (e.g. `index 431, len 430`) when the last open item was the final, newline-less line. Positions are now tracked explicitly and the missing newline is added, so `backlog add` works on files without a trailing newline (the same applies to the `devjournal_backlog_add` MCP tool).

## [0.5.1] - 2026-12-07

### Fixed

- **Crash on iCloud-evicted (dataless) files.** Reading a file whose content had been evicted by iCloud Drive (or another file-provider) failed at the OS level with an errno (e.g. `EDEADLK`) that the Zig standard library does not map to a named error, surfacing as `error.Unexpected` via `posix.unexpectedErrno` and terminating with an error-return-trace panic (`unexpected errno: 11`). `io.readFromDir` now maps any collapsed `error.ReadFailed` from a read into a recoverable `error.WouldBlock`, and callers (e.g. `backlog list`) surface a clear "stored in iCloud, not downloaded" message with `brctl download` as the recovery path instead of a stack trace. Unknown errnos now map to error returns rather than crashing.
- **`session create` failed with `error.FileNotFound` when the title contained `/` (or `:`).** `core.session.formatFilename` interpolated the topic directly into `sessions/<date> <title>.md`, so a `/` became a path separator and the target directory didn't exist. Topics are now sanitized (`/`, `\`, `:` → `-`) when building the filename; the full unsanitized title is preserved in the note body/H1.
- **`note create --help` created `notes/--help.md`.** `parseNoteCreateArgs` treated any non-`--body` argument as the title, including unknown flags. Unknown `--*` flags are now rejected with `error.UnknownFlag` and a friendly "unknown flag. Use --help for usage." message instead of being used as a title.

## [0.5.0] - 2026-10-05

### Added

- Local-time timestamps by default, with a `--utc` switch and `DEVJOURNAL_UTC=1` environment variable.
- `note body` via `--body` flag or piped stdin.
- `backlog toggle` CLI command.
- Man page (`docs/devjournal.1`) installed via `zig build install-local`.

### Changed

- Migrated to Zig 0.17/0.18-ready APIs (`allocator.print`, `@backingInt`).

## [0.4.0] - 2026-09-XX

See git history for earlier changes.

[0.7.0]: https://github.com/dickiedyce/devjournal/compare/v0.6.2...v0.7.0
[0.6.2]: https://github.com/dickiedyce/devjournal/compare/0.6.1...0.6.2
[0.6.1]: https://github.com/dickiedyce/devjournal/compare/0.6.0...0.6.1
[0.6.0]: https://github.com/dickiedyce/devjournal/compare/0.5.1...0.6.0
[0.5.1]: https://github.com/dickiedyce/devjournal/compare/0.5...0.5.1
[0.5.0]: https://github.com/dickiedyce/devjournal/compare/0.4...0.5
