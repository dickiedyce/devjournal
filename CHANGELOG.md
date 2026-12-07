# Changelog

All notable changes to DevJournal will be documented in this file.

The format is based on [Keep a Changelog](https://keepachangelog.com/en/1.1.0/),
and this project adheres to [Semantic Versioning](https://semver.org/spec/v2.0.0.html).

## [Unreleased]

### Fixed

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

[0.5.1]: https://github.com/dickiedyce/devjournal/compare/0.5...0.5.1
[0.5.0]: https://github.com/dickiedyce/devjournal/compare/0.4...0.5
