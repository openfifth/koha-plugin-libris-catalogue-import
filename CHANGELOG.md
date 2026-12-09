# Changelog

All notable changes to this project will be documented in this file.

The format is based on [Keep a Changelog](https://keepachangelog.com/en/1.0.0/),
and this project adheres to [Semantic Versioning](https://semver.org/spec/v2.0.0.html).

Add user-visible changes under the `[Unreleased]` heading below as you work.
On the next `npm run release:*`, `increment_version.js` promotes `[Unreleased]`
to a dated `[X.Y.Z]` section and inserts a fresh empty `[Unreleased]` above it
along with the comparison links — do not edit the heading or the links by hand.

## [Unreleased]

## [0.6.2] - 2026-12-09

## [0.6.1] - 2026-12-09

## [0.6.0] - 2026-12-09

### Added

- Tool page: "Re-fetch the last N days" (1 to 20) stages records changed in that period again, for example after changing the import profile. Libris serves at most 20 days.
- After saving changed settings, the configure page offers to re-fetch the last 20 days so already fetched records are staged again with the new settings.

### Fixed

- The job detail page said "Import failed." while the import was still running. It now says the import is queued or running until a result exists.
- A 20 day re-fetch was reported as a gap ("more than 3 weeks ago", outcome `partial`) because its start had slipped a few seconds past Libris's limit by the time the worker ran it. A request beyond the limit is now quietly trimmed.

### Changed

- A run with an explicit start now starts at the earlier of that and the last successful run, so a short re-fetch can't leave a gap.

## [0.5.2] - 2026-12-08

### Fixed

- Migration wizard: the Analyse, Apply and Create template buttons failed with "op must start with cud-" on Koha 25.11, which requires state-changing POST operations to be named `cud-*`.

## [0.5.1] - 2026-12-04

### Fixed

- The plugin failed to load on community Koha 25.11 (`Can't locate Koha/MarcModificationTemplates.pm`), so v0.5.0's CI failed and it was never released. The migration wizard now uses the `C4::MarcModificationTemplates` functions, which every supported Koha has.

## [0.5.0] - 2026-12-04

### Added

- A **Fields to keep when a record is updated** setting (e.g. `942, 590`). When a staged record will replace an existing one, those fields are copied from the existing record into the staged record and the incoming ones dropped, so locally maintained fields survive an overlay. It applies only to this plugin's batches and only with the *replace* overlay action, and the result is visible when reviewing the batch. This replaces the site-wide MARC overlay rules as the way to do what ftp2koha's `preserve_fields` did.
- README (English and Swedish): a "Migrating from ftp2koha" section mapping the script's options to import profile, matching rule and MARC modification template settings, and listing what the plugin can't do.
- A **Migrate from ftp2koha** wizard, linked from the configuration page. Paste or upload an ftp2koha YAML config to see what it becomes: *Apply these settings* sets the framework and the fields to keep; *Create template* makes a new MARC modification template from `delete_fields`, `delete_fields_on_content`, `filter_on_852b` and single-subfield `add_fields` (an existing template is never changed). It also advises on the record matching rule and lists what can't be carried over. Item creation (default and special item values) isn't converted yet.

### Fixed

- The tool page failed to compile (a 500) in Koha's Template Toolkit 2.27: `SET x = PROCESS …` and `SET x = BLOCK` aren't valid there. The assignments no longer use `SET`. A new test parses every template so a syntax error can't ship unnoticed. Affects 0.4.0.

## [0.4.0] - 2026-12-03

### Added

- The configuration page, tool page and background job detail are now translatable, with a Swedish translation (`locale/sv.json`), shown when the staff user's language is Swedish. Run-log messages and cron/worker output stay in English.
- `README.sv.md`, a Swedish translation of the README.

## [0.3.6] - 2026-11-11

## [0.3.5] - 2026-11-11

### Changed

- Removed the "first run: fetch changes since" setting (any stored value is ignored). Libris refuses `from` more than 3 weeks back, so the first run now fetches the last 20 days. A marker older than 3 weeks is clamped the same way and the run logged as `partial`.
- Docs and configure page: removed the unsupported mention of a Libris staging environment, and made the `locations=` (sigel) requirement and the auto-commit-off first-run advice prominent.

## [0.3.4] - 2026-11-05

## [0.3.3] - 2026-11-05

### Fixed

- A run where nothing had changed in Libris failed with "Libris returned data but no valid MARC records could be read from it". Libris answers with an empty `<collection>` rather than an empty body, which was mistaken for data. It is now a successful run with no batch.
- When MARC parsing does fail, the error now includes Koha's parse errors.

## [0.3.2] - 2026-11-05

## [0.3.1] - 2026-11-05

### Fixed

- The background job's detail page in Koha returned a 500 because the plugin supplied no template for its job type. It now shows the run's outcome, window, record counts and batch link.

## [0.3.0] - 2026-11-05

### Changed

- "Run now" queues a Koha background job instead of running in the web request, so a large export no longer hits the browser or proxy timeout. The tool page links to the job and shows the result under Recent runs when it finishes. This needs the Koha worker (`koha-worker`) to be running.
- Only one export can run at a time. "Run now" is disabled while a job is queued or running, and a second run (including the nightly cron) is logged as `skipped` rather than fetching the same window twice.

### Fixed

- Every export request was rejected by Libris with `400 Bad Request` because the colons in the `from`/`until` timestamps were sent percent-encoded (`%3A`). They are now sent literally.

## [0.2.3] - 2026-11-05

## [0.2.2] - 2026-11-05

### Fixed

- A first-run start date entered as a bare date (`2026-11-04`) made Libris reject the export with `400 Bad Request`. Bare dates are now sent as midnight UTC.

### Changed

- A failed export now reports the time window requested and the explanation Libris returned, not just the HTTP status.

## [0.2.1] - 2026-11-05

### Changed

- Adopt the plugin template's CI and release tooling: `npm run release:*` scripts and preflight, `DEVELOPMENT.md`, a `t/00-load.t` smoke test and the GitHub Actions workflow (already current/customised, left as is).

- Relicensed under AGPL-3.0-or-later: added `LICENSE`, SPDX header, and `license`/`license_url` plugin metadata (the licence is also stated in the description, which is what Koha displays).

## [0.2.0] - 2026-10-14

### Added
- The configuration page now shows the contents of the selected import profile: its options, the record matching rule (match points, required checks, threshold) and the MARC modification template actions.

## [0.1.2] - 2026-10-13

## [0.1.1] - 2026-10-13

### Added
- Initial plugin: nightly fetch of changed bibliographic records from the Libris MARC21 export API, staged as a normal Koha import batch (using an import profile's matcher, overlay, no-match and item actions) with optional auto-commit.
- Deleted-record handling (`ignore`, `log`, or `delete` when the Koha record has no items), driven by the `deleted=append` ID list and matched on field 001.
- Run history and "Run now" on the tool page; the fetch window only advances after a successful staging run.

[Unreleased]: https://github.com/openfifth/koha-plugin-libris-catalogue-import/compare/v0.6.2...HEAD
[0.6.2]: https://github.com/openfifth/koha-plugin-libris-catalogue-import/compare/v0.6.1...v0.6.2
[0.6.1]: https://github.com/openfifth/koha-plugin-libris-catalogue-import/compare/v0.6.0...v0.6.1
[0.6.0]: https://github.com/openfifth/koha-plugin-libris-catalogue-import/compare/v0.5.2...v0.6.0
[0.5.2]: https://github.com/openfifth/koha-plugin-libris-catalogue-import/compare/v0.5.1...v0.5.2
[0.5.1]: https://github.com/openfifth/koha-plugin-libris-catalogue-import/compare/v0.5.0...v0.5.1
[0.5.0]: https://github.com/openfifth/koha-plugin-libris-catalogue-import/compare/v0.4.0...v0.5.0
[0.4.0]: https://github.com/openfifth/koha-plugin-libris-catalogue-import/compare/v0.3.6...v0.4.0
[0.3.6]: https://github.com/openfifth/koha-plugin-libris-catalogue-import/compare/v0.3.5...v0.3.6
[0.3.5]: https://github.com/openfifth/koha-plugin-libris-catalogue-import/compare/v0.3.4...v0.3.5
[0.3.4]: https://github.com/openfifth/koha-plugin-libris-catalogue-import/compare/v0.3.3...v0.3.4
[0.3.3]: https://github.com/openfifth/koha-plugin-libris-catalogue-import/compare/v0.3.2...v0.3.3
[0.3.2]: https://github.com/openfifth/koha-plugin-libris-catalogue-import/compare/v0.3.1...v0.3.2
[0.3.1]: https://github.com/openfifth/koha-plugin-libris-catalogue-import/compare/v0.3.0...v0.3.1
[0.3.0]: https://github.com/openfifth/koha-plugin-libris-catalogue-import/compare/v0.2.3...v0.3.0
[0.2.3]: https://github.com/openfifth/koha-plugin-libris-catalogue-import/compare/v0.2.2...v0.2.3
[0.2.2]: https://github.com/openfifth/koha-plugin-libris-catalogue-import/compare/v0.2.1...v0.2.2
[0.2.1]: https://github.com/openfifth/koha-plugin-libris-catalogue-import/compare/v0.2.0...v0.2.1