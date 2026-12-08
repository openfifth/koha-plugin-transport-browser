# Transport Browser File Operations Implementation Plan

> **For agentic workers:** REQUIRED SUB-SKILL: Use superpowers:subagent-driven-development (recommended) or superpowers:executing-plans to implement this plan task-by-task. Steps use checkbox (`- [ ]`) syntax for tracking.

**Goal:** Let the Transport Browser download, upload, rename and delete files, gated by a per-transport operation matrix and a staff-login allowlist, behind `manage_file_transports`.

**Architecture:** Pure policy logic (settings parsing, authorization, name/path validation) lives in a new `Policy.pm` that needs no Koha runtime, so it is unit-tested directly. `TransportBrowser.pm` adds the permission gate, a `configure` page, and one operation runner that audits first (fail closed), then calls the Koha transport. Every request re-checks authorization server-side.

**Tech Stack:** Perl (Koha plugin, `Koha::Plugins::Base`), Template Toolkit, `Koha::File::Transport` API, `C4::Log::logaction`, `Test::More` / `Test::MockModule`.

**Spec:** `docs/superpowers/specs/2026-12-08-file-operations-design.md`

## Global Constraints

- Koha 25.11, `minimum_version` stays `25.11.00.000`.
- Tool entry (every request) requires `haspermission( $userid, { parameters => 'manage_file_transports' } )`; saving configure also requires it.
- Settings: plugin data key `config`, JSON `{ "transports": { "<id>": { "download":0|1, "upload":0|1, "rename":0|1, "delete":0|1 } }, "writers": ["<userid>", ...] }`. Missing means off.
- Operation allowed only if transport has it enabled AND userid is in `writers`. Superlibrarians get no exemption.
- Delete and rename: files only. No directory create/delete/rename, no recursion.
- Upload and rename refuse if target exists (case-insensitive compare against a listing of the current directory). Upload: streamed, 50 MB default cap.
- Names: reject empty, containing `/`, or containing NUL. Paths: reject any `..` segment.
- Audit: `logaction('TRANSPORT_BROWSER', <DOWNLOAD|UPLOAD|RENAME|DELETE>, $transport_id, $json_info)`, written BEFORE the operation; if it dies the operation is refused. Denied attempts are logged too. Downloads are audited.
- Existing installs stay view-only after upgrade. Do NOT bump version; the maintainer does it with `npm run release`.
- Tests run with `prove t/`; no network, no live server.

## Review Focus

- Name `..`, `a/b`, empty, or with NUL on upload/rename: refused, nothing sent to transport.
- User holding `manage_file_transports` but NOT in `writers` POSTs a delete directly: refused and logged, transport untouched.
- `logaction` dies: operation not run, user sees an error.
- Upload `Report.CSV` when `report.csv` exists: refused as a collision.
- Upload larger than the cap, and a zero-byte upload: oversize refused with a message; zero-byte handled without crashing.

## File Structure

- Create `Koha/Plugin/Com/OpenFifth/TransportBrowser/Policy.pm`: pure functions, no Koha imports.
- Create `Koha/Plugin/Com/OpenFifth/TransportBrowser/configure.tt`: configure page.
- Modify `Koha/Plugin/Com/OpenFifth/TransportBrowser.pm`: gate, `configure`, `_run_operation`, request dispatch.
- Modify `Koha/Plugin/Com/OpenFifth/TransportBrowser/tool.tt`: per-file buttons, upload form.
- Create `t/policy.t`, `t/operations.t`, `t/configure.t`.
- Modify `CHANGELOG.md`, `README.md`.

---

### Task 1: Policy module

**Files:**
- Create: `Koha/Plugin/Com/OpenFifth/TransportBrowser/Policy.pm`
- Test: `t/policy.t`

**Interfaces:**
- Produces (package `Koha::Plugin::Com::OpenFifth::TransportBrowser::Policy`):
  - `parse_settings($json_or_undef) -> { transports => {...}, writers => [...] }` (bad/empty JSON yields all-off defaults).
  - `allowed($settings, $userid, $transport_id, $op) -> 0|1`.
  - `valid_name($name) -> 0|1`; `valid_path($path) -> 0|1`.
  - `name_exists($name, \@listing_names) -> 0|1` (case-insensitive).
  - `our @OPS = qw(download upload rename delete)`; `our $MAX_UPLOAD_BYTES = 50*1024*1024`.

- [ ] **Step 1: Write failing tests in `t/policy.t`** covering: `parse_settings(undef)` and `parse_settings('not json')` give empty transports/writers; `allowed` is 1 only when op on for that transport id AND userid in writers; 0 when op off, userid absent, transport missing, or op unknown; `valid_name` rejects `''`, `'a/b'`, `"a\0b"`, accepts `'Report.CSV'`; `valid_path` rejects `'/a/../b'`, accepts `'/a/b'`; `name_exists('Report.CSV', ['report.csv'])` is 1.
- [ ] **Step 2: Run `prove -v t/policy.t`.** Expected: FAIL, module not found.
- [ ] **Step 3: Implement the signatures above in `Policy.pm`.** Use `JSON::MaybeXS`.
- [ ] **Step 4: Run `prove -v t/policy.t`.** Expected: PASS.
- [ ] **Step 5: Commit** `feat: add policy module for gated file operations`.

### Task 2: Permission gate and configure page

**Files:**
- Modify: `Koha/Plugin/Com/OpenFifth/TransportBrowser.pm` (`tool`, add `configure`, `_current_userid`, `_has_manage_permission`, `_load_settings`)
- Create: `Koha/Plugin/Com/OpenFifth/TransportBrowser/configure.tt`
- Test: `t/configure.t`

**Interfaces:**
- Consumes: `Policy::parse_settings`.
- Produces: `_current_userid($self) -> $userid` (from `C4::Context->userenv->{id}`); `_has_manage_permission($self, $userid) -> 0|1` (wraps `C4::Auth::haspermission`); `_load_settings($self) -> $settings`; `configure($self, $args)` renders form on GET and on POST (CSRF-checked, requires `_has_manage_permission`) saves via `store_data({ config => $json })` after dropping writers that match no patron `userid` (`Koha::Patrons->find({ userid => ... })`) and reporting them.

- [ ] **Step 1: Write failing tests in `t/configure.t`** with `_has_manage_permission` and `_current_userid` overridden: `tool()` for a user without permission outputs an access-denied page and never calls `_browse_transport`; `configure` POST without permission stores nothing; a POST with permission stores the posted matrix and writers; an unknown login is dropped and reported; `_load_settings` with no stored data is all-off.
- [ ] **Step 2: Run `prove -v t/configure.t`.** Expected: FAIL.
- [ ] **Step 3: Implement.** `tool` checks `_has_manage_permission` first on every request (deny page: HTTP 403 body). `configure.tt` lists every `Koha::File::Transports` row with four checkboxes and a textarea of one login per line, plus a CSRF token field.
- [ ] **Step 4: Run `prove t/`.** Expected: all pass.
- [ ] **Step 5: Add CHANGELOG entry** (new configure page; tool now requires `manage_file_transports`, so staff without it lose access; everything stays view-only until configured). **Commit** `feat: gate tool on manage_file_transports and add configure page`.

### Task 3: Operation runner with audit, plus delete

**Files:**
- Modify: `TransportBrowser.pm` (add `_run_operation`, `_audit`, request dispatch for `op=delete`), `tool.tt` (delete button with confirm step)
- Test: `t/operations.t`

**Interfaces:**
- Consumes: `Policy::allowed`, `valid_name`, `valid_path`, `_current_userid`, `_load_settings`.
- Produces: `_audit($self, $op, $transport_id, \%info)` (calls `logaction`, dies on failure); `_run_operation($self, \%args) -> { ok => 0|1, message => $text }` where `%args` = `transport`, `transport_id`, `userid`, `op`, `path`, `name`, optional `new_name`, `fh`, `size`. Order: validate -> `allowed` (denied: audit then return error) -> `_audit` (die means refuse) -> `change_directory($path)` -> call transport -> surface `_get_transport_error`.

- [ ] **Step 1: Write failing tests in `t/operations.t`** using a mock transport object recording calls and `Test::MockModule` on `C4::Log`: delete by allowed user calls `change_directory` then `delete_file($name)` once and audits first; user with permission but not in `writers` -> `ok=0`, transport untouched, denial audited; op disabled for that transport -> refused; `logaction` dying -> transport untouched and `ok=0`; invalid name or path -> refused, untouched.
- [ ] **Step 2: Run `prove -v t/operations.t`.** Expected: FAIL.
- [ ] **Step 3: Implement `_audit` and `_run_operation` (delete branch only).** POST handler in `tool` verifies CSRF, connects, calls `_run_operation`, re-renders the listing with a status message. Delete UI posts to a confirm view before the real POST.
- [ ] **Step 4: Run `prove t/`.** Expected: pass.
- [ ] **Step 5: Commit** `feat: add audited, gated delete`.

### Task 4: Rename

**Files:** Modify `TransportBrowser.pm` (rename branch in `_run_operation`), `tool.tt` (rename form); Test `t/operations.t`.

**Interfaces:** Consumes `_run_operation`, `Policy::name_exists`; the branch lists the current directory (`list_files()`) and refuses if `new_name` exists case-insensitively, else `rename_file($name, $new_name)`.

- [ ] **Step 1: Add failing tests:** rename succeeds and audits; `new_name` `'a/b'` refused; target `'REPORT.csv'` refused when `'report.csv'` exists; not-allowed user refused.
- [ ] **Step 2: Run `prove -v t/operations.t`.** Expected: new tests FAIL.
- [ ] **Step 3: Implement the rename branch and form.**
- [ ] **Step 4: Run `prove t/`.** Expected: pass.
- [ ] **Step 5: Commit** `feat: add audited, gated rename`.

### Task 5: Download

**Files:** Modify `TransportBrowser.pm` (download branch and streaming response), `tool.tt` (download link); Test `t/operations.t`.

**Interfaces:** Consumes `_run_operation`. Branch: `download_file($name, $tmpfile)` into a `File::Temp` file, then the tool prints `Content-Disposition: attachment` headers and streams it; temp file removed afterwards. `_run_operation` returns `{ ok, message, local_file }` for this op.

- [ ] **Step 1: Add failing tests:** allowed user gets `local_file` and an audit entry; not-allowed user or download-off transport gets refused with no `download_file` call; name `'../x'` refused.
- [ ] **Step 2: Run `prove -v t/operations.t`.** Expected: new tests FAIL.
- [ ] **Step 3: Implement.** Download link is a POST form (CSRF) so it is audited like writes.
- [ ] **Step 4: Run `prove t/`.** Expected: pass.
- [ ] **Step 5: Commit** `feat: add audited, gated download`.

### Task 6: Upload and docs

**Files:** Modify `TransportBrowser.pm` (upload branch), `tool.tt` (multipart upload form, shown only if allowed), `README.md`, `CHANGELOG.md`; Test `t/operations.t`.

**Interfaces:** Consumes `_run_operation` with `fh` and `size`. Branch: refuse if `size > $Policy::MAX_UPLOAD_BYTES` or name exists (case-insensitive, via `list_files()`), else `upload_file($fh, $name)`. Read the upload from the CGI handle without slurping it.

- [ ] **Step 1: Add failing tests:** allowed upload calls `upload_file` once with the name and audits first; `Report.CSV` refused when `report.csv` exists; `size` of cap+1 refused with a size message; zero-byte upload does not crash; name `'a/b'` refused; not-allowed user refused.
- [ ] **Step 2: Run `prove -v t/operations.t`.** Expected: new tests FAIL.
- [ ] **Step 3: Implement the branch and the multipart form** (form `enctype="multipart/form-data"`, CSRF token).
- [ ] **Step 4: Run `prove t/`.** Expected: all pass, including `00-load.t` and `parse_file_entry.t`.
- [ ] **Step 5: Document** the configure page, permission change, and defaults in `README.md` and `CHANGELOG.md`. **Commit** `feat: add audited, gated upload and document file operations`.
- [ ] **Step 6: Manual check in KTD** with an SFTP transport: view-only by default; enable delete and add own login; delete and re-upload a test file; confirm entries in the action log under `TRANSPORT_BROWSER`; confirm a non-listed user cannot POST an operation.

## Self-review notes

- Spec coverage: settings (T1, T2), permission gate and configure-save gate (T2), four operations (T3-T6), audit fail-closed (T3), collision, cap and name rules (T1, T4, T6), CHANGELOG note for lost access (T2), defaults off (T1).
- Open for the implementer to verify per the spec: how plugin runner handles CSRF on POST (use `Koha::Token`), per-variant `delete_file`/`rename_file` behaviour after `change_directory`, and `logaction` behaviour on the target Koha version.
