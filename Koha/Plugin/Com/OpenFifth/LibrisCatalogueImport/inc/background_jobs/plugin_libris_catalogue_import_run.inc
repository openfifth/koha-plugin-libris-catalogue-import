[%# Job detail blocks for the Libris catalogue import background job. Koha's
    admin/background_jobs.tt PROCESSes this file by job type and then the
    report, detail and js blocks. %]

[% BLOCK report %]
    [% SET report = job.report %]
    [% IF !report.outcome %]
        [% IF job.status == 'failed' %]
            <div class="alert alert-danger">[% lt('The import stopped before it could report a result. Check the Koha worker log.') | html %]</div>
        [% ELSE %]
            <div class="alert alert-info">[% lt('The import is queued or still running. Reload this page in a few minutes to see the result.') | html %]</div>
        [% END %]
    [% ELSE %]
        [% IF report.outcome == 'success' %]
            <div class="alert alert-info">[% lt('Import finished.') | html %]</div>
        [% ELSIF report.outcome == 'partial' %]
            <div class="alert alert-warning">[% lt('Import finished with problems.') | html %]</div>
        [% ELSIF report.outcome == 'skipped' %]
            <div class="alert alert-warning">[% lt('Import skipped.') | html %]</div>
        [% ELSE %]
            <div class="alert alert-danger">[% lt('Import failed.') | html %]</div>
        [% END %]
        <table>
            <tr>
                <td>[% lt('Records changed since') | html %]</td>
                <td>[% report.from | html %]</td>
            </tr>
            <tr>
                <td>[% lt('Until') | html %]</td>
                <td>[% report.until | html %]</td>
            </tr>
            <tr>
                <td>[% lt('Records staged') | html %]</td>
                <td>[% report.num_records | html %]</td>
            </tr>
            <tr>
                <td>[% lt('Records deleted') | html %]</td>
                <td>[% report.num_deleted | html %]</td>
            </tr>
        </table>
        [% IF report.error_message %]
            <pre>[% report.error_message | html %]</pre>
        [% END %]
        [% IF report.batch_id %]
            <p><a href="/cgi-bin/koha/tools/manage-marc-import.pl?import_batch_id=[% report.batch_id | uri %]">[% lt('Manage staged batch {id}', { id = report.batch_id }) | html %]</a></p>
        [% END %]
    [% END %]
[% END %]

[% BLOCK detail %]
[% END %]

[% BLOCK js %]
[% END %]
