use strict;
use warnings;
use v5.36;

# Checks for a resizer's grayscale_pixels, shared by VipsResizer.t and ImageMagickResizer.t.

use Test::More;
use Image::Magick;

sub encode_image ( $img, $magick, $quality = 90, $depth = 8 ) {
    my $copy = $img->Clone;
    $copy->Set( magick => $magick, quality => $quality, depth => $depth );
    return ( $copy->ImageToBlob )[0];
}

sub max_difference ( $x, $y ) {
    my @x = unpack( 'C*', $x );
    my @y = unpack( 'C*', $y );
    my $max = 0;
    for ( 0 .. $#x ) { my $d = abs( $x[$_] - $y[$_] ); $max = $d if $d > $max }
    return $max;
}

sub test_grayscale_pixels ($resizer) {

    # Left half black, right half white
    my $page = Image::Magick->new( size => '800x600' );
    $page->Read('xc:white');
    $page->Draw( primitive => 'rectangle', points => '0,0 399,599', fill => 'black' );

    my $pixels = $resizer->grayscale_pixels( encode_image( $page, 'png' ), 4, 3 );
    is( length($pixels), 12, "one byte per pixel" );
    my @rows = map { [ unpack( 'C*', substr( $pixels, $_ * 4, 4 ) ) ] } 0 .. 2;
    ok( ( !grep { $_->[0] > 10 || $_->[1] > 10 || $_->[2] < 245 || $_->[3] < 245 } @rows ), "keeps the layout, row by row" );

    # A color page with alpha still comes out as one band
    my $rgba = Image::Magick->new( size => '300x200' );
    $rgba->Read('xc:rgba(200,30,30,0.5)');
    is( length( $resizer->grayscale_pixels( encode_image( $rgba, 'png' ), 9, 8 ) ), 72, "alpha channel is dropped" );

    # Saturated red is gray 127 (luminance in linear light), not 54 (weighted gamma-encoded values)
    my $red = Image::Magick->new( size => '200x200' );
    $red->Read('xc:#ff0000');
    my $red_gray = unpack( 'C', $resizer->grayscale_pixels( encode_image( $red, 'png' ), 1, 1 ) );
    cmp_ok( abs( $red_gray - 127 ), '<=', 1, "saturated red comes out as gray 127" );

    # The same page saved in different formats and bit depths gives (almost) the same pixels
    my $gradient = Image::Magick->new( size => '1200x1700' );
    $gradient->Read('gradient:#203060-#e0c080');
    $gradient->Draw( primitive => 'ellipse', points => '400,500 300,400 0,360', fill => '#a03020' );
    my $ref = $resizer->grayscale_pixels( encode_image( $gradient, 'png' ), 9, 8 );

    my $png16 = $resizer->grayscale_pixels( encode_image( $gradient, 'png', 90, 16 ), 9, 8 );
    cmp_ok( max_difference( $ref, $png16 ), '<=', 1, "16-bit PNG comes out as the same 8-bit values" );

    for my $format (qw(jpg webp)) {
        my $got = $resizer->grayscale_pixels( encode_image( $gradient, $format, 80 ), 9, 8 );
        cmp_ok( max_difference( $ref, $got ), '<=', 8, "$format pixels stay close to PNG" );
    }

    eval { $resizer->grayscale_pixels( "not an image", 9, 8 ) };
    ok( $@, "unreadable data dies" );
}

1;
