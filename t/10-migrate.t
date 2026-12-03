use Modern::Perl;

use Test::More tests => 22;

use Koha::Plugin::Com::OpenFifth::LibrisCatalogueImport::Migrate qw( analyse );

# Pure tests: no Koha, no database.

my $config = {
    ftp_host                 => 'ftp.example.com',
    local_dir                => '/tmp/',
    cleanup                  => 1,
    frameworkcode            => 'BKS',
    fallback_to_001_matching => 0,
    match_on_isbn            => 1,
    delete_fields            => [ { field => '010' }, { field => 15 }, { field => '650', subfield => '2' } ],
    delete_fields_on_content => [ { field => 650, subfield => 2, contains => 'qlit' } ],
    preserve_fields          => [ 942, '590', 'x1' ],
    filter_on_852b           => { A => 1, 'X.Y' => 1 },
    add_fields               => [ { field => 942, subfields => { c => 'BOK' } } ],
    something_new            => 1,
};

my $r = analyse($config);

is( $r->{settings}{framework}, 'BKS', 'framework carried over' );
is( $r->{settings}{preserve_fields}, '942, 590', 'preserved tags carried over, the bad one dropped' );
is_deeply( [ map { $_->{option} } grep { $_->{option} eq 'preserve_fields' } @{ $r->{unsupported} } ], ['preserve_fields'], 'the bad preserved tag is reported' );
is_deeply( $r->{not_needed}, [qw( ftp_host local_dir cleanup )], 'FTP options are not needed' );
is_deeply( $r->{unknown},    ['something_new'],                    'unrecognised options are listed' );

my @a = @{ $r->{actions} };
is( scalar @a, 6, 'one action per delete_fields entry, content rule, 852b filter and add_fields entry' );

is_deeply( [ @{ $a[0] }{qw( action field_number from_field from_subfield conditional )} ], [ 'delete_field', 0, '010', '', undef ], 'delete a whole field, all occurrences' );
is( $a[1]{from_field}, '015', 'a tag YAML read as a number is padded' );
is( $a[2]{from_subfield}, '2', 'delete one subfield' );

is_deeply(
    [ @{ $a[3] }{qw( action from_field from_subfield conditional conditional_field conditional_subfield conditional_comparison conditional_value conditional_regex )} ],
    [ 'delete_field', '650', '', 'if', '650', '2', 'equals', '(?i)^qlit$', 1 ],
    'delete on content: the whole field, when the subfield matches case-blind'
);

is_deeply(
    [ @{ $a[4] }{qw( from_field conditional conditional_field conditional_subfield conditional_comparison conditional_value )} ],
    [ '852', 'if', '852', 'b', 'not_equals', '^(?:A|X\.Y)$' ],
    '852$b filter deletes the fields whose b is not listed, values escaped'
);

is_deeply(
    [ @{ $a[5] }{qw( action from_field from_subfield field_value conditional conditional_field conditional_comparison )} ],
    [ 'add_field', '942', 'c', 'BOK', 'if', '942', 'not_exists' ],
    'add_fields adds the field only if it is missing'
);

like( $r->{matching}[0], qr/001.*003/, 'matching advice: 001 with a 003 check' );
like( $r->{matching}[1], qr/ISBN/,     'matching advice: ISBN' );
ok( scalar @{ $r->{notes} }, 'a note about the template timing' );

# Things that can't be carried over
my $hard = analyse(
    {
        fallback_to_001_matching       => 1,
        skip_records                   => [ { field => 245, subfield => 'h', contains => 'x' } ],
        update_item_values_from_record => 1,
        skip_items                     => 0,
        add_fields                     => [ { field => 942, subfields => { c => 'BOK', d => 'x' } }, { field => '003', subfields => { a => 'x' } } ],
    }
);
is_deeply( [ sort map { $_->{option} } @{ $hard->{unsupported} } ], [qw( add_fields add_fields skip_items skip_records update_item_values_from_record )], 'what can\'t migrate is reported' );
is( scalar @{ $hard->{actions} }, 0, 'and produces no actions' );
unlike( $hard->{matching}[0], qr/003 is the same/, 'fallback to 001 drops the 003 check' );
is( scalar @{ $hard->{notes} }, 0, 'no timing note without actions' );

# Items are only mentioned when ftp2koha was creating them
is_deeply( analyse( { skip_items => 1, '952a' => 'X', special_items => [] } )->{unsupported}, [], 'item settings are ignored when skip_items is on' );

my $empty = analyse(undef);
is_deeply( $empty->{actions}, [], 'no config, no actions' );
is_deeply( $empty->{settings}, {}, 'no config, no settings' );
