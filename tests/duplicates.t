use strict;
use warnings;
use utf8;

use Test::More;

use LANraragi::Utils::Duplicates qw(
  DHASH_WIDTH DHASH_HEIGHT
  dhash_from_pixels hamming_distance find_relations groups_from_relations
  serialize_hash_entry parse_hash_entry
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
sub reencode     { return map { defined $_ ? flip_bits( $_, 2 ) : undef } @_ }

# Duplicate groups found in a library
sub groups { my ($duplicates) = find_relations(@_); return groups_from_relations($duplicates) }

# The pairs found in a library, as "a b duplicate" and "a b contained" (a contained in b) strings
sub pairs {
    my ( $duplicates, $contained ) = find_relations(@_);
    return [ sort( ( map {"$_->[0] $_->[1] duplicate"} @$duplicates ), ( map {"$_->{a} $_->{b} contained"} @$contained ) ) ];
}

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

# --- serialization ---
{
    my $s = serialize_hash_entry( 3, 'aaaaaaaaaaaaaaaa', undef, 'bbbbbbbbbbbbbbbb' );
    is( $s, 'dhash1;3;aaaaaaaaaaaaaaaa,-,bbbbbbbbbbbbbbbb', "serialize" );
    is_deeply( [ parse_hash_entry($s) ], [ 3, 'aaaaaaaaaaaaaaaa', undef, 'bbbbbbbbbbbbbbbb' ], "parse roundtrip" );
    is_deeply( [ parse_hash_entry(undef) ],                    [], "missing entry" );
    is_deeply( [ parse_hash_entry('dhash0;3;aaaaaaaaaaaaaaaa') ], [], "entries from another format version are ignored" );
}

# --- find_relations: duplicates and contained archives ---
{
    my @book    = random_pages(200);
    my @chapter = @book[ 40 .. 69 ];    # pages 41-70 of the book

    my @other_chapters = random_pages(150);
    my @anthology      = ( @other_chapters[ 0 .. 99 ], @chapter, @other_chapters[ 100 .. 149 ] );    # chapter at 101-130

    my %lib = (
        book        => [@book],
        book_copy   => [ random_hash(), reencode(@book) ],     # extra credits page at the front
        chapter     => [ reencode(@chapter) ],
        anthology   => [ reencode(@anthology) ],
        cover_only  => [ $book[0], random_pages(10) ],
        unrelated   => [ random_pages(40) ],
    );

    my $groups = groups( \%lib, threshold => 6, coverage => 80 );

    is_deeply( $groups, [ [qw(book book_copy)] ], "only duplicates form groups: the chapter doesn't chain the book and the anthology" );

    is_deeply(
        pairs( \%lib, threshold => 6, coverage => 80 ),
        [   "book book_copy duplicate",
            "chapter anthology contained",
            "chapter book contained",
            "chapter book_copy contained",
        ],
        "a chapter is contained in the books it's part of, books sharing a chapter aren't related"
    );

    my ( undef, $contained ) = find_relations( \%lib );
    my ($in_book) = grep { $_->{a} eq "chapter" && $_->{b} eq "book" } @$contained;
    is( "$in_book->{matched}/$in_book->{usable}", "30/30", "the whole chapter matched" );
    is_deeply( $in_book->{pairs}, [ map { [ $_, $_ + 40 ] } 1 .. 30 ], "its pages are paired with pages 41-70 of the book" );

    # Coverage setting moves the boundary of what counts as a duplicate
    my $strict = groups( { a => [ @book[ 0 .. 99 ] ], b => [ @book[ 0 .. 89 ], random_pages(10) ] }, coverage => 95 );
    is_deeply( $strict, [], "90% shared pages is not a duplicate at 95% coverage" );
    my $loose = groups( { a => [ @book[ 0 .. 99 ] ], b => [ @book[ 0 .. 89 ], random_pages(10) ] }, coverage => 80 );
    is_deeply( $loose, [ [qw(a b)] ], "but is at 80%" );

    # Exactly at the setting counts, even where the fraction isn't exact in floating point (0.56 * 25)
    my $exact = groups( { a => [ @book[ 0 .. 24 ] ], b => [ @book[ 0 .. 13 ], random_pages(11) ] }, coverage => 56 );
    is_deeply( $exact, [ [qw(a b)] ], "14 of 25 pages is enough at 56% coverage" );
    my $short = groups( { a => [ @book[ 0 .. 24 ] ], b => [ @book[ 0 .. 12 ], random_pages(12) ] }, coverage => 56 );
    is_deeply( $short, [], "13 of 25 is not" );
}

# Pages without a hash (blank or unreadable) don't count against coverage
{
    my @pages = random_pages(20);
    my %lib   = ( a => [@pages], b => [ undef, undef, @pages, undef ] );
    my $groups = groups( \%lib );
    is_deeply( $groups, [ [qw(a b)] ], "copy with extra blank pages is still a duplicate" );
}

# Boilerplate pages (e.g. scanlator credits) shared by many archives are ignored
{
    my @credits = random_pages(3);
    my %lib;
    $lib{"arc$_"} = [ @credits, random_pages(5) ] for 1 .. 20;
    my $groups = groups( \%lib );
    is_deeply( $groups, [], "shared credit pages don't relate archives" );
}

# ...and don't count against coverage: a copy without the credit pages is still a duplicate
{
    my @credits = random_pages(3);
    my @pages   = random_pages(5);
    my %lib     = ( with_credits => [ @credits, @pages ], without => [ reencode(@pages) ] );
    $lib{"arc$_"} = [ @credits, random_pages(5) ] for 1 .. 20;
    my $groups = groups( \%lib );
    is_deeply( $groups, [ [qw(with_credits without)] ], "credit pages shared by many archives don't count against coverage" );
}

# Threshold 0 only matches identical pages
{
    my @pages = random_pages(10);
    my $groups = groups( { a => [@pages], same => [@pages], near => [ reencode(@pages) ] }, threshold => 0 );
    is_deeply( $groups, [ [qw(a same)] ], "threshold 0 matches identical pages only" );
}

# Single-page archives only need their one page to match
{
    my $h = random_hash();
    my $groups = groups( { X => [$h], Y => [ flip_bits( $h, 1 ) ] } );
    is_deeply( $groups, [ [qw(X Y)] ], "single-page archives with the same page are duplicates" );
}

# ...and are contained in a bigger archive that has it
{
    my $h = random_hash();
    is_deeply( pairs( { X => [$h], Y => [ flip_bits( $h, 1 ), random_hash() ] } ), ["X Y contained"], "single-page archive contained in a two-page one" );
}

# groups_from_relations links archives through chains of pairs
{
    is_deeply( groups_from_relations( [ [qw(a b)], [qw(b c)], [qw(e f)] ] ), [ [qw(a b c)], [qw(e f)] ], "groups from chains of pairs" );
}

# Cross-check the matcher against a slow version of the same rules:
# compare every page with every other page, no index.
sub slow_matches {
    my ( $lib, $threshold, $max_common ) = @_;
    my @ids = sort keys %$lib;

    my ( %archives_of, @pages );    # fingerprint => { archive => 1 }; [ archive, page, fingerprint ]
    for my $n ( 0 .. $#ids ) {
        my $hashes = $lib->{ $ids[$n] };
        for my $p ( 1 .. @$hashes ) {
            next unless defined $hashes->[ $p - 1 ];
            push @pages, [ $n, $p, $hashes->[ $p - 1 ] ];
            $archives_of{ $hashes->[ $p - 1 ] }{$n} = 1;
        }
    }

    # Boilerplate: the archives of a fingerprint and of every fingerprint near it are more than max_common
    my %common;
    for my $fp ( keys %archives_of ) {
        my %archives = map { %{ $archives_of{$_} } } grep { hamming_distance( $fp, $_ ) <= $threshold } keys %archives_of;
        $common{$fp} = 1 if keys %archives > $max_common;
    }

    my ( %pairs, %common_pages );
    $common_pages{ $_->[0] }++ for grep { $common{ $_->[2] } } @pages;
    for my $i ( 0 .. $#pages ) {
        for my $j ( $i + 1 .. $#pages ) {
            my ( $x, $y ) = sort { $a->[0] <=> $b->[0] } @pages[ $i, $j ];
            next if $x->[0] == $y->[0] || $common{ $x->[2] } || $common{ $y->[2] };
            push @{ $pairs{"$x->[0],$y->[0]"} }, "$x->[1],$y->[1]" if hamming_distance( $x->[2], $y->[2] ) <= $threshold;
        }
    }
    return ( { map { $_ => [ sort @{ $pairs{$_} } ] } keys %pairs }, \%common_pages );
}

sub fast_matches {
    my ( $lib, $threshold, $max_common ) = @_;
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
    my ( $relations, $common ) = match_pages( \@fingerprint, \@archive, \@page, $threshold, $max_common );
    my %pairs;
    for my $rel (@$relations) {
        my ( $x, $y, $pa, $pb ) = @$rel;
        $pairs{"$x,$y"} = [ sort map {"$pa->[$_],$pb->[$_]"} 0 .. $#$pa ];
    }
    return ( \%pairs, { map { $_ => $common->[$_] } grep { $common->[$_] } 0 .. $#$common } );
}

# A library with what makes matching hard: re-encoded copies, repeated pages within an archive,
# identical pages across archives, blank pages, and credit pages shared by many archives
{
    my %lib;
    my @credits = random_pages(2);
    $lib{"a$_"} = [ random_pages(4), ( rand() < 0.3 ? @credits : () ), ( rand() < 0.2 ? undef : () ) ] for 1 .. 60;
    for my $i ( 1 .. 20 ) {
        $lib{"copy$i"} = [ map { defined $_ ? flip_bits( $_, int( rand(9) ) ) : undef } @{ $lib{"a$i"} } ];
    }
    $lib{same} = [ @{ $lib{a21} }[ 0 .. 1 ], @{ $lib{a21} }[ 0 .. 1 ] ];    # identical pages, twice in one archive

    for my $threshold ( 0, 1, 3, 6, 8, 11 ) {
        for my $max_common ( 5, 1000 ) {
            my ( $slow_pairs, $slow_common ) = slow_matches( \%lib, $threshold, $max_common );
            my ( $fast_pairs, $fast_common ) = fast_matches( \%lib, $threshold, $max_common );
            is_deeply( $fast_pairs,  $slow_pairs,  "matching pages agree with brute force (threshold $threshold, max_common $max_common)" );
            is_deeply( $fast_common, $slow_common, "boilerplate pages agree with brute force (threshold $threshold, max_common $max_common)" );
        }
    }
}

# Clustered fingerprints: many pages within a few bits of each other, like mostly white pages
{
    my %lib;
    my $base = random_hash();
    $lib{"c$_"} = [ map { flip_bits( $base, int( rand(5) ) ) } 1 .. 3 ] for 1 .. 30;
    my ( $slow_pairs, $slow_common ) = slow_matches( \%lib, 6, 1000 );
    my ( $fast_pairs, $fast_common ) = fast_matches( \%lib, 6, 1000 );
    is_deeply( $fast_pairs, $slow_pairs, "clustered fingerprints agree with brute force" );
}

# A page matching several near-identical pages of the other archive counts once
{
    my @pages  = random_pages(12);
    my @repeat = ( @pages[ 0 .. 9 ] ) x 3;    # 30 pages, each found among the first 10 of the other archive
    is_deeply( pairs( { a => [@pages], b => [@repeat] }, coverage => 80 ), ["a b contained"], "30 pages matching the same 10 aren't covered by them: the other archive is only contained" );
}

# The progress callback is called up to the end
{
    my @calls;
    find_relations( { A => [ random_hash() ], B => [ random_hash() ] }, progress => sub { push @calls, [@_] } );
    ok( @calls && $calls[-1][0] == $calls[-1][1], "progress reports completion" );
}

done_testing();
