package Koha::Plugin::Com::OpenFifth::LibrisCatalogueImport::Export;

# Pure helpers for talking to the Libris MARC21 export API
# (https://libris.kb.se/api/marc_export/). Nothing here touches Koha, so it
# can be unit tested without a database.

use Modern::Perl;

use URI;

use Exporter qw( import );
our @EXPORT_OK = qw( profile_format build_uri split_payload parse_deleted_ids iso8601_utc default_url default_profile normalise_timestamp clamp_from window_start refetch_window error_detail has_records );

our $DEFAULT_URL = 'https://libris.kb.se/api/marc_export/';

# Libris rejects requests reaching back more than 21 days (it is for
# incremental updates, not full dumps). Stay a day inside that limit.
our $MAX_WINDOW_DAYS = 20;

our %DELETED_MODES = (
    ignore => 'ignore',     # drop deleted records
    log    => 'append',     # export IDs of deleted records, only log them
    delete => 'append',     # export IDs of deleted records, delete in Koha
);

our $DEFAULT_PROFILE = <<'PROFILE';
name=Koha
format=MARCXML
characterencoding=UTF-8
composestrategy=compose
locations=CHANGEME
bibcreate=on
bibupdate=on
authcreate=off
authupdate=off
holdcreate=off
holdupdate=off
holddelete=off
PROFILE

sub default_url     { return $DEFAULT_URL }
sub default_profile { return $DEFAULT_PROFILE }

=head2 profile_format

    my $format = profile_format($profile_text);

Returns C<ISO2709> or C<MARCXML>, taken from the C<format=> line of an export
profile. Defaults to C<MARCXML> when the profile does not say.

=cut

sub profile_format {
    my ($profile) = @_;
    return 'MARCXML' unless defined $profile;
    if ( $profile =~ /^\s*format\s*=\s*(ISO2709|MARCXML)\s*$/mi ) {
        return uc $1;
    }
    return 'MARCXML';
}

=head2 build_uri

    my $uri = build_uri( { base_url => ..., from => ..., until => ...,
                           deleted_mode => 'log', virtual_delete => 1 } );

Builds the export request URL. C<from> and C<until> must already be ISO-8601
strings (we always send UTC with a trailing C<Z>).

=cut

sub build_uri {
    my ($args) = @_;

    my $deleted = $DELETED_MODES{ $args->{deleted_mode} // 'ignore' }
        // die "Unknown deleted mode '$args->{deleted_mode}'";

    my $uri = URI->new( $args->{base_url} || $DEFAULT_URL );
    $uri->query_form(
        from          => normalise_timestamp( $args->{from} ),
        until         => normalise_timestamp( $args->{until} ),
        deleted       => $deleted,
        virtualDelete => $args->{virtual_delete} ? 'true' : 'false',
    );

    # Libris answers 400 if the colons in the timestamps are percent-encoded
    # (from=2026-10-17T00%3A00%3A00Z), which query_form always does. Colons
    # are legal in a query string, so send them literally.
    ( my $query = $uri->query ) =~ s/%3A/:/gi;
    $uri->query($query);

    return $uri;
}

=head2 normalise_timestamp

    my $ts = normalise_timestamp('2026-11-04');   # 2026-11-04T00:00:00Z

Libris rejects a bare date with a 400, so a C<YYYY-MM-DD> value is expanded to
midnight UTC. Anything else is returned unchanged.

=cut

sub normalise_timestamp {
    my ($value) = @_;
    return $value unless defined $value;
    return "${value}T00:00:00Z" if $value =~ /^\d{4}-\d{2}-\d{2}$/;
    return $value;
}

=head2 error_detail

    my $text = error_detail( $response_body );

Turns an error response body into a short single-line message: the HTML
C<< <title> >> if there is one (Libris puts its explanation there), otherwise
the body with tags stripped. Truncated to 500 characters; empty string when
there is nothing useful.

=cut

sub error_detail {
    my ($body) = @_;
    return '' unless defined $body && $body =~ /\S/;

    my $text = $body;
    if ( $body =~ m{<title>(.*?)</title>}is ) {
        $text = $1;
    } else {
        $text =~ s/<[^>]*>/ /g;
    }
    my %entity = ( quot => '"', amp => '&', lt => '<', gt => '>', apos => "'" );
    $text =~ s/&(quot|amp|lt|gt|apos);/$entity{$1}/g;
    $text =~ s/\s+/ /g;
    $text =~ s/^ | $//g;
    $text = substr( $text, 0, 497 ) . '...' if length $text > 500;
    return $text;
}

=head2 has_records

    if ( has_records( $marc, $format ) ) { ... }

True when the MARC part of an export actually contains records. When nothing
has changed Libris does not send an empty body: for MARCXML it sends an empty
C<< <collection> >> element, which is not blank text but holds no records.

=cut

sub has_records {
    my ( $marc, $format ) = @_;
    return 0 unless defined $marc && $marc =~ /\S/;
    return 1 if ( $format // '' ) eq 'ISO2709';
    return $marc =~ m{<(?:\w+:)?record[\s>/]} ? 1 : 0;
}

=head2 split_payload

    my ( $marc, $deleted_ids ) = split_payload( $body, $deleted_mode );

With C<deleted=append> Libris sends the MARC data, a NUL byte, then a CSV of the
IDs of deleted records. Returns the MARC part and an arrayref of IDs (empty
when there is no CSV part).

=cut

sub split_payload {
    my ($body) = @_;
    $body //= '';

    my ( $marc, $csv ) = split /\0/, $body, 2;
    $marc //= '';

    return ( $marc, parse_deleted_ids($csv) );
}

=head2 parse_deleted_ids

Takes the first comma-separated column of each non-empty CSV line.

=cut

sub parse_deleted_ids {
    my ($csv) = @_;
    return [] unless defined $csv && $csv =~ /\S/;

    my @ids;
    for my $line ( split /\r?\n/, $csv ) {
        next unless $line =~ /\S/;
        my ($id) = split /,/, $line;
        $id =~ s/^\s+|\s+$//g;
        $id =~ s/^"(.*)"$/$1/;
        push @ids, $id if length $id;
    }
    return \@ids;
}

=head2 iso8601_utc

    my $string = iso8601_utc($epoch);

=cut

=head2 clamp_from

    my ( $from, $clamped ) = clamp_from( $from, $now_epoch );

Returns the start of the export window. With no C<$from> (the first run) it is
C<$MAX_WINDOW_DAYS> before now, the furthest back Libris allows. A C<$from>
older than that is moved forward to it and C<$clamped> is true, because
changes in the skipped gap cannot be fetched through this API.

=cut

sub clamp_from {
    my ( $from, $now ) = @_;

    my $earliest = iso8601_utc( $now - $MAX_WINDOW_DAYS * 86400 );
    return ( $earliest, 0 ) unless $from;

    $from = normalise_timestamp($from);
    return ( $earliest, 1 ) if $from lt $earliest;
    return ( $from, 0 );
}

=head2 window_start

    my ( $from, $clamped ) = window_start( $requested, $stored, $now_epoch );

Like C<clamp_from>, but for a run that may have an explicit C<$requested>
start (a backdated re-fetch) as well as the C<$stored> end of the last
successful run. The earlier of the two wins, so a re-fetch of the last few
days never leaves a gap between the last successful run and now once the
stored marker moves forward. With neither, or with a request older than
C<$MAX_WINDOW_DAYS>, it behaves as C<clamp_from> does.

=cut

sub window_start {
    my ( $requested, $stored, $now ) = @_;

    return clamp_from( $stored, $now ) unless $requested;

    # An explicit request is only ever trimmed to what Libris serves, never
    # reported as a gap: a 20 day re-fetch queued a moment ago is already a
    # few seconds older than the limit by the time the worker runs it.
    my ($start) = clamp_from( $requested, $now );
    return ( $start, 0 ) unless $stored;

    my $marker = normalise_timestamp($stored);
    return ( $start, 0 ) if $start le $marker;    # the re-fetch reaches back past the marker
    return clamp_from( $marker, $now );           # otherwise start at the marker: no gap
}

=head2 refetch_window

    my ( $days, $from ) = refetch_window( $days, $now_epoch );

Turns a "re-fetch the last N days" request into a whole number of days between
1 and C<$MAX_WINDOW_DAYS> (anything else means the maximum) and the ISO 8601
start of that window.

=cut

sub refetch_window {
    my ( $days, $now ) = @_;

    $days = $MAX_WINDOW_DAYS unless defined $days && $days =~ /^\s*\d+\s*$/ && $days >= 1;
    $days = int($days);
    $days = $MAX_WINDOW_DAYS if $days > $MAX_WINDOW_DAYS;
    return ( $days, iso8601_utc( $now - $days * 86400 ) );
}

sub iso8601_utc {
    my ($epoch) = @_;
    my @t = gmtime($epoch);
    return sprintf( '%04d-%02d-%02dT%02d:%02d:%02dZ', $t[5] + 1900, $t[4] + 1, $t[3], $t[2], $t[1], $t[0] );
}

1;
