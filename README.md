**English** · [Svenska](README.sv.md)

# Libris Catalogue Import

A Koha plugin that keeps your catalogue in step with the National Library of Sweden's [Libris](https://libris.kb.se) by importing new and changed bibliographic records every night.

It uses the [MARC21 export API](https://libris.kb.se/api/docs/en/reference/marc21/) that Libris provides: Libris exports its records, and this plugin imports them into Koha. Each run asks Libris for everything that changed since the last successful run, stages it as a normal Koha import batch, and (optionally) commits it. Because it goes through import batches, your **record matching rules, overlay actions, item actions and MARC modification templates** all apply, via a Koha *import profile*.

Two profiles are involved, and they are different things: the **Libris export profile** tells Libris which records to send you (set in this plugin's configuration), and the **Koha import profile** tells Koha what to do with them when they arrive (matching, overlay and item actions, MARC modification template).

![The plugin's configuration page: the Libris connection and export profile, how deleted records are handled, and the chosen Koha import profile with its matching rule and MARC modification template](docs/images/configure.png)

*The configuration page, with the selected import profile's matching rule and modification template shown.*

The plugin's own pages are available in English and Swedish, following the staff user's language in Koha. Run log messages stay in English.

This plugin only covers catalogue records, and only importing from Libris into Koha. Sending records the other way would be a separate plugin. Other Libris services (ILL, patrons, ...) are deliberately out of scope and would be separate plugins.

## Setup

1. Create an import profile with the matching rule and overlay/no-match/item actions you want. Koha has no management page for profiles yet (see [bug 30800](https://bugs.koha-community.org/bugzilla3/show_bug.cgi?id=30800)): on Tools → Stage MARC records for import, choose your options and use *Save profile*.
2. Install the plugin and enable the plugin cron job (`plugins_nightly` in your crontab; see the Koha plugins documentation).
3. Plugin → Configure:
   - Choose the import profile (the page then shows what it contains: matching rule, overlay/no-match/item actions and MARC modification template).
   - **Set your Libris sigel(s) on the `locations=` line of the Libris export profile.** This is the one setting you must change: it tells Libris whose records to send, and it is pre-filled with `CHANGEME`, which the plugin refuses to run with. The other Libris export profile options are described in the [Libris MARC21 export documentation](https://libris.kb.se/api/docs/en/reference/marc21/).

   The API address is pre-filled with the production Libris endpoint, so you don't need to look it up; it is only editable in case Libris moves it.
4. Leave **auto-commit off** for the first runs, so each batch stays staged for you to review before anything changes in your catalogue.
5. On the plugin's tool page, use **Run now** for a first run and check the staged batch. The run is queued as a Koha background job (the Koha worker, `koha-worker`, must be running) because Libris can take several minutes to prepare a large set of records; the result appears under Recent runs when it finishes. Only one run can be active at a time.
6. After changing settings, especially the import profile, records already fetched keep the old behaviour until Libris changes them again. The configure page offers to re-fetch the last 20 days after you save changed settings, and the tool page has **Re-fetch the last N days** (1 to 20) for the same purpose at any time. Libris serves at most 20 days back, so for older records ask Libris customer service for a full dump.

## How it works

- The first run fetches the last 20 days of changes: Libris refuses requests reaching back more than 3 weeks, because the API is for staying up to date, not for full dumps. **To load your existing catalogue, ask Libris customer service for a full dump** and import it separately. If nightly runs stop for more than 3 weeks, the next run restarts from 20 days back and is logged as `partial`, since the changes in the gap can't be fetched.
- `from` is the end of the previous successful run; `until` is now (UTC). The marker only advances after staging succeeds, so a failed run is retried from the same point. Libris subtracts one second from `from` itself, so keep the server clock on NTP.
- **Fields to keep when a record is updated** (optional, in the plugin configuration) lists tags such as `942` that hold local data. When a staged record will replace an existing one, the plugin copies those fields from the existing record into the staged record (and drops any the incoming record has), so you see the result when you review the batch. It applies only to this plugin's batches and only when the profile's overlay action is *replace*. Koha's own MARC overlay rules also apply at commit, but they are site-wide and can't be limited to this plugin.
- Deleted records arrive as a list of IDs after the MARC data (`deleted=append`). The plugin matches them to Koha records on **field 001** and either logs them or deletes them. A record that still has items is never deleted.
- Staged batches follow the usual Koha workflow. Leave auto-commit off to have a cataloguer review each night's batch.

## Known limitations

- Deletion matching assumes the IDs Libris lists are the values held in 001. This needs confirming against live data.
- Bibliographic records only; authorities and holdings are not imported.
- Looking records up by 001 is a database search per deleted ID, so it is intended for nightly volumes, not bulk deletions.
- Deletions are handled by the plugin because Koha's stage/commit code doesn't act on a deleted flag (`d`) in the MARC leader. If it did, the ID list would not be needed.

## Migrating from ftp2koha

If you currently use the `ftp2koha.pl` script (with `libris_via_oai.sh`) to bring Libris records into Koha, this plugin replaces it. The script's YAML options become a Koha import profile, a matching rule and a MARC modification template (Tools → MARC modification templates), plus two plugin settings.

**The migration wizard does most of this for you.** On the plugin's configuration page, follow *Migrate from ftp2koha*, then paste or upload your ftp2koha YAML file. The wizard shows what it becomes, and nothing changes until you press a button: *Apply these settings* sets the framework and the fields to keep, and *Create template* makes a new MARC modification template (it never changes an existing one) from `delete_fields`, `delete_fields_on_content`, `filter_on_852b` and `add_fields`. It also tells you how to build the matching rule, and lists everything that can't be carried over. It doesn't convert item creation (the default and special item values) yet; set those up by hand. You then choose the new template in your import profile. The table below is the full mapping.

| ftp2koha option | In this plugin |
|---|---|
| `libris_via_oai.sh`, `export.properties` | The **Libris export profile** on the configure page. The plugin keeps track of the time window itself. |
| `frameworkcode` | The **framework** and **overlay framework** settings. |
| `fallback_to_001_matching`, `match_on_isbn` | The **matching rule** (Administration → Record matching rules) in your import profile. Use 001 as a match point with 003 as a required check; add a second, lower-scoring 001 match point for the fallback and an ISBN (020$a) match point if you want ISBN matching. |
| Insert / update behaviour | The profile's **overlay**, **no-match** and **item** actions. |
| `delete_fields` | One *delete field* action per field in the modification template. |
| `delete_fields_on_content` | A *delete field* action with the condition *if* the field's subfield *matches* a regular expression, e.g. `^qlit$`. |
| `filter_on_852b` | A *delete field* action on 852 with the condition *if* 852$b *does not match* `^(A\|X)$`. |
| `add_fields` | An *add field* action with the condition *if* the field *does not exist*. |
| `preserve_fields` | The plugin's **Fields to keep when a record is updated** setting (a list of tags, e.g. `942, 590`). It works like ftp2koha: those fields are taken from the existing record and the incoming ones are dropped. |
| `item_values_from_record`, `callnumber_field` | A *copy field* action, e.g. 852$h to 952$o. Repeated values are not joined with a delimiter. |
| `skip_items`, default and `special_items` item values | Tick *Parse items* in the import profile and set its item action to *Add items only for new records*. Build the item with *update field* actions on 952 (one per subfield: the first creates the field, the rest add to it); a later action with a condition, such as 008 position 22 matching `^.{22}j`, overrides the earlier value. When several conditions match, the last one wins, where ftp2koha used the first. This is untested against Libris data, so check a staged batch first. |
| `--test` | Leave **auto-commit** off and review the staged batch. |
| `cleanup`, `local_dir`, `subtract_hours`, `ftp_*` | Not needed: the plugin fetches from the Libris API directly. |

Two things work differently. The modification template runs when the records are staged, before matching, so it treats new and matched records alike (ftp2koha applied some options only to one or the other); only the item action can tell them apart. And the plugin also handles records Libris has deleted, which ftp2koha never did.

**Not available in the plugin:**

- Skipping records by content (`skip_records`). A modification template can't drop a record.
- Updating the notes or other fields of existing items when a record changes (`update_item_values_from_record`).
- Generating barcodes for imported items (`barcode: auto`).
- Fetching from FTP or any source other than Libris, and re-importing a range of dated files (`import_backlog.pl`). Files from other sources can still be loaded by hand with Tools → Stage MARC records for import, using the same import profile.

## Development

```bash
export KOHA_PLUGIN_DIR=$(pwd) && prove t/
npm run release:patch   # bump version, tag, push (CI builds the .kpz)
```

## Licence

This plugin is licensed under the GNU Affero General Public License v3.0 or later (`AGPL-3.0-or-later`). See [LICENSE](LICENSE).
