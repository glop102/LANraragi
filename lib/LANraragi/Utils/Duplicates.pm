package LANraragi::Utils::Duplicates;

# Perceptual hashing and matching logic for duplicate detection.
# Kept free of LRR/Redis/image library dependencies so it can be unit tested on its own;
# turning images into pixels is handled by LANraragi::Model::Duplicates. Finding close fingerprints
# is done by LANraragi::Utils::Duplicates::Matcher, the rest here.

use v5.36;

use strict;
use warnings;

use Exporter 'import';
our @EXPORT_OK = qw(
  DHASH_WIDTH DHASH_HEIGHT
  dhash_from_pixels hamming_distance find_cover_duplicates groups_from_relations
);

use List::Util qw(min max);

use LANraragi::Utils::Duplicates::Matcher qw(match_pages);

# dHash works on a 9x8 grayscale image: comparing each pixel with its right neighbour gives 8x8 = 64 bits.
use constant DHASH_WIDTH  => 9;
use constant DHASH_HEIGHT => 8;

# Pages whose brightest and darkest downscaled pixels are closer than this are considered blank.
# Their hash would be (almost) all zeroes and match every other blank page.
use constant FLAT_PAGE_RANGE => 8;

# Compute a 64-bit difference hash from raw 8-bit grayscale pixels (DHASH_WIDTH x DHASH_HEIGHT, row-major).
# Returns a 16-character hex string, or undef if the page carries too little information (blank/flat).
sub dhash_from_pixels ($pixels) {

    my @p = unpack( 'C*', $pixels );
    die "Expected " . ( DHASH_WIDTH * DHASH_HEIGHT ) . " pixels, got " . scalar(@p) . "\n"
      unless @p == DHASH_WIDTH * DHASH_HEIGHT;

    return if max(@p) - min(@p) < FLAT_PAGE_RANGE;

    my $bits = "";
    for my $y ( 0 .. DHASH_HEIGHT - 1 ) {
        my $row = $y * DHASH_WIDTH;
        for my $x ( 0 .. DHASH_WIDTH - 2 ) {
            $bits .= $p[ $row + $x ] > $p[ $row + $x + 1 ] ? "1" : "0";
        }
    }

    return unpack( 'H16', pack( 'B64', $bits ) );
}

# Number of differing bits between two hex hashes.
sub hamming_distance ( $h1, $h2 ) {
    return unpack( '%32b*', pack( 'H16', $h1 ) ^. pack( 'H16', $h2 ) );
}

# Find archives whose covers are at most $threshold bits apart.
#
#   $cover_by_id : { archive_id => hex hash of its cover }
#
# Returns the duplicate pairs: [ [ a, b ], ... ] with a lt b.
sub find_cover_duplicates ( $cover_by_id, $threshold ) {

    # The matcher numbers archives; they're numbered in ID order, so comparing numbers orders pairs like comparing IDs.
    my @ids = sort keys %$cover_by_id;
    no warnings 'portable';    # hex() above 0xffffffff, fine on 64-bit Perls
    my @fingerprint = map { hex $cover_by_id->{$_} } @ids;

    my $relations = match_pages( \@fingerprint, [ 0 .. $#ids ], [ (1) x @ids ], $threshold );
    return [ map { [ @ids[ $_->[0], $_->[1] ] ] } @$relations ];
}

# Build duplicate groups (connected archives) from duplicate pairs [ a, b ].
# Returns the groups, each a sorted arrayref of archive IDs.
sub groups_from_relations ($relations) {

    # Union-find: each archive points to another one of its group, up to the one that stands for the group
    my %parent;
    my $root = sub ($x) {
        $x = $parent{$x} while defined $parent{$x};
        return $x;
    };

    my %linked;
    for my $pair (@$relations) {
        my ( $root_a, $root_b ) = map { $root->($_) } @$pair;
        $parent{$root_a} = $root_b if $root_a ne $root_b;
        @linked{@$pair} = ( 1, 1 );
    }

    my %groups;
    push @{ $groups{ $root->($_) } }, $_ for keys %linked;
    return [ sort { $a->[0] cmp $b->[0] } map { [ sort @$_ ] } values %groups ];
}

1;
