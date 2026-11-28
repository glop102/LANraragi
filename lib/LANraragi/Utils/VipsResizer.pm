package LANraragi::Utils::VipsResizer;

use v5.36;

use strict;
use warnings;
use utf8;

use LANraragi::Utils::Vips;
use LANraragi::Utils::Logging qw(get_logger);

sub new {
    my $class = shift;

    my $self = { logger => get_logger( "VIPS", "lanraragi" ), };
    LANraragi::Utils::Vips::init("LANraragi");

    return bless $self, $class;
}

sub resize_page ( $self, $content, $quality, $format ) {
    $self->{logger}->trace("Resizing page");
    my $img = LANraragi::Utils::Vips::resize_to_width( $content, 1064 );

    # Set format to jpeg and quality
    my $buffer = LANraragi::Utils::Vips::write_to_buffer( $img, ".$format", $quality );
    LANraragi::Utils::Vips::unref_image($img);
    return $buffer;
}

sub resize_thumbnail ( $self, $content, $quality, $use_hq, $format ) {
    $self->{logger}->trace("VIPS: Resizing page");
    my $img = LANraragi::Utils::Vips::fit_resize( $content, 500, 1000 );

    my $buffer = LANraragi::Utils::Vips::write_to_buffer( $img, ".$format", $quality );
    LANraragi::Utils::Vips::unref_image($img);
    return $buffer;
}

# Each output pixel of grayscale_pixels averages a block this many pixels wide and high
use constant GRAYSCALE_BLOCK => 32;

# Shrink an image to exactly $width x $height (ignoring aspect ratio) and return its pixels as raw
# 8-bit grayscale bytes, row by row. Dies if the image can't be read.
#
# The image is thumbnailed to GRAYSCALE_BLOCK times the target size first, then each output pixel is
# the exact average of a block. Thumbnailing straight to the final size lets each format's decoder do
# part of the shrinking its own way, so the same page saved as JPEG and WebP could come out far apart.
sub grayscale_pixels ( $self, $content, $width, $height ) {
    my @images;
    my $pixels = eval {
        push @images, LANraragi::Utils::Vips::stretch_resize( $content, $width * GRAYSCALE_BLOCK, $height * GRAYSCALE_BLOCK );
        push @images, LANraragi::Utils::Vips::shrink( $images[-1], GRAYSCALE_BLOCK, GRAYSCALE_BLOCK );
        push @images, LANraragi::Utils::Vips::grayscale( $images[-1] );

        # Drop the alpha channel if there is one
        push @images, LANraragi::Utils::Vips::extract_band( $images[-1], 0 ) if LANraragi::Utils::Vips::bands( $images[-1] ) > 1;

        LANraragi::Utils::Vips::write_to_memory( $images[-1] );
    };
    my $err = $@;
    LANraragi::Utils::Vips::unref_image($_) for @images;
    die $err if $err;
    return $pixels;
}

1;
