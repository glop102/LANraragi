#!/usr/bin/env perl

# Generates the archives used by the duplicate detection browser test (tests/ui/duplicates.py).
# Usage: make-fixtures.pl <output directory>
#
# Pages are random shapes drawn from a fixed seed, so the output is the same on every run.
# Expected results with the default settings (6 bits, 3 matching pages, 80% coverage):
#
#   duplicate  Series Vol.1 <-> Series Vol.1 (rescan)
#   contained  Series Ch.1 (pages 1-20) and Series Ch.2 (pages 21-35) in both copies of Vol.1,
#              Series Ch.2 in Monthly Anthology (pages 21-35)
#   nothing    Unrelated Book, Same Cover Only (shares a single page), Mostly Blank (blank pages only)
#
# Plus a chain of archives sharing overlapping runs of 18 pages: Chain A (pages 1-10), B (1-12), C (3-14),
# D (5-16) and E (7-18). Each one is a duplicate of the next, but not of the ones further along, so they
# form one group that splits when C leaves it:
#
#   duplicate  A <-> B, B <-> C, C <-> D, D <-> E
#   contained  A in C (8 of its 10 pages)
#
# Partial overlaps (Monthly Anthology with Vol.1, A with D...) aren't reported.

use v5.36;
use strict;
use warnings;

use Image::Magick;
use Archive::Zip qw(:ERROR_CODES :CONSTANTS);

my $out = shift or die "Usage: $0 <output directory>\n";
mkdir $out unless -d $out;
srand(20261126);

sub page {
    my $img = Image::Magick->new( size => '300x420' );
    $img->Read( 'gradient:' . color() . '-' . color() );
    for ( 1 .. 25 ) {
        my ( $x, $y, $w, $h ) = ( int( rand(300) ), int( rand(420) ), 20 + int( rand(120) ), 20 + int( rand(160) ) );
        $img->Draw(
            primitive => rand() < 0.5 ? 'rectangle' : 'ellipse',
            points    => rand() < 0.5 ? "$x,$y " . ( $x + $w ) . "," . ( $y + $h ) : "$x,$y $w,$h 0,360",
            fill      => color(),
        );
    }
    return $img;
}

sub color { return sprintf( "#%02x%02x%02x", map { int( rand(256) ) } 1 .. 3 ) }

sub jpeg ( $img, $quality, $geometry = undef ) {
    my $copy = $img->Clone;
    $copy->Resize( geometry => $geometry ) if $geometry;
    $copy->Set( magick => 'jpg', quality => $quality );
    return ( $copy->ImageToBlob )[0];
}

sub write_zip ( $name, @pages ) {
    my $zip = Archive::Zip->new;
    my $n   = 1;
    for my $data (@pages) {
        my $member = $zip->addString( $data, sprintf( "%03d.jpg", $n++ ) );
        $member->desiredCompressionMethod(COMPRESSION_STORED);
        $member->setLastModFileDateTimeFromUnix(1_000_000_000);    # fixed, for reproducible output
    }
    $zip->writeToFileNamed("$out/$name.zip") == AZ_OK or die "Couldn't write $name.zip\n";
    say "$name.zip: " . scalar(@pages) . " pages";
}

my @book  = map { page() } 1 .. 60;
my @other = map { page() } 1 .. 40;
my $white = Image::Magick->new( size => '300x420' );
$white->Read('xc:white');

write_zip( "Series Vol.1",          map { jpeg( $_, 85 ) } @book );
write_zip( "Series Vol.1 (rescan)", map { jpeg( $_, 40, '200x280' ) } @book );
write_zip( "Series Ch.1",           map { jpeg( $_, 75 ) } @book[ 0 .. 19 ] );
write_zip( "Series Ch.2",           map { jpeg( $_, 70 ) } @book[ 20 .. 34 ] );
write_zip( "Monthly Anthology",     map { jpeg( $_, 80 ) } @other[ 0 .. 19 ], @book[ 20 .. 34 ], @other[ 20 .. 39 ] );
write_zip( "Unrelated Book",        map { jpeg( page(), 85 ) } 1 .. 30 );
write_zip( "Same Cover Only",       jpeg( $book[0], 85 ), map { jpeg( page(), 85 ) } 1 .. 10 );
write_zip( "Mostly Blank",          ( map { jpeg( $white, 85 ) } 1 .. 8 ), map { jpeg( page(), 85 ) } 1 .. 2 );

# Created last, so the archives above stay the same
my @chain = map { page() } 1 .. 18;
write_zip( "Chain A", map { jpeg( $_, 85 ) } @chain[ 0 .. 9 ] );
write_zip( "Chain B", map { jpeg( $_, 80 ) } @chain[ 0 .. 11 ] );
write_zip( "Chain C", map { jpeg( $_, 75 ) } @chain[ 2 .. 13 ] );
write_zip( "Chain D", map { jpeg( $_, 70 ) } @chain[ 4 .. 15 ] );
write_zip( "Chain E", map { jpeg( $_, 65 ) } @chain[ 6 .. 17 ] );
