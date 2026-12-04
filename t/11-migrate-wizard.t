use Modern::Perl;

use Test::More tests => 3;

# Not every supported Koha has Koha::MarcModificationTemplates: use the C4 functions
sub template_named { my ($name) = @_; my ($found) = grep { $_->{name} eq $name } GetModificationTemplates(); return $found }

use C4::MarcModificationTemplates qw( GetModificationTemplates GetModificationTemplateActions ModifyRecordWithTemplate );
use Koha::Database;
use MARC::Field;
use MARC::Record;
use YAML::XS ();

use t::lib::TestBuilder;

use Koha::Plugin::Com::OpenFifth::LibrisCatalogueImport;
use Koha::Plugin::Com::OpenFifth::LibrisCatalogueImport::I18N qw( translator );
use Koha::Plugin::Com::OpenFifth::LibrisCatalogueImport::Migrate qw( analyse );

my $schema  = Koha::Database->new->schema;
my $builder = t::lib::TestBuilder->new;
my $plugin  = Koha::Plugin::Com::OpenFifth::LibrisCatalogueImport->new( { enable_plugins => 1 } );
my $t       = translator();

my $yaml = <<'YAML';
---
frameworkcode: ""
delete_fields:
  - field: 010
delete_fields_on_content:
  - field: 650
    subfield: 2
    contains: qlit
filter_on_852b:
  A: 1
add_fields:
  - field: 942
    subfields:
      c: BOK
YAML
my $analysis = analyse( YAML::XS::Load($yaml), $t );

$schema->storage->txn_begin;

subtest 'creating the template' => sub {
    plan tests => 7;

    my $result = $plugin->_create_migrated_template( 'Test migration', $analysis->{actions}, $t );
    ok( !$result->{error}, 'created' ) or diag $result->{error};
    like( $result->{message}, qr/Test migration.*4/, 'says what was created' );

    my $template = template_named('Test migration');
    is( scalar( () = GetModificationTemplateActions( $template->{template_id} ) ), 4, 'all the actions are in the template' );

    like( $plugin->_create_migrated_template( 'Test migration', $analysis->{actions}, $t )->{error}, qr/already exists/, 'an existing name is refused' );
    like( $plugin->_create_migrated_template( 'TEST MIGRATION', $analysis->{actions}, $t )->{error}, qr/already exists/, 'and so is the same name in other case' );
    like( $plugin->_create_migrated_template( '  ',             $analysis->{actions}, $t )->{error}, qr/needs a name/,  'a name is required' );
    like( $plugin->_create_migrated_template( 'Other',           [],                   $t )->{error}, qr/no template actions/, 'nothing to create is refused' );
};

subtest 'the template does what ftp2koha did' => sub {
    plan tests => 9;

    my $template = template_named('Test migration');
    my $record   = MARC::Record->new;
    $record->append_fields(
        MARC::Field->new( '010', ' ', ' ', a => 'x' ),
        MARC::Field->new( '245', ' ', ' ', a => 'Title' ),
        MARC::Field->new( '650', ' ', ' ', a => 'Dropped', 2 => 'QLIT' ),
        MARC::Field->new( '650', ' ', ' ', a => 'Kept',    2 => 'lcsh' ),
        MARC::Field->new( '852', ' ', ' ', b => 'A',       h => 'keep' ),
        MARC::Field->new( '852', ' ', ' ', b => 'Z',       h => 'drop' ),
    );
    ModifyRecordWithTemplate( $template->{template_id}, $record );

    is( scalar $record->field('010'), undef, 'delete_fields: 010 gone' );
    is_deeply( [ map { $_->subfield('a') } $record->field('650') ], ['Kept'], 'delete_fields_on_content: only the matching 650, case-blind, goes' );
    is_deeply( [ map { $_->subfield('h') } $record->field('852') ], ['keep'], 'filter_on_852b: only the unlisted 852 goes' );
    is( $record->subfield( '942', 'c' ), 'BOK', 'add_fields: 942$c added' );
    is( $record->subfield( '245', 'a' ), 'Title', 'other fields untouched' );

    my $with_942 = MARC::Record->new;
    $with_942->append_fields( MARC::Field->new( '942', ' ', ' ', c => 'DVD' ) );
    ModifyRecordWithTemplate( $template->{template_id}, $with_942 );
    is( scalar @{ [ $with_942->field('942') ] }, 1, 'add_fields: an existing 942 is not duplicated' );
    is( $with_942->subfield( '942', 'c' ), 'DVD', 'add_fields: and keeps its own value' );

    my $no_b = MARC::Record->new;
    $no_b->append_fields( MARC::Field->new( '852', ' ', ' ', h => 'no b' ) );
    ModifyRecordWithTemplate( $template->{template_id}, $no_b );
    is( scalar @{ [ $no_b->field('852') ] }, 1, 'filter_on_852b: an 852 without $b is kept' );
    is( $no_b->subfield( '852', 'h' ), 'no b', 'and untouched' );
};

subtest 'applying the settings' => sub {
    plan tests => 6;

    my $framework = $builder->build_object( { class => 'Koha::BiblioFrameworks' } );

    like( $plugin->_apply_migrated_settings( { framework => 'NO_SUCH_FW_X' }, $t )->{error}, qr/does not exist/, 'unknown framework refused' );
    like( $plugin->_apply_migrated_settings( { preserve_fields => '942, 9x2' }, $t )->{error}, qr/9x2/, 'bad tag refused' );
    like( $plugin->_apply_migrated_settings( {}, $t )->{error}, qr/no plugin settings/, 'nothing to apply is refused' );

    my $result = $plugin->_apply_migrated_settings( { framework => $framework->frameworkcode, preserve_fields => '942, 590' }, $t );
    ok( !$result->{error}, 'applied' );
    is( $plugin->retrieve_data('framework'),       $framework->frameworkcode, 'framework stored' );
    is( $plugin->retrieve_data('preserve_fields'), '942, 590',                'fields to keep stored' );
};

$schema->storage->txn_rollback;
