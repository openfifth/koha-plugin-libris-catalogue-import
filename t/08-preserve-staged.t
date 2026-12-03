use Modern::Perl;
use utf8;

use Test::More tests => 5;

use C4::Biblio qw( AddBiblio );
use C4::ImportBatch qw( BatchStageMarcRecords SetImportRecordMatches SetImportRecordOverlayStatus );
use C4::Context;
use Koha::Database;
use Koha::Import::Records;
use MARC::Field;
use MARC::Record;

use t::lib::TestBuilder;

use Koha::Plugin::Com::OpenFifth::LibrisCatalogueImport;

my $schema  = Koha::Database->new->schema;
my $builder = t::lib::TestBuilder->new;
my $plugin  = Koha::Plugin::Com::OpenFifth::LibrisCatalogueImport->new( { enable_plugins => 1 } );

$schema->storage->txn_begin;

my $record = sub {
    my ( $title, @extra ) = @_;
    my $r = MARC::Record->new;
    $r->leader('00000nam a22000007a 4500');
    $r->append_fields( MARC::Field->new( '245', ' ', ' ', a => $title ), @extra );
    return $r;
};

# An existing Koha record with locally maintained fields
my ($biblionumber) = AddBiblio(
    $record->(
        'Existing',
        MARC::Field->new( '590', ' ', ' ', a => 'Lokal anteckning åäö' ),
        MARC::Field->new( '942', ' ', ' ', c => 'BOK' ),
    ),
    ''
);

# Stage an incoming record that Koha has matched to it
my $stage = sub {
    my ( $overlay_status, $match ) = @_;
    my ($batch_id) = BatchStageMarcRecords(
        'biblio', 'UTF-8',
        [ $record->( 'Incoming', MARC::Field->new( '590', ' ', ' ', a => 'Libris note' ), MARC::Field->new( '650', ' ', ' ', a => 'Subject' ) ) ],
        'test', undef, '', '', 0, 0
    );
    my ($id) = @{ C4::Context->dbh->selectcol_arrayref( 'SELECT import_record_id FROM import_records WHERE import_batch_id = ?', undef, $batch_id ) };
    SetImportRecordMatches( $id, { record_id => $biblionumber, score => 1000 } ) if $match;
    SetImportRecordOverlayStatus( $id, $overlay_status );
    return ( $batch_id, $id );
};

my $profile = sub { $builder->build_object( { class => 'Koha::ImportBatchProfiles', value => { overlay_action => shift } } ) };

my $staged = sub { Koha::Import::Records->find(shift)->get_marc_record };

subtest 'matched record keeps the existing fields' => sub {
    plan tests => 7;
    my ( $batch, $id ) = $stage->( 'auto_match', 1 );

    is( $plugin->_preserve_fields( $batch, $profile->('replace'), '942, 590' ), 1, 'one record changed' );

    my $r = $staged->($id);
    is( $r->subfield( '942', 'c' ), 'BOK', '942 added from the existing record' );
    is( $r->subfield( '590', 'a' ), 'Lokal anteckning åäö', '590 replaced by the existing one, characters intact' );
    is( scalar @{ [ $r->field('590') ] }, 1, 'the incoming 590 is gone' );
    is( $r->subfield( '245', 'a' ), 'Incoming', 'the title is still the incoming one' );
    is( $r->subfield( '650', 'a' ), 'Subject', 'fields not listed are untouched' );

    # Commit reads the binary column, so it must agree with what review shows
    my ($usmarc) = C4::Context->dbh->selectrow_array( 'SELECT marc FROM import_records WHERE import_record_id = ?', undef, $id );
    is( MARC::Record->new_from_usmarc($usmarc)->subfield( '942', 'c' ), 'BOK', 'the stored MARC agrees' );
};

subtest 'nothing configured, nothing changed' => sub {
    plan tests => 2;
    my ( $batch, $id ) = $stage->( 'auto_match', 1 );
    is( $plugin->_preserve_fields( $batch, $profile->('replace'), '' ), 0, 'no tags, no change' );
    is( $staged->($id)->subfield( '590', 'a' ), 'Libris note', 'record untouched' );
};

subtest 'only when overlaying' => sub {
    plan tests => 2;
    my ( $batch, $id ) = $stage->( 'auto_match', 1 );
    is( $plugin->_preserve_fields( $batch, $profile->('ignore'), '942 590' ), 0, 'ignore action: no change' );
    is( $staged->($id)->subfield( '590', 'a' ), 'Libris note', 'record untouched' );
};

subtest 'unmatched record is left alone' => sub {
    plan tests => 2;
    my ( $batch, $id ) = $stage->( 'no_match', 0 );
    is( $plugin->_preserve_fields( $batch, $profile->('replace'), '942 590' ), 0, 'no match: no change' );
    is( $staged->($id)->subfield( '590', 'a' ), 'Libris note', 'record untouched' );
};

subtest 'a match that has since gone is skipped' => sub {
    plan tests => 2;
    my ( $batch, $id ) = $stage->( 'auto_match', 1 );
    C4::Context->dbh->do( 'UPDATE import_record_matches SET candidate_match_id = ? WHERE import_record_id = ?', undef, 999999999, $id );
    is( $plugin->_preserve_fields( $batch, $profile->('replace'), '942 590' ), 0, 'nothing to copy from' );
    is( $staged->($id)->subfield( '590', 'a' ), 'Libris note', 'record untouched' );
};

$schema->storage->txn_rollback;
