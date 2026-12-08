# Transport Browser: gated file operations

Date: 2026-12-08
Status: draft, awaiting approval (builder check done)

## Intent and why

The Transport Browser is view-only. While fixing bad Oracle submission data
we needed to delete two already-uploaded files from a customer SFTP server and
upload corrected ones, and had to leave Koha to do it. We want the browser to
download, upload, rename and delete files, but only where an administrator has
explicitly allowed it, and only for named staff, because delete and upload on a
live customer server is dangerous.

## Goals

- Add download, upload, rename and delete of files to the browser.
- Entry to the tool requires the Koha permission `parameters` /
  `manage_file_transports` (the permission that guards
  `admin/file_transports.pl`).
- A new configure page holds all settings:
  - per transport, which of the four operations are enabled (all off by default);
  - a list of staff, identified by login (`userid`), who may use enabled operations.
- An operation is allowed only if the transport has it enabled AND the user is on
  the staff list. Everyone else keeps today's view-only behaviour.
- Every operation is enforced server-side, not only by hiding buttons.
- Every attempted write is recorded in Koha's action log.

## Non-goals

- Creating, deleting or renaming directories, recursive operations.
- Previewing or editing file contents in the browser.
- Per-path rules, per-user-per-transport matrices, patron-category rules.
- Registering new Koha permission flags (plugins cannot).
- Changing behaviour for existing installs: after upgrade everything stays
  view-only until someone configures it.

## Anti-goals

- Any route by which a user not on the staff list, or a transport with the
  operation off, can change or read-for-download a file. Hiding a button without
  a server check counts as a failure.
- Superlibrarians gaining write access implicitly. They are subject to the staff
  list like everyone else.
- A delete or overwrite that happens without an explicit confirmation.

## Constraints

- Koha 25.11 (`minimum_version` 25.11.00.000). Plugin has one tool page
  (`tool.tt`) and no configure page or stored settings today.
- Use Koha's transport API (`Koha::File::Transport`: `upload_file`,
  `download_file`, `rename_file`, `delete_file`, `change_directory`,
  `list_files`). Existing browsing deliberately uses `change_directory()` then
  argument-less calls because variants (SFTP, FTP, Local) differ in what they
  accept; file operations follow the same pattern.
- Settings stored with the plugin's `store_data` / `retrieve_data`.
- Existing test layout: `t/*.t` run with `prove t/`. No live server in tests.

## Approaches considered

- **A. Staff allowlist plus per-transport operation matrix (chosen).** Explicit,
  easy to explain; cost is two lists to maintain.
- B. Same matrix, but "who" is a patron category. Less to maintain but too
  coarse (cannot say "only this person may delete").
- C. One global level plus staff allowlist. Simpler but lets allowed staff
  delete on every transport, including production.

Chosen by the user: A, with individuals identified by login.

## Design

### Settings
One JSON value stored under the plugin's data, shape:

    { "transports": { "<transport_id>": { "download":0|1, "upload":0|1,
                                           "rename":0|1, "delete":0|1 } },
      "writers": [ "<userid>", ... ] }

Missing transport or missing key means off. The configure page lists every
transport from `Koha::File::Transports` with four checkboxes, plus a
login list editor that validates each entry against existing patrons.

### Authorization
A single pure function `_allowed( $userid, $transport_id, $op )` returns true
only if the op is enabled for the transport and `$userid` is in `writers`.
Entry to the tool (every request, browse or operation) first checks
`haspermission( $userid, { parameters => 'manage_file_transports' } )` and
denies otherwise. This is intentional (decided by the user): staff who can open
the tool today but lack that permission lose access entirely after upgrade; call
this out in the CHANGELOG. Saving settings on the configure page ALSO requires
`manage_file_transports` (on top of Koha's plugin configure access), so nobody
can grant themselves write access without it. (Builder-check finding; my call.) The UI shows only the controls the user is allowed to use; the
server re-checks on every request.

### Operations
All write operations are POST with a CSRF token. Each does
`change_directory(<current path>)` then the operation on a bare file name.

- **Download:** streams the file to the browser.
- **Upload:** file chosen in the browser, saved into the current directory
  under a validated name, streamed rather than held in memory, with a 50 MB
  default size cap (my call) that is refused with a clear message. Refuses if a
  file of that name already exists (user deletes first); no silent overwrite.
  "Exists" is decided from a listing of the current directory and compared
  case-insensitively (my call), since some servers are case-insensitive.
- **Rename:** new name validated; refuses if the target exists.
- **Delete:** files only, after an explicit confirmation step.

Path and name safety: reject empty names, names containing `/` or NUL, and any
`..` segment in the requested path; keep all paths under the transport's
configured base path as browsing already does.

### Audit
Each attempted operation, downloads included (my call), allowed or denied,
success or failure, is written via
`logaction` with module `TRANSPORT_BROWSER`, the operation, transport id, path,
file name and outcome.

Fail closed (decided by the user): the audit record is written BEFORE the
operation runs, and if writing it fails the operation is refused. In the 25.11
branch checked, `logaction` has no system-preference switch for a plugin's own
module, so no pref check is needed; the only way logging can be off is the write
failing, which the fail-closed rule covers. A denied attempt is logged too.
Re-verify against the target Koha version when building.

### Errors
Transport failures are surfaced to the user using the existing
`_get_transport_error`, as browsing does.

### Testing
Unit tests, with a mocked transport and no network, for `_allowed`, name/path
validation, settings parsing and defaults. Existing `t/00-load.t` and
`t/parse_file_entry.t` must still pass.

## Left to the builder

- Exact UI layout and wording; use existing Koha staff styles.
- Whether the staff list editor is a textarea or a patron search widget.
- How to stream downloads and read uploads in the plugin runner.
- Confirmation mechanism (modal vs. confirm step page).
- Per-variant details of `delete_file` / `rename_file` / `download_file` once a
  directory has been set; verify against SFTP, FTP and Local.
- CHANGELOG and README updates; version bump is done by the maintainer via
  `npm run release`, not by the builder.
