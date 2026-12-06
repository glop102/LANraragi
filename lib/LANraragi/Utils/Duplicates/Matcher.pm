package LANraragi::Utils::Duplicates::Matcher;

# Finds the pages of different archives whose fingerprints are close: at most `threshold` bits apart.
#
# Finding close fingerprints without comparing every pair: tables of exact-match keys (Manku, Jain,
# Das Sarma, "Detecting near-duplicates for web crawling", WWW 2007), with one fixed layout.
#
#   Split the 64 bits into 8 bytes. Two fingerprints at most 6 bits apart differ in at most 6 bytes, so
#   at least 2 of their bytes are equal. For every pair of bytes (28 pairs), put the fingerprints in
#   buckets keyed by those two bytes and compare the ones sharing a bucket. Every close pair shares a
#   bucket for at least one pair of bytes. Only one pair's buckets exist at a time.
#
#   This is why the threshold can't be more than 6 bits: at 7, two close fingerprints could share only one byte.

use v5.36;

use strict;
use warnings;

use Exporter 'import';
our @EXPORT_OK = qw(match_pages MAX_THRESHOLD);

use List::Util qw(max);

use constant MAX_THRESHOLD => 6;

# Find the matching pages of different archives.
#
#   $fingerprint, $archive, $page : one entry per page, in the same order: its fingerprint (a 64-bit
#                                   integer), the number of its archive (from 0) and its page number
#   $threshold  : max differing bits for two pages to match, 0 to MAX_THRESHOLD
#   $max_common : a page whose matches span more than this many archives is boilerplate, and ignored
#   $progress   : optional sub( $done, $total ), called now and then
#
# Returns ( \@relations, \@common_pages ):
#   relations    : every pair of archives with matching pages, as [ archive a, archive b, [ pages of a ],
#                  [ pages of b ] ] with a < b. Page pair i is ( pages of a [i], pages of b [i] ), sorted.
#   common_pages : per archive number, how many of its pages were ignored as boilerplate
sub match_pages ( $fingerprint, $archive, $page, $threshold, $max_common, $progress = undef ) {

    die "Threshold must be at most " . MAX_THRESHOLD . " bits, got $threshold\n" if $threshold > MAX_THRESHOLD;

    # Pages with the same fingerprint, grouped: unique fingerprint u has pages @order[ $first[u] .. $first[u + 1] - 1 ]
    my @order = sort { $fingerprint->[$a] <=> $fingerprint->[$b] } 0 .. $#$fingerprint;
    my ( @unique, @first );
    for my $i ( 0 .. $#order ) {
        next if $i > 0 && $fingerprint->[ $order[$i] ] == $fingerprint->[ $order[ $i - 1 ] ];
        push @unique, $fingerprint->[ $order[$i] ];
        push @first,  $i;
    }
    push @first, scalar @order;
    my $pages_of = sub ($u) { return @order[ $first[$u] .. $first[ $u + 1 ] - 1 ] };

    my $near = _near_fingerprints( \@unique, $threshold, $progress );

    # Boilerplate: a fingerprint whose neighbourhood spans more than max_common archives (scanlator
    # credits, blank templates...) is ignored. Its pages can never match, so they don't count against
    # coverage either: common_pages tells the caller how many to leave out per archive.
    my @common;
    my @common_pages = (0) x ( 1 + max( -1, @$archive ) );
    for my $u ( 0 .. $#unique ) {
        my %archives;
        for my $v ( $u, keys %{ $near->[$u] // {} } ) {
            $archives{ $archive->[$_] } = 1 for $pages_of->($v);
            last if keys %archives > $max_common;
        }
        next unless keys %archives > $max_common;
        $common[$u] = 1;
        $common_pages[ $archive->[$_] ]++ for $pages_of->($u);
    }

    # Matching pages of different archives, per pair of archives x < y: "x,y" => [ [ page of x, page of y ], ... ]
    my %pairs;
    my $add_pairs = sub ( $p, $q ) {
        return if $archive->[$p] == $archive->[$q];
        ( $p, $q ) = ( $q, $p ) if $archive->[$p] > $archive->[$q];
        push @{ $pairs{"$archive->[$p],$archive->[$q]"} }, [ $page->[$p], $page->[$q] ];
    };
    for my $u ( 0 .. $#unique ) {
        next if $common[$u];
        my @pages = $pages_of->($u);
        for my $i ( 0 .. $#pages ) {
            $add_pairs->( $pages[$i], $_ ) for @pages[ $i + 1 .. $#pages ];
        }
        for my $v ( grep { $_ > $u && !$common[$_] } keys %{ $near->[$u] // {} } ) {
            for my $p (@pages) { $add_pairs->( $p, $_ ) for $pages_of->($v) }
        }
    }

    my @relations;
    for my $key ( keys %pairs ) {
        my ( $x, $y ) = split( /,/, $key );
        my @sorted = sort { $a->[0] <=> $b->[0] || $a->[1] <=> $b->[1] } @{ $pairs{$key} };
        push @relations, [ $x, $y, [ map { $_->[0] } @sorted ], [ map { $_->[1] } @sorted ] ];
    }
    @relations = sort { $a->[0] <=> $b->[0] || $a->[1] <=> $b->[1] } @relations;

    return ( \@relations, \@common_pages );
}

# For each unique fingerprint, the other ones at most $t bits away: $near[u] = { v => 1, ... } (undef if none).
# $progress is called after each table.
sub _near_fingerprints ( $unique, $t, $progress ) {
    my @near;
    return \@near if $t == 0;    # identical fingerprints are already grouped

    my $tables = 0;
    for my $x ( 0 .. 6 ) {
        for my $y ( $x + 1 .. 7 ) {
            my $key_mask = 0xff << 8 * $x | 0xff << 8 * $y;
            my %buckets;
            push @{ $buckets{ $unique->[$_] & $key_mask } }, $_ for 0 .. $#$unique;

            for my $bucket ( values %buckets ) {
                for my $i ( 0 .. $#$bucket - 1 ) {
                    my $u = $bucket->[$i];
                    for my $v ( @$bucket[ $i + 1 .. $#$bucket ] ) {
                        next if unpack( '%64b*', pack( 'Q', $unique->[$u] ^ $unique->[$v] ) ) > $t;

                        # A pair equal on more than two bytes shares a bucket in several tables
                        $near[$u]{$v} = $near[$v]{$u} = 1;
                    }
                }
            }
            $progress->( ++$tables, 28 ) if $progress;
        }
    }
    return \@near;
}

1;
