use strict;
use warnings;
use utf8;

use Test::More;

use LANraragi::Utils::Duplicates qw(
  DHASH_WIDTH DHASH_HEIGHT
  dhash_from_pixels hamming_distance find_cover_duplicates groups_from_relations
);
use LANraragi::Utils::Duplicates::Matcher qw(match_pages);

srand(1234);

# Flip $n distinct random bits of a hex hash
sub flip_bits {
    my ( $hex, $n ) = @_;
    my $bits = unpack( 'B64', pack( 'H16', $hex ) );
    my %done;
    while ( keys %done < $n ) {
        my $i = int( rand(64) );
        next if $done{$i}++;
        substr( $bits, $i, 1 ) = substr( $bits, $i, 1 ) eq '1' ? '0' : '1';
    }
    return unpack( 'H16', pack( 'B64', $bits ) );
}

sub random_hash  { return join '', map { sprintf '%04x', int( rand(65536) ) } 1 .. 4 }
sub random_pages { return map { random_hash() } 1 .. shift }

# --- dhash_from_pixels ---
{
    my $n = DHASH_WIDTH * DHASH_HEIGHT;

    is( scalar dhash_from_pixels( pack( 'C*', (128) x $n ) ), undef, "flat page gives no hash" );

    # Brightness decreasing left to right: every comparison is "left > right" -> all ones
    my @row = map { 250 - $_ * 20 } 0 .. DHASH_WIDTH - 1;
    is( dhash_from_pixels( pack( 'C*', (@row) x DHASH_HEIGHT ) ),           'ffffffffffffffff', "left-to-right gradient" );
    is( dhash_from_pixels( pack( 'C*', ( reverse @row ) x DHASH_HEIGHT ) ), '0000000000000000', "right-to-left gradient" );

    # Uniform brightness shift doesn't change the hash
    my @img      = map { 20 + int( rand(200) ) } 1 .. $n;
    my @brighter = map { $_ + 30 } @img;
    is( dhash_from_pixels( pack( 'C*', @img ) ), dhash_from_pixels( pack( 'C*', @brighter ) ), "robust to brightness shift" );

    eval { dhash_from_pixels("abc") };
    like( $@, qr/Expected 72 pixels/, "wrong pixel count dies" );
}

# --- hamming_distance ---
is( hamming_distance( '0000000000000000', 'ffffffffffffffff' ), 64, "max distance" );
is( hamming_distance( '0123456789abcdef', '0123456789abcdef' ), 0,  "identical" );
is( hamming_distance( '0000000000000000', '8000000000000001' ), 2,  "two bits across chunks" );
{
    my $h = random_hash();
    is( hamming_distance( $h, flip_bits( $h, 7 ) ), 7, "flip_bits sanity" );
}

# --- find_cover_duplicates ---
{
    my @covers = random_pages(20);
    my %lib    = map { ( "a$_" => $covers[$_] ) } 0 .. $#covers;
    $lib{copy1} = flip_bits( $covers[1], 2 );    # re-encoded cover
    $lib{copy2} = $covers[2];                    # identical cover
    $lib{far3}  = flip_bits( $covers[3], 12 );   # a different cover

    is_deeply( groups_from_relations( find_cover_duplicates( \%lib, 5 ) ), [ [qw(a1 copy1)], [qw(a2 copy2)] ], "close covers are duplicates" );
    is_deeply( groups_from_relations( find_cover_duplicates( \%lib, 0 ) ), [ [qw(a2 copy2)] ], "threshold 0 matches identical covers only" );
    is_deeply( find_cover_duplicates( {}, 5 ), [], "empty library" );
}

# groups_from_relations links archives through chains of pairs
{
    is_deeply( groups_from_relations( [ [qw(a b)], [qw(b c)], [qw(e f)] ] ), [ [qw(a b c)], [qw(e f)] ], "groups from chains of pairs" );
}

# Cross-check the matcher against a slow version of the same rules:
# compare every page with every other page, no index.
sub slow_matches {
    my ( $lib, $threshold ) = @_;
    my @ids = sort keys %$lib;

    my @pages;    # [ archive, page, fingerprint ]
    for my $n ( 0 .. $#ids ) {
        my $hashes = $lib->{ $ids[$n] };
        for my $p ( 1 .. @$hashes ) {
            push @pages, [ $n, $p, $hashes->[ $p - 1 ] ] if defined $hashes->[ $p - 1 ];
        }
    }

    my %pairs;
    for my $i ( 0 .. $#pages ) {
        for my $j ( $i + 1 .. $#pages ) {
            my ( $x, $y ) = sort { $a->[0] <=> $b->[0] } @pages[ $i, $j ];
            next if $x->[0] == $y->[0];
            push @{ $pairs{"$x->[0],$y->[0]"} }, "$x->[1],$y->[1]" if hamming_distance( $x->[2], $y->[2] ) <= $threshold;
        }
    }
    return { map { $_ => [ sort @{ $pairs{$_} } ] } keys %pairs };
}

sub fast_matches {
    my ( $lib, $threshold ) = @_;
    my @ids = sort keys %$lib;
    my ( @fingerprint, @archive, @page );
    for my $n ( 0 .. $#ids ) {
        my $hashes = $lib->{ $ids[$n] };
        for my $p ( grep { defined $hashes->[ $_ - 1 ] } 1 .. @$hashes ) {
            no warnings 'portable';
            push @fingerprint, hex $hashes->[ $p - 1 ];
            push @archive,     $n;
            push @page,        $p;
        }
    }
    my %pairs;
    for my $rel ( @{ match_pages( \@fingerprint, \@archive, \@page, $threshold ) } ) {
        my ( $x, $y, $pa, $pb ) = @$rel;
        $pairs{"$x,$y"} = [ sort map {"$pa->[$_],$pb->[$_]"} 0 .. $#$pa ];
    }
    return \%pairs;
}

# A library with what makes matching hard: re-encoded copies, repeated pages within an archive,
# identical pages across archives and blank pages
{
    my %lib;
    my @credits = random_pages(2);
    $lib{"a$_"} = [ random_pages(4), ( rand() < 0.3 ? @credits : () ), ( rand() < 0.2 ? undef : () ) ] for 1 .. 60;
    for my $i ( 1 .. 20 ) {
        $lib{"copy$i"} = [ map { defined $_ ? flip_bits( $_, int( rand(9) ) ) : undef } @{ $lib{"a$i"} } ];
    }
    $lib{same} = [ @{ $lib{a21} }[ 0 .. 1 ], @{ $lib{a21} }[ 0 .. 1 ] ];    # identical pages, twice in one archive

    for my $threshold ( 0, 1, 3, 6, 8, 11 ) {
        is_deeply( fast_matches( \%lib, $threshold ), slow_matches( \%lib, $threshold ), "matching pages agree with brute force (threshold $threshold)" );
    }
}

# Clustered fingerprints: many pages within a few bits of each other, like mostly white pages
{
    my %lib;
    my $base = random_hash();
    $lib{"c$_"} = [ map { flip_bits( $base, int( rand(5) ) ) } 1 .. 3 ] for 1 .. 30;
    is_deeply( fast_matches( \%lib, 6 ), slow_matches( \%lib, 6 ), "clustered fingerprints agree with brute force" );
}

done_testing();
