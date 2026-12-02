package LANraragi::Utils::Duplicates::Matcher;

# Finds the pages of different archives whose fingerprints are close: at most `threshold` bits apart.
#
# Finding close fingerprints without comparing every pair: tables of exact-match keys (Manku, Jain,
# Das Sarma, "Detecting near-duplicates for web crawling", WWW 2007).
#
#   Split the 64 bits into m chunks. Two fingerprints at most t bits apart differ in at most t chunks,
#   so they're equal on at least m - t of them. Pick k <= m - t: for every choice of k chunks, put the
#   fingerprints in buckets keyed by those chunks and compare the ones sharing a bucket. Every close
#   pair shares a bucket for at least one choice, and is only reported for the first k chunks it's
#   equal on, so it's found exactly once. Only one choice's buckets exist at a time.

use v5.36;

use strict;
use warnings;

use Exporter 'import';
our @EXPORT_OK = qw(match_pages);

use List::Util qw(max);

# Number of set bits of every 16-bit value
my @BITS = (0);
$BITS[$_] = ( $_ & 1 ) + $BITS[ $_ >> 1 ] for 1 .. 0xffff;

sub _bits ($x) {
    return $BITS[ $x & 0xffff ] + $BITS[ ( $x >> 16 ) & 0xffff ] + $BITS[ ( $x >> 32 ) & 0xffff ] + $BITS[ $x >> 48 ];
}

# Find the matching pages of different archives.
#
#   $fingerprint, $archive, $page : one entry per page, in the same order: its fingerprint (a 64-bit
#                                   integer), the number of its archive (from 0) and its page number
#   $threshold  : max differing bits for two pages to match
#   $max_common : a page whose matches span more than this many archives is boilerplate, and ignored
#   $progress   : optional sub( $done, $total ), called now and then
#
# Returns ( \@relations, \@common_pages ):
#   relations    : every pair of archives with matching pages, as [ archive a, archive b, [ pages of a ],
#                  [ pages of b ] ] with a < b. Page pair i is ( pages of a [i], pages of b [i] ), sorted.
#   common_pages : per archive number, how many of its pages were ignored as boilerplate
sub match_pages ( $fingerprint, $archive, $page, $threshold, $max_common, $progress = undef ) {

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
        for my $v ( $u, @{ $near->[$u] // [] } ) {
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
        for my $v ( grep { $_ > $u && !$common[$_] } @{ $near->[$u] // [] } ) {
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

# For each unique fingerprint, the other ones at most $t bits away: $near[u] = [ v, ... ] (undef if none).
# $progress is called after each table.
sub _near_fingerprints ( $unique, $t, $progress ) {
    my @near;
    return \@near if $t == 0;    # identical fingerprints are already grouped

    my ( $chunks, $k ) = _choose_tables( $t, scalar @$unique );
    my @combos = _combinations( scalar @$chunks, $k );
    for my $table ( 0 .. $#combos ) {
        my $combo    = $combos[$table];
        my $key_mask = 0;
        $key_mask |= $chunks->[$_] for @$combo;
        my $combo_id = join( ",", @$combo );

        my %buckets;
        push @{ $buckets{ $unique->[$_] & $key_mask } }, $_ for 0 .. $#$unique;

        for my $bucket ( values %buckets ) {
            for my $i ( 0 .. $#$bucket - 1 ) {
                for my $j ( $i + 1 .. $#$bucket ) {
                    my ( $u, $v ) = ( $bucket->[$i], $bucket->[$j] );
                    my $diff = $unique->[$u] ^ $unique->[$v];
                    next if _bits($diff) > $t;

                    # Only report the pair for the first k chunks it's equal on
                    my @equal = grep { !( $diff & $chunks->[$_] ) } 0 .. $#$chunks;
                    next unless join( ",", @equal[ 0 .. $k - 1 ] ) eq $combo_id;

                    push @{ $near[$u] }, $v;
                    push @{ $near[$v] }, $u;
                }
            }
        }
        $progress->( $table + 1, scalar @combos ) if $progress;
    }
    return \@near;
}

# Pick the chunks (returned as bit masks) and k, the number of chunks keyed on, for $n fingerprints at most
# $t < 64 bits apart. The choice only changes how long the search takes, not what it finds.
# With m = t + k chunks, more key chunks mean wider keys (smaller buckets, fewer comparisons) but more
# tables, and every table goes over every fingerprint: take the fewest key chunks that keep the buckets
# small, about 16 fingerprints each.
sub _choose_tables ( $t, $n ) {
    my ( $m, $k );
    for ( 1 .. 64 - $t ) {
        ( $m, $k ) = ( $t + $_, $_ );
        last if 16 * 2**int( 64 * $k / $m ) >= $n;    # the narrowest key; they differ by a bit at most
    }

    my @chunks;
    for my $c ( 0 .. $m - 1 ) {
        my ( $lo, $hi ) = ( int( 64 * $c / $m ), int( 64 * ( $c + 1 ) / $m ) );
        push @chunks, ( ( 1 << ( $hi - $lo ) ) - 1 ) << $lo;
    }
    return ( \@chunks, $k );
}

# Every choice of $k numbers out of 0 .. $m - 1, each in increasing order
sub _combinations ( $m, $k ) {
    my @combos;
    my @c = ( 0 .. $k - 1 );
    while (1) {
        push @combos, [@c];

        # Move the last number that can still move, and put the ones after it right behind it
        my $i = $k - 1;
        $i-- while $i >= 0 && $c[$i] == $m - $k + $i;
        last if $i < 0;
        $c[$i]++;
        $c[$_] = $c[ $_ - 1 ] + 1 for $i + 1 .. $k - 1;
    }
    return @combos;
}

1;
