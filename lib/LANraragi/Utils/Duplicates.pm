package LANraragi::Utils::Duplicates;

# Perceptual hashing and matching logic for duplicate detection.
# No LRR, Redis or image library dependencies, so it can be unit tested on its own.
# Images are turned into pixels in LANraragi::Model::Duplicates. Finding close fingerprints
# is done by LANraragi::Utils::Duplicates::Matcher, the rest here.

use v5.36;

use strict;
use warnings;

use Exporter 'import';
our @EXPORT_OK = qw(
  DHASH_WIDTH DHASH_HEIGHT
  default_settings dhash_from_pixels find_relations groups_from_relations
  serialize_hash_entry parse_hash_entry
);

use List::Util qw(min max uniq);

use LANraragi::Utils::Duplicates::Matcher qw(match_pages);

# dHash works on a 9x8 grayscale image: comparing each pixel with its right neighbour gives 8x8 = 64 bits.
use constant DHASH_WIDTH  => 9;
use constant DHASH_HEIGHT => 8;

# Pages whose brightest and darkest downscaled pixels are closer than this are considered blank.
# Their hash would be (almost) all zeroes and match every other blank page.
use constant FLAT_PAGE_RANGE => 8;

# Version tag for stored hash entries, bump it if the hash computation or format ever changes.
use constant HASH_FORMAT_VERSION => "dhash1";

# A page found in more than this many archives is boilerplate (scanlator credits, blank templates...)
# and ignored
use constant MAX_COMMON => 10;

# Scan settings:
#   threshold : max differing bits for two pages to count as the same image
#   coverage  : percentage (integer, 0-100) of an archive's usable pages that must match for it to
#               count as "covered" by the other archive
sub default_settings () {
    return ( threshold => 6, coverage => 80 );
}

# Compute a 64-bit difference hash from raw 8-bit grayscale pixels (DHASH_WIDTH x DHASH_HEIGHT, row-major).
# Returns a 16-character hex string, or undef if the page carries too little information (blank/flat).
sub dhash_from_pixels ($pixels) {
    my @p = unpack( 'C*', $pixels );
    die "Expected " . ( DHASH_WIDTH * DHASH_HEIGHT ) . " pixels, got " . scalar(@p) . "\n"
      unless @p == DHASH_WIDTH * DHASH_HEIGHT;

    return if max(@p) - min(@p) < FLAT_PAGE_RANGE;

    my $bits = "";
    for my $y ( 0 .. DHASH_HEIGHT - 1 ) {
        my $row_start = $y * DHASH_WIDTH;
        for my $x ( 0 .. DHASH_WIDTH - 2 ) {
            $bits .= $p[ $row_start + $x ] > $p[ $row_start + $x + 1 ] ? "1" : "0";
        }
    }

    return unpack( 'H16', pack( 'B64', $bits ) );
}

# Stored format: "dhash1;<archive page count>;<hash>,<hash>,-,..." with one entry per page, in reading order.
# "-" marks a page without a hash: blank, unreadable, or a page of a CBW.
sub serialize_hash_entry ( $pagecount, @hashes ) {
    return join( ";", HASH_FORMAT_VERSION, $pagecount, join( ",", map { $_ // "-" } @hashes ) );
}

# Returns ( pagecount, @hashes ) or an empty list if the entry is missing/outdated.
# Unusable pages come back as undef.
sub parse_hash_entry ($entry) {
    return () unless defined $entry;
    my ( $version, $pagecount, $list ) = split( /;/, $entry, 3 );
    return () unless defined $version && $version eq HASH_FORMAT_VERSION && defined $list;
    my @hashes = map { $_ eq "-" ? undef : $_ } split( /,/, $list );
    return ( $pagecount, @hashes );
}

# Find archives that share pages: duplicates, and archives contained in a bigger one.
#
#   $hashes_by_id : { archive_id => [ hex hash or undef, ... ] }, one entry per page in reading order
#   %opts:
#     threshold, coverage => the scan settings (see default_settings; missing ones get their default)
#     progress    => optional sub( $done, $total ), called now and then
#
# An archive is covered by another one when enough of its pages (the coverage setting) match pages of the
# other. Related pairs are of two kinds:
#   duplicate : both archives are covered by each other
#   contained : one archive is covered by the other, but not the other way around
# Pairs where pages match but neither archive is covered (partial overlaps) aren't reported.
#
# Returns ( \@duplicates, \@contained ):
#   duplicates : [ a, b ] pairs with a lt b
#   contained  : { a, b, usable, matched, pairs } with a the contained archive and b the one it's in,
#                a's usable pages and how many of them matched, and pairs => [ [ page of a, page of b ],
#                ... ], the matching pages in a's reading order
sub find_relations ( $hashes_by_id, %opts ) {

    my %settings = ( default_settings(), %opts );

    # The matcher numbers archives; they're numbered in ID order, so comparing numbers orders pairs like comparing IDs.
    my @ids = sort keys %$hashes_by_id;
    my ( @fingerprint, @archive, @page );
    my @usable = (0) x @ids;    # per archive, the pages with a hash: the ones that count for coverage
    for my $n ( 0 .. $#ids ) {
        my $hashes = $hashes_by_id->{ $ids[$n] };
        for my $p ( 1 .. @$hashes ) {
            my $hash = $hashes->[ $p - 1 ] // next;
            $usable[$n]++;

            no warnings 'portable';    # hex() above 0xffffffff, fine on 64-bit Perls
            push @fingerprint, hex $hash;
            push @archive,     $n;
            push @page,        $p;
        }
    }

    my ( $relations, $common_pages ) =
      match_pages( \@fingerprint, \@archive, \@page, $settings{threshold}, MAX_COMMON, $opts{progress} );

    # Boilerplate pages can never match, so they don't count against coverage either
    $usable[$_] -= $common_pages->[$_] for 0 .. $#$common_pages;

    my ( @duplicates, @contained );
    for my $rel (@$relations) {
        my ( $x, $y, $pages_x, $pages_y ) = @$rel;

        # A page can match several near-identical pages of the other archive. Each page counts once, and
        # the archive with fewer matched pages sets the count for both: 50 pages all matching the same
        # 20 pages are 20 matches.
        my $matched = min( scalar uniq(@$pages_x), scalar uniq(@$pages_y) );

        # Compared in integers: as a fraction, 0.56 * 25 is 14.000000000000002 and 14 pages wouldn't do
        my ( $covered_x, $covered_y ) = map { $matched * 100 >= $settings{coverage} * $usable[$_] } $x, $y;
        if ( $covered_x && $covered_y ) {
            push @duplicates, [ @ids[ $x, $y ] ];
            next;
        }

        # Only one of them covered: it's contained in the other
        next unless $covered_x || $covered_y;

        # Page pairs with the contained archive first, in its reading order. Near-identical pages would
        # pair every page of one archive with every page of the other: only keep a pair if one of its
        # pages has none yet, so every matched page of both archives still has one.
        my @pairs = map { [ $pages_x->[$_], $pages_y->[$_] ] } 0 .. $#$pages_x;
        @pairs = sort { $a->[0] <=> $b->[0] || $a->[1] <=> $b->[1] } map { [ reverse @$_ ] } @pairs if $covered_y;
        my ( %seen_a, %seen_b );
        @pairs = grep { my $new_a = !$seen_a{ $_->[0] }++; my $new_b = !$seen_b{ $_->[1] }++; $new_a || $new_b } @pairs;

        my ( $in, $parent ) = $covered_x ? ( $x, $y ) : ( $y, $x );
        push @contained, { a => $ids[$in], b => $ids[$parent], usable => $usable[$in], matched => $matched, pairs => \@pairs };
    }

    return ( \@duplicates, \@contained );
}

# Build duplicate groups (connected archives) from duplicate pairs [ a, b ].
# Returns the groups, each a sorted arrayref of archive IDs.
sub groups_from_relations ($relations) {
    # Union-find: each archive points to another one of its group, up to the one that stands for the group

    # %parent_map is a forest of trees pointing up to an arbitrarily selected root node
    my %parent_map;
    my $find_common_root = sub ($x) {
        $x = $parent_map{$x} while defined $parent_map{$x};
        return $x;
    };

    # %found_ids is being used as a simple set so that we know all unique ids that have a mapping
    # we fill it out for convenience while also building the trees for each group
    my %found_ids;
    for my $pair (@$relations) {
        my ( $root_a, $root_b ) = map { $find_common_root->($_) } @$pair;
        # if the pair's roots differ, tuck one root under the other as a subtree
        $parent_map{$root_a} = $root_b if $root_a ne $root_b;
        @found_ids{@$pair} = ( 1, 1 );
    }

    # With the group trees built, we now can build every group according to their common roots
    # find the common root, add to that root's list of archives, sort the archive ids to have stable sorting
    my %groups;
    push @{ $groups{ $find_common_root->($_) } }, $_ for keys %found_ids;
    return [ sort { $a->[0] cmp $b->[0] } map { [ sort @$_ ] } values %groups ];
}

1;
