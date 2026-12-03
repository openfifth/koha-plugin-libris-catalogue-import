use Modern::Perl;

use File::Find;
use Test::More;

# The templates only compile inside Koha's web stack, so a syntax error would
# otherwise first show up as a 500 on the live page. Parse every one with
# Template Toolkit's own parser (no Koha, no database; run in KTD, whose
# Template Toolkit is the one Koha uses).
BEGIN {
    eval { require Template::Parser; 1 } or plan skip_all => 'Template Toolkit is not installed';
}

my $root = $ENV{KOHA_PLUGIN_DIR} // '.';
my @files;
find( sub { push @files, $File::Find::name if -f && /\.(?:tt|inc)$/ }, "$root/Koha/Plugin/Com/OpenFifth" );
@files = sort @files;

plan tests => scalar @files + 1;
cmp_ok( scalar @files, '>=', 3, 'found the templates' );

for my $file (@files) {
    open my $fh, '<:encoding(UTF-8)', $file or die "Cannot read $file: $!";
    my $source = do { local $/; <$fh> };
    my $parser = Template::Parser->new;
    ok( $parser->parse($source), "parses: " . $file =~ s/^.*\/(?=Koha\/)//r ) or diag $parser->error;
}
