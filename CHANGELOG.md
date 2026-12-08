# Changelog

All notable changes to this project will be documented in this file.

The format is based on [Keep a Changelog](https://keepachangelog.com/en/1.0.0/),
and this project adheres to [Semantic Versioning](https://semver.org/spec/v2.0.0.html).

## [Unreleased]

## [2.0.0] - 2026-12-08

### Added

- A new Configure page (Plugins > Transport Browser > Actions > Configure) to
  choose, per transport, which file operations are enabled, and which users
  may change files. Saving requires the `manage_file_transports` permission
  and is CSRF-protected.
- File operations on a transport, each enabled per transport and only for
  listed users: download, upload, rename and delete. Files only; no
  overwrite; uploads capped at 50 MB (empty files refused). Every attempt is
  written to the action log under `TRANSPORT_BROWSER` before it happens, and
  the operation is refused if that write fails.

### Changed

- The tool now requires the `manage_file_transports` permission on every
  request; staff without it lose access and see an access-denied page.
- Everything stays view-only until configured: no operation is enabled on any
  transport and no user is allowed to change files by default.

## [1.1.2] - 2026-11-05

### Fixed

- Clicking into a directory on an FTP transport reloaded the listing without
  navigating in. The plugin computed the initial working directory via
  `$transport->{connection}->cwd`, which is a read-only accessor for SFTP but
  a *mutator* for FTP (`Net::FTP::cwd()` with no argument defaults to `/`,
  issues a real `CWD /` command, and returns a boolean rather than a path) -
  so for FTP the "base path" became `"1"`/`"0"`, every path built from it was
  bogus, and the fallback silently re-listed root. Now uses Koha core's new
  `Koha::File::Transport::current_directory()` (bug 43088), which gives each
  backend its own real read-only accessor (`pwd()` for FTP, `cwd()` for SFTP).
  Requires the Koha core fix for bug 43088 (`current_directory()`), which has
  landed on the `25.11.o5th` branch.

### Changed

- Adopt the plugin template's CI and release tooling: `npm run release:*` scripts and preflight, `DEVELOPMENT.md`, a `t/00-load.t` smoke test and the GitHub Actions workflow (already current/customised, left as is).
- Remove the legacy zip-based release tooling and committed build artefacts (`checkVersionNumber.js`, `release_kpz.sh`); KPZ files are now built by CI on release tags.

- Relicensed under AGPL-3.0-or-later: added `LICENSE`, SPDX header, and `license`/`license_url` plugin metadata (the licence is also stated in the description, which is what Koha displays).

- `_parse_file_entry`/`_format_perms` no longer branch per transport type.
  Requires the Koha core fix for bug 43078 (unified `list_files()` shape
  across FTP/Local/SFTP, including directories and a `type` field) - bumping
  `minimum_version` once that fix's target release is known.
- Directory browsing now also works against FTP servers (previously FTP
  listings never included subdirectories).

## [1.0.4] - 2026-07-03

### Fixed

- Restore directory browsing on Koha 25.11. The plugin previously passed a bare
  path string to `list_files`, which on some 25.11 variants is dereferenced as
  an options hashref, producing a fatal `Can't use string (...) as a HASH ref
  while "strict refs" in use` error on every connection. Listing now uses the
  portable `change_directory($path)` + argument-less `list_files()` sequence,
  which behaves consistently across all Koha 25.11 file-transport variants.
- Check the return value of `connect()`, which returns undef on failure instead
  of throwing, so connection failures are no longer silently masked.
- Surface the underlying transport error (from `object_messages`) in both the
  connection-error and listing-error views instead of a generic message.

### Changed

- Raised `minimum_version` to `25.11.00.000`. The plugin depends on
  `Koha::File::Transports`, which does not exist before Koha 25.11; the previous
  `24.11.00.000` floor could never load.

## [1.0.0] - 2026-01-19

### Added

- Initial release
- Transport selection view showing all configured FTP/SFTP servers
- Directory browser with navigation (parent directory, root)
- File listing with name, size, modification time, and permissions (SFTP)
- DataTables integration for sortable, searchable file listings
- Support for both FTP and SFTP transports via Koha::File::Transport infrastructure

[Unreleased]: https://github.com/openfifth/koha-plugin-transport-browser/compare/v2.0.0...HEAD
[2.0.0]: https://github.com/openfifth/koha-plugin-transport-browser/compare/v1.1.2...v2.0.0
[1.1.2]: https://github.com/openfifth/koha-plugin-transport-browser/compare/v1.1.1...v1.1.2