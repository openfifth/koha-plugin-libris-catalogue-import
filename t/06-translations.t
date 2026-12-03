use Modern::Perl;
use utf8;

use Test::More;
use File::Find;
use JSON ();

use Koha::Plugin::Com::OpenFifth::LibrisCatalogueImport::I18N qw( translator language_from_tag locale_dir );
use Koha::Plugin::Com::OpenFifth::LibrisCatalogueImport::ProfileSummary qw( describe_template_action summarise_profile );

# Pure tests: no Koha, no database.
for my $handle ( Test::More->builder->output, Test::More->builder->failure_output, Test::More->builder->todo_output ) { binmode $handle, ":encoding(UTF-8)" }

my $root = $ENV{KOHA_PLUGIN_DIR} // '.';
my $base = "$root/Koha/Plugin/Com/OpenFifth";

sub slurp {
    my ($file) = @_;
    open my $fh, '<:encoding(UTF-8)', $file or die "Cannot read $file: $!";
    local $/;
    return scalar <$fh>;
}

# Every message the code asks for, found the same way a translator would:
# lt('...') in templates, $t->('...') and N__('...') in Perl, _('...') in the
# configuration page's JavaScript.
my @files;
find( sub { push @files, $File::Find::name if -f && /\.(?:pm|tt|inc)$/ }, $base );

my %used;
for my $file (@files) {
    my $src = slurp($file);
    while ( $src =~ /(?:\blt\(|\$t->\(|\bN__\(|(?<![\w\$>])_\()\s*'((?:[^'\\]|\\.)*)'/g ) {
        my $msgid = $1;
        $msgid =~ s/\\'/'/g;
        $used{$msgid} = 1;
    }
}
cmp_ok( scalar keys %used, '>', 50, 'found the translatable strings' );

my $catalogue = JSON->new->utf8->decode( do { open my $fh, '<:raw', locale_dir() . '/sv.json' or die $!; local $/; <$fh> } );

is_deeply( [ sort grep { !exists $catalogue->{$_} } keys %used ], [], 'every string used in the code has a Swedish translation' );
is_deeply( [ sort grep { !$used{$_} } keys %$catalogue ],        [], 'no Swedish translation is for a string no longer used' );
is_deeply( [ sort grep { !length $catalogue->{$_} } keys %$catalogue ], [], 'no empty translations' );

# A translation must keep exactly the placeholders of its source text.
my @placeholder_mismatch = grep {
    my $m = $_;
    join( ',', sort $m =~ /\{(\w+)\}/g ) ne join( ',', sort $catalogue->{$m} =~ /\{(\w+)\}/g )
} keys %$catalogue;
is_deeply( \@placeholder_mismatch, [], 'translations keep their placeholders' );

is( language_from_tag('sv-SE'), 'sv', 'region dropped' );
is( language_from_tag('en'),    'en', 'plain code kept' );
is( language_from_tag(undef),   'en', 'undef is English' );
is( language_from_tag('../x'),  'en', 'junk is English' );

my $en = translator('en');
my $sv = translator('sv-SE');

is( $en->('Save configuration'), 'Save configuration', 'English is the source text' );
is( $sv->('Save configuration'), 'Spara konfiguration', 'Swedish lookup' );
is( $sv->('Not in the catalogue'), 'Not in the catalogue', 'unknown text falls back to English' );
is( translator('de')->('Save configuration'), 'Save configuration', 'language without a catalogue falls back to English' );
is( $sv->( 'Manage staged batch {id}', id => 7 ),        'Hantera stagad batch 7', 'placeholders from a list' );
is( $sv->( 'Manage staged batch {id}', { id => 7 } ),    'Hantera stagad batch 7', 'placeholders from a hashref, as Template Toolkit passes them' );
is( $en->( 'Manage staged batch {id}', { id => 7 } ),    'Manage staged batch 7',  'placeholders in English' );
is( $en->('Manage staged batch {id}'), 'Manage staged batch {id}', 'unfilled placeholder left alone' );
is( $sv->( 'Manage staged batch {id}', id => undef ),    'Hantera stagad batch ', 'undef placeholder value is empty' );

# ProfileSummary follows the translator, and is unchanged without one.
my $action = { action => 'copy_field', from_field => '035', from_subfield => 'a', to_field => '999', to_subfield => 'z', conditional => 'if', conditional_field => '001', conditional_comparison => 'not_exists' };
is( describe_template_action($action),         'Copy 035$a to 999$z if 001 not exists', 'template action in English by default' );
is( describe_template_action( $action, $sv ), 'Kopiera 035$a till 999$z om 001 finns inte', 'template action in Swedish' );

my $summary = summarise_profile( { profile => { id => 1, name => 'P', item_action => 'ignore' }, t => $sv } );
is( $summary->{item_action},    'Ignorera exemplar',                          'profile item action in Swedish' );
is( $summary->{overlay_action}, 'Ersätt befintlig post med inkommande post',  'defaulted overlay action in Swedish' );

done_testing();
