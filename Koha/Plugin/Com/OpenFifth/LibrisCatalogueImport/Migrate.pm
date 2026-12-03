package Koha::Plugin::Com::OpenFifth::LibrisCatalogueImport::Migrate;

# Pure helpers for moving from the old ftp2koha script: they turn its parsed
# YAML configuration into what the plugin and Koha need instead (plugin
# settings, MARC modification template actions, advice on the matching rule)
# and say what can't be carried over. Nothing here touches Koha, so it can be
# unit tested without a database.

use Modern::Perl;

use Exporter qw( import );

use Koha::Plugin::Com::OpenFifth::LibrisCatalogueImport::I18N qw( translator );

our @EXPORT_OK = qw( analyse );

# ftp2koha options the plugin makes unnecessary: it fetches from the Libris
# API itself, so there is no FTP download or local file to manage.
my @NOT_NEEDED = qw( ftp_host ftp_debug ftp_user ftp_pass ftp_path ftp_file marc_format subtract_hours local_dir cleanup );

# Options that are understood (handled, or deliberately reported) elsewhere
my @KNOWN = (
    @NOT_NEEDED,
    qw(
        fallback_to_001_matching match_on_isbn skip_records delete_fields
        delete_fields_on_content preserve_fields filter_on_852b add_fields
        item_values_from_record update_item_values_from_record frameworkcode
        special_items callnumber_field callnumber_subfield skip_items
    ),
    qw( 952a 952b 952c 952y 9527 9528 952o ),
);

=head2 analyse

    my $result = analyse( $config, $t );

C<$config> is ftp2koha's YAML configuration as a hashref and C<$t> a translator
(see I18N.pm). Returns:

    {
        settings    => { framework => ..., preserve_fields => ... },   # plugin settings found
        actions     => [ { action => 'delete_field', from_field => ... }, ... ],
        matching    => [ 'text', ... ],     # advice for the record matching rule
        notes       => [ 'text', ... ],
        unsupported => [ { option => ..., reason => ... }, ... ],
        not_needed  => [ 'ftp_host', ... ],
        unknown     => [ 'option', ... ],
    }

Each action has the keys C<AddModificationTemplateAction> takes.

=cut

sub analyse {
    my ( $config, $t ) = @_;
    $t //= translator();
    $config = {} unless ref $config eq 'HASH';

    my %result = (
        settings    => {},
        actions     => [],
        matching    => [],
        notes       => [],
        unsupported => [],
        not_needed  => [ grep { exists $config->{$_} } @NOT_NEEDED ],
        unknown     => [],
    );
    my $unsupported = sub {
        my ( $option, $reason ) = @_;
        push @{ $result{unsupported} }, { option => $option, reason => $reason };
    };
    my $action = sub { push @{ $result{actions} }, { field_number => 0, from_subfield => '', %{ $_[0] } } };

    # Plugin settings
    $result{settings}{framework} = $config->{frameworkcode}
        if defined $config->{frameworkcode} && length $config->{frameworkcode};

    if ( ref $config->{preserve_fields} eq 'ARRAY' ) {
        my @tags;
        for my $raw ( @{ $config->{preserve_fields} } ) {
            my $tag = _tag($raw);
            if ( defined $tag ) { push @tags, $tag } else { $unsupported->( 'preserve_fields', $t->( 'Skipped an entry that is not a MARC tag: {value}', { value => $raw // '' } ) ) }
        }
        $result{settings}{preserve_fields} = join( ', ', @tags ) if @tags;
    }

    # Template actions
    for my $entry ( _list( $config->{delete_fields} ) ) {
        my $tag = ref $entry eq 'HASH' ? _tag( $entry->{field} ) : undef;
        unless ( defined $tag ) { $unsupported->( 'delete_fields', $t->('Skipped an unreadable entry.') ); next }
        $action->(
            {
                action        => 'delete_field',
                from_field    => $tag,
                from_subfield => defined $entry->{subfield} ? $entry->{subfield} : '',
                description   => "ftp2koha delete_fields: $tag",
            }
        );
    }

    for my $entry ( _list( $config->{delete_fields_on_content} ) ) {
        my $tag = ref $entry eq 'HASH' ? _tag( $entry->{field} ) : undef;
        unless ( defined $tag && length( $entry->{subfield} // '' ) && defined $entry->{contains} ) {
            $unsupported->( 'delete_fields_on_content', $t->('Skipped an unreadable entry.') );
            next;
        }

        # ftp2koha deletes the whole field when the subfield matches the
        # whole value, ignoring case, so the condition is a case-blind,
        # anchored regular expression
        $action->(
            {
                action                 => 'delete_field',
                from_field             => $tag,
                conditional            => 'if',
                conditional_field      => $tag,
                conditional_subfield   => $entry->{subfield},
                conditional_comparison => 'equals',
                conditional_value      => "(?i)^$entry->{contains}\$",
                conditional_regex      => 1,
                description            => "ftp2koha delete_fields_on_content: $tag\$$entry->{subfield}",
            }
        );
    }

    if ( ref $config->{filter_on_852b} eq 'HASH' && %{ $config->{filter_on_852b} } ) {
        my $keep = join '|', map { _regex_escape($_) } sort keys %{ $config->{filter_on_852b} };
        $action->(
            {
                action                 => 'delete_field',
                from_field             => '852',
                conditional            => 'if',
                conditional_field      => '852',
                conditional_subfield   => 'b',
                conditional_comparison => 'not_equals',
                conditional_value      => "^(?:$keep)\$",
                conditional_regex      => 1,
                description            => 'ftp2koha filter_on_852b',
            }
        );
    }

    for my $entry ( _list( $config->{add_fields} ) ) {
        my $tag = ref $entry eq 'HASH' ? _tag( $entry->{field} ) : undef;
        my $subfields = ref $entry eq 'HASH' && ref $entry->{subfields} eq 'HASH' ? $entry->{subfields} : {};
        unless ( defined $tag && %$subfields ) { $unsupported->( 'add_fields', $t->('Skipped an unreadable entry.') ); next }

        if ( $tag < 10 || keys %$subfields > 1 ) {
            $unsupported->( 'add_fields', $t->( 'The field {field} can\'t be added by a template action, which adds one subfield at a time to a data field. Add it by hand.', { field => $tag } ) );
            next;
        }

        my ( $code, $value ) = %$subfields;
        $action->(
            {
                action                 => 'add_field',
                from_field             => $tag,
                from_subfield          => $code,
                field_value            => $value,
                conditional            => 'if',
                conditional_field      => $tag,
                conditional_comparison => 'not_exists',
                description            => "ftp2koha add_fields: $tag\$$code",
            }
        );
    }

    # Advice on the record matching rule
    push @{ $result{matching} },
        $config->{fallback_to_001_matching}
        ? $t->('Match on field 001 only, with no check on 003 (you allowed ftp2koha to fall back to 001).')
        : $t->('Match on field 001, with a required check that 003 is the same in both records.');
    push @{ $result{matching} },
        $t->('Add a match point on ISBN (020$a, with the ISBN normalisation), and set the threshold so that either match point is enough. ftp2koha required all ISBNs on both sides to match; Koha matches on any.')
        if $config->{match_on_isbn};

    # Things a template and profile can't do
    $unsupported->( 'skip_records', $t->('Skipping records by content isn\'t possible: a MARC modification template can\'t drop a record.') )
        if _present( $config->{skip_records} );
    $unsupported->( 'update_item_values_from_record', $t->('Updating existing items when a record changes isn\'t possible: a template only changes the incoming record.') )
        if $config->{update_item_values_from_record};
    $unsupported->( 'skip_items', $t->('Item creation (default and special item values, item_values_from_record and the call number) isn\'t converted yet. Set the profile\'s item action and the 952 actions by hand.') )
        if defined $config->{skip_items} && $config->{skip_items} == 0;

    push @{ $result{notes} }, $t->('The template runs when records are staged, before matching, so its actions apply to new and updated records alike; ftp2koha applied some of them to only one of the two.')
        if @{ $result{actions} };

    my %known = map { $_ => 1 } @KNOWN;
    $result{unknown} = [ sort grep { !$known{$_} } keys %$config ];

    return \%result;
}

# A MARC tag as three digits (YAML may have turned 010 into a number), or undef
sub _tag {
    my ($value) = @_;
    return undef unless defined $value && $value =~ /^\d{1,3}$/;
    return sprintf '%03d', $value;
}

sub _list { return ref $_[0] eq 'ARRAY' ? @{ $_[0] } : () }

sub _present {
    my ($value) = @_;
    return ref $value eq 'ARRAY' ? scalar @$value : ref $value eq 'HASH' ? scalar keys %$value : defined $value && length $value;
}

sub _regex_escape {
    my ($value) = @_;
    $value =~ s/([\\^\$.|?*+()\[\]{}])/\\$1/g;
    return $value;
}

1;
