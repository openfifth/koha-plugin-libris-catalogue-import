# SPDX-License-Identifier: AGPL-3.0-or-later
#
# Copyright 2026 Open Fifth
#
# This program is free software: you can redistribute it and/or modify it
# under the terms of the GNU Affero General Public License as published by
# the Free Software Foundation, either version 3 of the License, or (at your
# option) any later version.
#
# This program is distributed in the hope that it will be useful, but WITHOUT
# ANY WARRANTY; without even the implied warranty of MERCHANTABILITY or
# FITNESS FOR A PARTICULAR PURPOSE. See the GNU Affero General Public License
# for more details.
#
# You should have received a copy of the GNU Affero General Public License
# along with this program. If not, see <https://www.gnu.org/licenses/>.

package Koha::Plugin::Com::OpenFifth::LibrisCatalogueImport;

use Modern::Perl;

use base qw(Koha::Plugins::Base);

# Core Perl modules
use File::Temp qw(tempfile);
use Try::Tiny qw(catch try);

# CPAN modules
use JSON ();
use LWP::UserAgent;
use YAML::XS ();

# Koha modules
use C4::Biblio qw( DelBiblio );
use C4::Context;
use C4::Languages;
use C4::ImportBatch
    qw( RecordsFromISO2709File RecordsFromMARCXMLFile BatchStageMarcRecords BatchCommitRecords SetImportBatchMatcher SetImportBatchOverlayAction SetImportBatchNoMatchAction SetImportBatchItemAction BatchFindDuplicates );
use C4::Matcher;
use C4::MarcModificationTemplates qw( GetModificationTemplates GetModificationTemplateActions AddModificationTemplate AddModificationTemplateAction );
use Koha::BiblioFrameworks;
use Koha::BackgroundJobs;
use Koha::Biblios;
use Koha::Database;
use Koha::ImportBatches;
use Koha::ImportBatchProfiles;
use Koha::Import::Records;
use Koha::Logger;

use Koha::Plugin::Com::OpenFifth::LibrisCatalogueImport::Export
    qw( profile_format build_uri split_payload iso8601_utc clamp_from window_start refetch_window default_url default_profile error_detail has_records );
use Koha::Plugin::Com::OpenFifth::LibrisCatalogueImport::Migrate qw( analyse );
use Koha::Plugin::Com::OpenFifth::LibrisCatalogueImport::Preserve qw( parse_tags preserve_fields );
use Koha::Plugin::Com::OpenFifth::LibrisCatalogueImport::ProfileSummary qw( summarise_profile describe_matcher describe_template_action );
use Koha::Plugin::Com::OpenFifth::LibrisCatalogueImport::I18N qw( translator N__ );

our $VERSION         = '0.5.2';

our $metadata = {
    name            => 'Libris Catalogue Import',
    namespace       => 'libris_catalogue_import',
    author          => 'Open Fifth',
    date_authored   => '2026-10-13',
    date_updated    => '2026-12-08',
    minimum_version => '25.11.00',
    maximum_version => '26.05.00',
    version         => $VERSION,
    license         => 'AGPL-3.0-or-later',
    license_url     => 'https://www.gnu.org/licenses/agpl-3.0.html',
    description     => 'Nightly import of new and changed bibliographic records from the National Library of Sweden (Libris) MARC21 export API. Records are staged as a normal import batch, so your record matching rules, overlay rules and MARC modification templates all apply. Licensed under AGPL-3.0-or-later.',
};

# IMPLEMENTED PLUGIN HOOKS

sub new {
    my ( $class, $args ) = @_;

    $args->{'metadata'} = $metadata;
    $args->{'metadata'}->{'class'} = $class;

    my $self = $class->SUPER::new($args);
    $self->{cgi}    = CGI->new();
    $self->{logger} = Koha::Logger->get;

    return $self;
}

sub install {
    my ($self) = @_;

    my $table = $self->_log_table_name;
    C4::Context->dbh->do(qq{
        CREATE TABLE IF NOT EXISTS $table (
            id             INT(11) NOT NULL AUTO_INCREMENT,
            started_on     DATETIME NOT NULL,
            from_ts        VARCHAR(20) NOT NULL,
            until_ts       VARCHAR(20) NOT NULL,
            outcome        VARCHAR(10) NOT NULL,
            batch_id       INT(11) DEFAULT NULL,
            num_records    INT(11) NOT NULL DEFAULT 0,
            num_deleted    INT(11) NOT NULL DEFAULT 0,
            error_message  TEXT DEFAULT NULL,
            PRIMARY KEY (id)
        )
    });

    return 1;
}

sub upgrade {
    my ($self) = @_;
    return 1;
}

sub uninstall {
    my ($self) = @_;
    C4::Context->dbh->do( 'DROP TABLE IF EXISTS ' . $self->_log_table_name );
    return 1;
}

sub configure {
    my ( $self, $args ) = @_;
    my $cgi = $self->{cgi};

    # The migration wizard is served from here rather than from a method of
    # its own: Koha checks the plugins permission by method name, and
    # `configure` is the one that fits changing the plugin's configuration.
    return $self->_migrate_page($args) if $cgi->param('migrate');

    my $template = $self->get_template( { file => 'configure.tt' } );
    my $t        = $self->_translator;

    if ( $cgi->param('save') ) {
        my $result = $self->_validate_settings( $self->_settings_from_cgi, $t );
        if ( $result->{error} ) {
            $template->param( error_message => $result->{error} );
        } else {
            my $before  = $self->_settings;
            my $changed = grep { ( $before->{$_} // '' ) ne ( $result->{settings}{$_} // '' ) } _setting_keys();
            $self->store_data( $result->{settings} );
            $template->param( success_message => $t->('Configuration saved successfully.') );

            # Records already fetched keep the old settings until Libris changes
            # them again, so offer to fetch the recent window once more.
            $template->param( offer_refetch => 1 ) if $changed && $self->_is_configured;
        }
    }

    if ( $cgi->param('refetch') && $self->_is_configured ) {
        $template->param( enqueue_result => $self->_enqueue_refetch( $cgi->param('refetch_days'), $t, $template ) );
    }

    $template->param(
        lt                 => $t,
        js_labels          => JSON->new->canonical->encode( { map { $_ => $t->($_) } _js_strings() } ),
        settings           => $self->_settings,
        available_profiles => Koha::ImportBatchProfiles->search(),
        profile_details    => JSON->new->canonical->encode( $self->_profile_details($t) ),  # characters, not bytes: TT encodes on output
        frameworks         => Koha::BiblioFrameworks->search( {}, { order_by => ['frameworktext'] } ),
        last_until         => $self->retrieve_data('last_until'),
    );

    $self->output_html( $template->output() );
}

# MIGRATION WIZARD

# The largest ftp2koha configuration we'll parse (the sample is about 6 KB)
use constant MAX_MIGRATE_BYTES => 200 * 1024;

# The arguments AddModificationTemplateAction takes after the template id, in order
my @TEMPLATE_ACTION_ARGS = qw(
    action field_number from_field from_subfield field_value to_field to_subfield
    to_regex_search to_regex_replace to_regex_modifiers conditional conditional_field
    conditional_subfield conditional_comparison conditional_value conditional_regex description
);

sub _migrate_page {
    my ( $self, $args ) = @_;
    my $cgi      = $self->{cgi};
    my $template = $self->get_template( { file => 'migrate.tt' } );
    my $t        = $self->_translator;
    my $post     = ( $cgi->request_method // '' ) eq 'POST';
    my $op       = $post ? ( $cgi->param('op') // '' ) : '';

    my %param = ( lt => $t );

    # The configuration is pasted or uploaded; either way it stays in the page
    my $yaml = $cgi->param('config_yaml') // '';
    if ( my $fh = $cgi->upload('config_file') ) {
        $yaml = do { local $/; <$fh> };
        utf8::decode($yaml);
    }
    $yaml =~ s/\r\n/\n/g;
    $param{config_yaml} = $yaml;

    my $config;
    if ( $yaml =~ /\S/ ) {
        if ( length($yaml) > MAX_MIGRATE_BYTES ) {
            $param{error_message} = $t->('That is too large to be an ftp2koha configuration.');
        } else {
            local $YAML::XS::LoadBlessed = 0;
            $config = try { YAML::XS::Load($yaml) }
            catch {
                my $error = "$_";
                $error =~ s/\s+at \S+ line \d+\.?\s*\z//;
                $param{error_message} = $t->( 'Could not read the YAML: {error}', { error => $error } );
                undef;
            };
            if ( defined $config && ref $config ne 'HASH' ) {
                $param{error_message} = $t->('That is not an ftp2koha configuration: expected a YAML mapping of options.');
                undef $config;
            }
        }
    }

    if ($config) {
        my $analysis = analyse( $config, $t );

        if ( $op eq 'cud-apply_settings' ) {
            my $result = $self->_apply_migrated_settings( $analysis->{settings}, $t );
            @param{ $result->{error} ? 'error_message' : 'success_message' } = ( $result->{error} // $result->{message} );
        } elsif ( $op eq 'cud-create_template' ) {
            my $result = $self->_create_migrated_template( scalar $cgi->param('template_name'), $analysis->{actions}, $t );
            @param{ $result->{error} ? 'error_message' : 'success_message' } = ( $result->{error} // $result->{message} );
        }

        $param{analysis}            = $analysis;
        $param{action_descriptions} = [ map { describe_template_action( $_, $t ) } @{ $analysis->{actions} } ];
        $param{template_name}       = scalar $cgi->param('template_name') // 'ftp2koha migration';
        $param{current}             = { map { $_ => $self->retrieve_data($_) // '' } qw( framework preserve_fields ) };
    }

    $template->param(%param);
    $self->output_html( $template->output() );
}

# Stores the framework and "fields to keep" found in an ftp2koha configuration.
# Only these two plugin settings are touched.
sub _apply_migrated_settings {
    my ( $self, $settings, $t ) = @_;

    my %values;
    if ( defined $settings->{framework} ) {
        return { error => $t->( 'The framework {framework} does not exist in this Koha.', { framework => $settings->{framework} } ) }
            unless Koha::BiblioFrameworks->find( $settings->{framework} );
        $values{framework} = $settings->{framework};
    }
    if ( defined $settings->{preserve_fields} ) {
        my ( $tags, $bad ) = parse_tags( $settings->{preserve_fields} );
        return { error => $t->( 'These are not valid MARC tags to keep: {tags}. Use three digits, such as 942.', { tags => join( ', ', @$bad ) } ) } if @$bad;
        $values{preserve_fields} = join ', ', @$tags;
    }
    return { error => $t->('There are no plugin settings in this configuration.') } unless %values;

    $self->store_data( \%values );
    return { message => $t->('The settings were applied.') };
}

# Creates a new MARC modification template from the actions found in an
# ftp2koha configuration. Never overwrites: Koha doesn't keep template names
# unique, so a name that is already taken is refused.
sub _create_migrated_template {
    my ( $self, $name, $actions, $t ) = @_;

    $name //= '';
    $name =~ s/^\s+|\s+$//g;
    return { error => $t->('A template needs a name.') } unless length $name;
    return { error => $t->('There are no template actions to create.') } unless $actions && @$actions;

    # Koha::MarcModificationTemplates doesn't exist in every supported Koha
    # (community 25.11 has only the C4 functions), so look the name up with those.
    # MySQL compares names without regard to case, so do the same.
    return { error => $t->( 'A template named {name} already exists. Choose another name.', { name => $name } ) }
        if grep { lc( $_->{name} ) eq lc $name } GetModificationTemplates();

    Koha::Database->new->schema->txn_do(
        sub {
            my $template_id = AddModificationTemplate($name);
            for my $action (@$actions) {
                AddModificationTemplateAction( $template_id, @{$action}{@TEMPLATE_ACTION_ARGS} );
            }
        }
    );

    return { message => $t->( 'Template {name} created with {count} actions. Choose it in your import profile to use it.', { name => $name, count => scalar @$actions } ) };
}

# Every import profile flattened for display on the configuration page,
# keyed by profile id: its own options plus the contents of its record
# matching rule and MARC modification template.
sub _profile_details {
    my ( $self, $t ) = @_;

    my %template_names = map { $_->{template_id} => $_->{name} } GetModificationTemplates();

    my %details;
    my $profiles = Koha::ImportBatchProfiles->search();
    while ( my $profile = $profiles->next ) {
        my $matcher;
        if ( my $matcher_id = $profile->matcher_id ) {
            if ( my $m = C4::Matcher->fetch($matcher_id) ) {
                $matcher = describe_matcher( $m->dump, $m->threshold, $t );
            }
        }

        my $template;
        if ( my $template_id = $profile->template_id ) {
            $template = {
                name    => $template_names{$template_id} // '',
                actions => [ GetModificationTemplateActions($template_id) ],
            };
        }

        $details{ $profile->id } = summarise_profile(
            {
                profile  => $profile->unblessed,
                matcher  => $matcher,
                template => $template,
                t        => $t,
            }
        );
    }

    return \%details;
}

sub tool {
    my ( $self, $args ) = @_;
    my $cgi      = $self->{cgi};
    my $template = $self->get_template( { file => 'tool.tt' } );
    my $t        = $self->_translator;

    if ( $cgi->param('run_now') ) {
        if ( $self->_is_configured ) {
            $template->param( enqueue_result => $self->enqueue_run( t => $t ) );
        }
    } elsif ( $cgi->param('refetch') ) {
        if ( $self->_is_configured ) {
            $template->param( enqueue_result => $self->_enqueue_refetch( $cgi->param('refetch_days'), $t, $template ) );
        }
    }

    my $table = $self->_log_table_name;
    my $runs  = C4::Context->dbh->selectall_arrayref(
        "SELECT * FROM $table ORDER BY id DESC LIMIT 50",
        { Slice => {} }
    );

    $template->param(
        lt         => $t,
        runs       => $runs,
        last_until => $self->retrieve_data('last_until'),
        configured => $self->_is_configured ? 1 : 0,
        active_job => $self->active_job,
    );

    $self->output_html( $template->output() );
}

sub cronjob_nightly {
    my ($self) = @_;

    unless ( $self->_is_configured ) {
        $self->{logger}->info('Libris Catalogue Import is not configured, skipping');
        return;
    }

    $self->run_export;
    return;
}

# BACKGROUND JOBS

# Registers the job class with Koha so the worker can run it.
sub background_tasks {
    return {
        run => {
            class => 'Koha::Plugin::Com::OpenFifth::LibrisCatalogueImport::Job',
            name  => 'Libris catalogue import',
        },
    };
}

# Koha's job detail page PROCESSes background_jobs/<job type>.inc; this makes
# our copy (in inc/) findable. Without it the page fails with a 500.
sub template_include_paths {
    my ($self) = @_;
    return [ $self->mbf_path('inc') ];
}

# A queued or running job older than this is assumed dead (e.g. the worker
# was down) so it cannot block new runs forever.
use constant STALE_JOB_HOURS => 12;

=head2 active_job

Returns the pending or running Libris import job, if any.

=cut

sub active_job {
    my ($self) = @_;

    require Koha::Plugin::Com::OpenFifth::LibrisCatalogueImport::Job;
    require Koha::DateUtils;
    my $cutoff = Koha::DateUtils::dt_from_string()->subtract( hours => STALE_JOB_HOURS );

    return Koha::BackgroundJobs->search(
        {
            type        => Koha::Plugin::Com::OpenFifth::LibrisCatalogueImport::Job->job_type,
            status      => [ 'new', 'started' ],
            enqueued_on => { '>' => Koha::Database->new->schema->storage->datetime_parser->format_datetime($cutoff) },
        },
        { order_by => { -desc => 'id' }, rows => 1 }
    )->next;
}

# Queues a run that starts $days days back (1 to 20, as far as Libris serves)
# and tells the template how far back it went.
sub _enqueue_refetch {
    my ( $self, $days, $t, $template ) = @_;

    my ( $clean_days, $from ) = refetch_window( $days, time );
    $template->param( refetch_days => $clean_days );
    return $self->enqueue_run( t => $t, from => $from );
}

=head2 enqueue_run

Queues a background export unless one is already pending or running.
Returns C<{ job_id => $id }> for a new job or C<{ already_running => $id }>.
The check and the enqueue happen under a database lock so two simultaneous
clicks cannot both queue a run.

=cut

sub enqueue_run {
    my ( $self, %args ) = @_;
    my $t = $args{t} // translator();

    require Koha::Plugin::Com::OpenFifth::LibrisCatalogueImport::Job;

    my $lock = $self->_lock_name('enqueue');
    my ($got) = C4::Context->dbh->selectrow_array( 'SELECT GET_LOCK(?, 10)', undef, $lock );
    return { error => $t->('Could not take the enqueue lock, please try again.') } unless $got;

    my $result;
    try {
        if ( my $job = $self->active_job ) {
            $result = { already_running => $job->id };
        } else {
            my $job_id = Koha::Plugin::Com::OpenFifth::LibrisCatalogueImport::Job->new->enqueue( { from => $args{from} } );
            $result = { job_id => $job_id };
        }
    } catch {
        $self->{logger}->error("Could not enqueue Libris export: $_");
        $result = { error => $t->( 'Could not queue the import: {reason}', reason => "$_" ) };
    };
    C4::Context->dbh->do( 'SELECT RELEASE_LOCK(?)', undef, $lock );

    return $result;
}

# MySQL lock names are server-wide, so include the database name to keep
# several Koha instances on one server from blocking each other.
sub _lock_name {
    my ( $self, $what ) = @_;
    return substr( join( '.', 'libris_catalogue_import', C4::Context->config('database') // '', $what ), 0, 64 );
}

# CORE

=head2 run_export

Fetches everything changed in Libris since the last successful run, stages it
as an import batch (optionally committing it) and processes deletions.
Returns a hashref describing the run; never dies.

The "last successful run" marker only advances once staging has succeeded, so
a failed run is retried from the same point next time.

=cut

sub run_export {
    my ( $self, %args ) = @_;

    my $settings = $self->_settings;
    my $until    = iso8601_utc(time);
    my ( $from, $clamped ) = window_start( $args{from}, $self->retrieve_data('last_until'), time );

    my $run = {
        started_on  => $self->_now,
        from        => $from,
        until       => $until,
        outcome     => 'failure',
        num_records => 0,
        num_deleted => 0,
    };

    # Only one run at a time, whether started by the worker or by cron: two
    # overlapping runs would fetch and stage the same window twice. The lock
    # is held on this connection, so it is released if the process dies.
    my $lock = $self->_lock_name('run');
    my ($got) = C4::Context->dbh->selectrow_array( 'SELECT GET_LOCK(?, 0)', undef, $lock );
    unless ($got) {
        $run->{outcome}       = 'skipped';
        $run->{error_message} = 'Another Libris import run is already in progress.';
        $self->_log_run($run);
        return $run;
    }

    try {
        my ( $marc, $deleted_ids ) = $self->_fetch( $settings, $from, $until );

        if ( has_records( $marc, profile_format( $settings->{export_profile} ) ) ) {
            my $batch = $self->_stage( $settings, $marc, $until );
            $run->{batch_id}    = $batch->{batch_id};
            $run->{num_records} = $batch->{num_records};
        } else {
            $self->{logger}->info("Libris returned no changed records between $from and $until");
        }

        # Staging succeeded (or there was nothing to stage): from here the
        # window is consumed, even if individual deletions fail.
        $self->store_data( { last_until => $until } );
        $run->{outcome} = 'success';

        # Libris only serves the last 3 weeks, so after a longer gap the
        # missed changes can't be fetched. Say so rather than hide it.
        if ($clamped) {
            $run->{outcome}       = 'partial';
            $run->{error_message} = "The last successful run was more than 3 weeks ago, further back than Libris serves. Fetched from $from instead; changes before that were missed. Ask Libris customer service for a full dump to catch up.";
        }

        if (@$deleted_ids) {
            my $del = $self->_process_deletions( $settings, $deleted_ids );
            $run->{num_deleted} = $del->{deleted};
            if ( @{ $del->{errors} } ) {
                $run->{outcome}       = 'partial';
                $run->{error_message} = join( "\n", grep { length } $run->{error_message}, @{ $del->{errors} } );
            }
        }
    } catch {
        my $error = "$_";
        chomp $error;
        $self->{logger}->error("Libris export run failed: $error");
        $run->{error_message} = $error;
    };

    C4::Context->dbh->do( 'SELECT RELEASE_LOCK(?)', undef, $lock );

    $self->_log_run($run);
    return $run;
}

sub _fetch {
    my ( $self, $settings, $from, $until ) = @_;

    my $uri = build_uri(
        {
            base_url       => $settings->{base_url},
            from           => $from,
            until          => $until,
            deleted_mode   => $settings->{deleted_mode},
            virtual_delete => $settings->{virtual_delete},
        }
    );

    my $ua = LWP::UserAgent->new(
        timeout => 600,
        agent   => $settings->{user_agent},
    );

    $self->{logger}->info("Requesting Libris export: $uri");

    # Libris wants the export profile as the raw POST body, like
    # `curl --data-binary @profile`.
    my $response = $ua->post(
        $uri,
        'Content-Type' => 'application/x-www-form-urlencoded',
        Content        => $settings->{export_profile},
    );
    unless ( $response->is_success ) {
        my $detail = error_detail( $response->decoded_content );
        die join( "\n",
            "Libris export request failed: " . $response->status_line,
            "Window: from $from until $until",
            ( length $detail ? "Libris said: $detail" : () ),
        ) . "\n";
    }

    return split_payload( $response->content );
}

sub _stage {
    my ( $self, $settings, $marc, $until ) = @_;

    my $profile_id = $settings->{import_profile_id};
    my $profile    = Koha::ImportBatchProfiles->find($profile_id)
        or die "Import profile $profile_id not found\n";

    my $format      = profile_format( $settings->{export_profile} );
    my $record_type = 'biblio';
    my $display_name = 'libris-export-' . ( $until // '' ) . ( $format eq 'MARCXML' ? '.xml' : '.mrc' );
    my $encoding    = $profile->encoding;

    # The parsers take file paths
    my ( $fh, $path ) = tempfile( 'libris-XXXXXX', SUFFIX => $format eq 'MARCXML' ? '.xml' : '.mrc', TMPDIR => 1, UNLINK => 1 );
    binmode $fh;
    print {$fh} $marc;
    close $fh;

    my $batch_id;
    my $num_records = 0;

    Koha::Database->new->schema->txn_do(
        sub {
            my ( $errors, $records ) =
                $format eq 'MARCXML'
                ? RecordsFromMARCXMLFile( $path, $encoding )
                : RecordsFromISO2709File( $path, $record_type, $encoding );

            $self->{logger}->error("MARC parsing error: $_") for @{ $errors // [] };

            $num_records = $records ? scalar @$records : 0;
            unless ($num_records) {
                my $detail = error_detail( join( ' ', map { "$_" } grep { defined } @{ $errors // [] } ) );
                die "Libris returned data but no valid MARC records could be read from it"
                    . ( length $detail ? ": $detail" : '' ) . "\n";
            }

            my ( $id, $num_valid, $num_items, @import_errors ) = BatchStageMarcRecords(
                $record_type, $encoding, $records, $display_name,
                $profile->template_id, $profile->comments, '', $profile->parse_items, 0, 100,
                sub { }
            );
            die "Failed to create import batch\n" unless $id;
            $self->{logger}->error("Import error: $_") for @import_errors;

            Koha::ImportBatches->find($id)->set( { profile_id => $profile_id } )->store;

            $self->_set_matching( $id, $profile );
            $self->_preserve_fields( $id, $profile, $settings->{preserve_fields} );

            $batch_id = $id;
        }
    );

    $self->_commit_batch( $batch_id, $settings ) if $settings->{auto_commit};

    return { batch_id => $batch_id, num_records => $num_records };
}

sub _set_matching {
    my ( $self, $batch_id, $profile ) = @_;

    SetImportBatchOverlayAction( $batch_id, $profile->overlay_action // 'replace' );
    SetImportBatchNoMatchAction( $batch_id, $profile->nomatch_action // 'create_new' );
    SetImportBatchItemAction( $batch_id, $profile->item_action // 'always_add' );

    my $matcher_id = $profile->matcher_id or return 0;
    my $matcher    = C4::Matcher->fetch($matcher_id);
    unless ($matcher) {
        $self->{logger}->warn("Matcher $matcher_id not found, skipping matching");
        return 0;
    }
    SetImportBatchMatcher( $batch_id, $matcher_id );
    return BatchFindDuplicates( $batch_id, $matcher, 10, 100, sub { } );
}

# Keeps the locally maintained fields (942 and the like) of records that will
# overlay an existing Koha record. Koha's overlay rules can do this too, but
# they are site-wide and can't be limited to this plugin's batches, so the
# staged record is edited here instead: the cataloguer sees the result when
# reviewing, and the commit then overlays a record that already carries them.
sub _preserve_fields {
    my ( $self, $batch_id, $profile, $tags_text ) = @_;

    my ($tags) = parse_tags($tags_text);
    return 0 unless @$tags;
    return 0 unless ( $profile->overlay_action // 'replace' ) eq 'replace';

    my $dbh       = C4::Context->dbh;
    my $marc_type = C4::Context->preference('marcflavour');
    my $ids       = $dbh->selectcol_arrayref(
        q{SELECT import_record_id FROM import_records
          WHERE import_batch_id = ? AND record_type = 'biblio' AND overlay_status = 'auto_match'},
        undef, $batch_id
    );

    my $changed = 0;
    for my $import_record_id (@$ids) {
        my $biblionumber = C4::ImportBatch::GetBestRecordMatch($import_record_id) or next;
        my $biblio       = Koha::Biblios->find($biblionumber)    or next;
        my $existing     = try { $biblio->metadata->record } catch { undef } or next;

        my $incoming = Koha::Import::Records->find($import_record_id)->get_marc_record;
        preserve_fields( $incoming, $existing, $tags );

        # Same columns, same encoding as C4::ImportBatch::_create_import_record
        $dbh->do(
            'UPDATE import_records SET marc = ?, marcxml = ? WHERE import_record_id = ?',
            undef, $incoming->as_usmarc, $incoming->as_xml($marc_type), $import_record_id
        );
        $changed++;
    }

    $self->{logger}->info("Batch $batch_id: kept fields @$tags from the existing record for $changed matched record(s)") if $changed;
    return $changed;
}

sub _commit_batch {
    my ( $self, $batch_id, $settings ) = @_;

    my $overlay_framework = $settings->{overlay_framework};
    $overlay_framework = undef if defined $overlay_framework && ( $overlay_framework eq '_USE_ORIG_' || $overlay_framework eq '' );

    my ( $added, $updated, $items_added, $items_replaced, $items_errored, $ignored ) = BatchCommitRecords(
        {
            batch_id          => $batch_id,
            framework         => $settings->{framework} // '',
            overlay_framework => $overlay_framework,
        }
    );
    $self->{logger}->info("Batch $batch_id committed: $added added, $updated updated, $ignored ignored");
    return 1;
}

# Libris tells us deleted records by ID. We assume that ID is what ends up in
# the record's 001 (control number); records are looked up on that.
sub _process_deletions {
    my ( $self, $settings, $ids ) = @_;

    my $mode   = $settings->{deleted_mode};
    my $result = { deleted => 0, errors => [] };

    for my $id (@$ids) {
        my @biblionumbers = $self->_biblionumbers_for_control_number($id);

        unless (@biblionumbers) {
            $self->{logger}->info("Libris reports $id deleted; no matching record in Koha");
            next;
        }

        for my $biblionumber (@biblionumbers) {
            if ( $mode ne 'delete' ) {
                $self->{logger}->info("Libris reports $id deleted; Koha biblionumber $biblionumber (deleted_mode=$mode, not deleting)");
                next;
            }

            my $biblio = Koha::Biblios->find($biblionumber);
            if ( $biblio && $biblio->items->count ) {
                my $msg = "Not deleting biblionumber $biblionumber ($id): it still has items";
                $self->{logger}->warn($msg);
                push @{ $result->{errors} }, $msg;
                next;
            }

            my $error = DelBiblio($biblionumber);
            if ($error) {
                my $msg = "Could not delete biblionumber $biblionumber ($id): $error";
                $self->{logger}->warn($msg);
                push @{ $result->{errors} }, $msg;
            } else {
                $result->{deleted}++;
            }
        }
    }

    return $result;
}

sub _biblionumbers_for_control_number {
    my ( $self, $id ) = @_;

    my $rows = C4::Context->dbh->selectcol_arrayref(
        q{SELECT biblionumber FROM biblio_metadata
          WHERE format = 'marcxml' AND `schema` = ?
          AND ExtractValue(metadata, '//controlfield[@tag="001"]') = ?},
        undef, C4::Context->preference('marcflavour'), $id
    );
    return @{ $rows // [] };
}

# TRANSLATION

# The plugin's own catalogue (see I18N.pm), in the staff user's language. Only
# for output shown in the web interface: run-log messages and cron/job output
# stay English.
sub _translator {
    my ($self) = @_;
    return translator( C4::Languages::getlanguage( $self->{cgi} ) );
}

# Strings used by the JavaScript on the configuration page. They reach the
# page as a JSON dictionary because JS can't call the translator itself.
sub _js_strings {
    return (
        N__('Selected profile: {name}'),
        N__('Comments'),
        N__('Record type'),
        N__('Character encoding'),
        N__('Format'),
        N__('Parse items'),
        N__('Yes'),
        N__('No'),
        N__('Record matching rule'),
        N__('None'),
        N__('Action if matching record found'),
        N__('Action if no match is found'),
        N__('How to process items'),
        N__('MARC modification template'),
        N__('{name} ({count} actions)'),
        N__('No actions'),
        N__('Match threshold: {threshold}'),
        N__('Match points'),
        N__('Search {index} using {source} (score {score})'),
        N__('Required checks'),
        N__('Incoming {source} must equal existing {target}'),
    );
}

# SETTINGS

sub _setting_keys {
    return qw(
        base_url export_profile deleted_mode virtual_delete user_agent
        import_profile_id auto_commit framework overlay_framework preserve_fields
    );
}

sub _settings {
    my ($self) = @_;

    my %settings = map { $_ => $self->retrieve_data($_) } _setting_keys();

    $settings{base_url}       ||= default_url();
    $settings{export_profile} ||= default_profile();
    $settings{deleted_mode}   ||= 'log';
    $settings{virtual_delete} //= 0;
    $settings{preserve_fields} //= '';
    $settings{auto_commit}    //= 0;
    $settings{user_agent}     ||= 'Koha Libris Catalogue Import (set a contact address in the plugin configuration)';

    return \%settings;
}

sub _settings_from_cgi {
    my ($self) = @_;
    my $cgi = $self->{cgi};

    my %settings = map { $_ => scalar $cgi->param($_) } _setting_keys();
    $settings{virtual_delete} = $cgi->param('virtual_delete') ? 1 : 0;
    $settings{auto_commit}    = $cgi->param('auto_commit')    ? 1 : 0;
    $settings{export_profile} =~ s/\r\n/\n/g if defined $settings{export_profile};

    return \%settings;
}

sub _validate_settings {
    my ( $self, $settings, $t ) = @_;
    $t //= translator();

    return { error => $t->('An import profile is required: it supplies the record matching, overlay and MARC modification rules.') }
        unless $settings->{import_profile_id} && Koha::ImportBatchProfiles->find( $settings->{import_profile_id} );

    my ( undef, $bad_tags ) = parse_tags( $settings->{preserve_fields} );
    return { error => $t->( 'These are not valid MARC tags to keep: {tags}. Use three digits, such as 942.', { tags => join( ', ', @$bad_tags ) } ) }
        if @$bad_tags;

    return { error => $t->('Unknown deleted-records mode.') }
        unless $settings->{deleted_mode} && grep { $_ eq $settings->{deleted_mode} } qw(ignore log delete);

    return { error => $t->('The export profile must not be empty.') }
        unless ( $settings->{export_profile} // '' ) =~ /\S/;

    return { error => $t->('The export profile still has locations=CHANGEME: set your Libris sigel(s).') }
        if $settings->{export_profile} =~ /^\s*locations\s*=\s*CHANGEME\s*$/mi;

    return { error => $t->('The API base URL must be an https:// address.') }
        unless ( $settings->{base_url} // '' ) =~ m{^https://};

    return { settings => $settings };
}

sub _is_configured {
    my ($self) = @_;
    my $s = $self->_settings;
    return $s->{import_profile_id};
}

# LOGGING

sub _log_table_name {
    my ($self) = @_;
    $self->{log_table} //= $self->get_qualified_table_name('log');
    return $self->{log_table};
}

sub _now {
    my @t = localtime;
    return sprintf( '%04d-%02d-%02d %02d:%02d:%02d', $t[5] + 1900, $t[4] + 1, $t[3], $t[2], $t[1], $t[0] );
}

sub _log_run {
    my ( $self, $run ) = @_;

    my $table = $self->_log_table_name;
    C4::Context->dbh->do(
        "INSERT INTO $table (started_on, from_ts, until_ts, outcome, batch_id, num_records, num_deleted, error_message) VALUES (?,?,?,?,?,?,?,?)",
        undef,
        $run->{started_on}, $run->{from} // '', $run->{until}, $run->{outcome},
        $run->{batch_id}, $run->{num_records}, $run->{num_deleted}, $run->{error_message}
    );
    return 1;
}

1;
