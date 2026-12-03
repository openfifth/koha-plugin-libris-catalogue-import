package Koha::Plugin::Com::OpenFifth::LibrisCatalogueImport::Preserve;

# Pure helpers for keeping locally maintained fields when a Libris record
# overlays an existing Koha record. They work on MARC::Record objects handed
# in by the caller and don't touch Koha, so they can be unit tested without a
# database.

use Modern::Perl;

use Exporter qw( import );

our @EXPORT_OK = qw( parse_tags preserve_fields );

=head2 parse_tags

    my ( $tags, $invalid ) = parse_tags('942, 590 852');

Splits a list of MARC tags separated by commas and/or whitespace. Returns an
arrayref of the valid tags (three digits, not 000), without duplicates and in
the order given, and an arrayref of whatever was rejected.

=cut

sub parse_tags {
    my ($text) = @_;

    my ( @tags, @invalid, %seen );
    for my $token ( grep { length } split /[\s,;]+/, $text // '' ) {
        if ( $token =~ /^\d{3}$/ && $token ne '000' ) {
            push @tags, $token unless $seen{$token}++;
        } else {
            push @invalid, $token;
        }
    }

    return ( \@tags, \@invalid );
}

=head2 preserve_fields

    my $count = preserve_fields( $incoming, $existing, \@tags );

For each tag, discards the incoming record's fields and puts the existing
record's fields in their place, so locally maintained fields (such as 942)
survive an overlay and Libris can't overwrite them. A tag the existing record
doesn't have is left out of the result. Changes C<$incoming> in place and
returns the number of fields copied from C<$existing>.

=cut

sub preserve_fields {
    my ( $incoming, $existing, $tags ) = @_;

    my $copied = 0;
    for my $tag (@$tags) {
        $incoming->delete_fields( $incoming->field($tag) );
        my @fields = map { $_->clone } $existing->field($tag);

        # insert_fields_ordered puts each field before any with an equal tag,
        # so repeated fields would come out reversed: insert them back to front.
        $incoming->insert_fields_ordered( reverse @fields );
        $copied += @fields;
    }

    return $copied;
}

1;
