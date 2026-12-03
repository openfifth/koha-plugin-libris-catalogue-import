use Modern::Perl;

use Test::More tests => 11;

use MARC::Field;
use MARC::Record;

use Koha::Plugin::Com::OpenFifth::LibrisCatalogueImport::Preserve qw( parse_tags preserve_fields );

# Pure tests: no Koha, no database (but MARC::Record, so run inside KTD).

is_deeply( [ parse_tags('942, 590 852') ], [ [qw( 942 590 852 )], [] ], 'commas and spaces separate tags' );
is_deeply( [ parse_tags("942\n590;942") ], [ [qw( 942 590 )], [] ], 'newlines and semicolons separate, duplicates dropped' );
is_deeply( [ parse_tags('') ],    [ [], [] ], 'empty is no tags' );
is_deeply( [ parse_tags(undef) ], [ [], [] ], 'undef is no tags' );
is_deeply( [ parse_tags('942 9x2 12 000 1234') ], [ ['942'], [qw( 9x2 12 000 1234 )] ], 'bad tags are reported, not guessed at' );

my $new = sub {
    my $r = MARC::Record->new;
    $r->append_fields(@_);
    return $r;
};

my $existing = $new->(
    MARC::Field->new( '245', ' ', ' ', a => 'Old title' ),
    MARC::Field->new( '590', ' ', ' ', a => 'Local note 1' ),
    MARC::Field->new( '590', ' ', ' ', a => 'Local note 2' ),
    MARC::Field->new( '942', ' ', ' ', c => 'BOK' ),
);
my $incoming = $new->(
    MARC::Field->new( '245', ' ', ' ', a => 'New title' ),
    MARC::Field->new( '590', ' ', ' ', a => 'Libris note' ),
    MARC::Field->new( '650', ' ', ' ', a => 'Subject' ),
);

is( preserve_fields( $incoming, $existing, [qw( 942 590 )] ), 3, 'reports the fields copied' );
is_deeply( [ map { $_->subfield('a') } $incoming->field('590') ], [ 'Local note 1', 'Local note 2' ], 'incoming 590 replaced by the existing ones' );
is( $incoming->subfield( '942', 'c' ), 'BOK', 'field missing from the incoming record is added' );
is( $incoming->subfield( '245', 'a' ), 'New title', 'other fields come from the incoming record' );
is( $incoming->subfield( '650', 'a' ), 'Subject', 'untouched fields stay' );

my $incoming2 = $new->( MARC::Field->new( '942', ' ', ' ', c => 'LIBRIS' ) );
preserve_fields( $incoming2, $new->(), ['942'] );
is( scalar $incoming2->field('942'), undef, 'an incoming field is dropped even when the existing record has none' );
