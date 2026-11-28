package LANraragi::Utils::ImageMagickResizer;

use v5.36;
use experimental 'try';

use strict;
use warnings;
use utf8;

use LANraragi::Utils::Logging qw(get_logger);

sub new {
    my $class = shift;

    my $self = {
        logger => get_logger("ImageMagick", "lanraragi"),
    };

    return bless $self, $class;
}

sub resize_page($self, $content, $quality, $format) {
    my $img = undef;

    no warnings 'experimental::try';

    $self->{logger}->trace("ImageMagick resize_page");

    try {
        require Image::Magick;
        $img = Image::Magick->new;

        # For JPEG, the size option (or jpeg:size option) provides a hint to the JPEG decoder
        # that it can reduce the size on-the-fly during decoding. This saves memory because
        # it never has to allocate memory for the full-sized image
        $img->Set( option => 'jpeg:size=1064x' );

        $img->BlobToImage($content);

        my ( $origw, $origh ) = $img->Get( 'width', 'height' );
        if ( $origw > 1064 ) {
            $img->Resize( geometry => '1064x' );
        }

        # Set format to jpeg and quality
        return $img->ImageToBlob(magick => $format, quality => $quality);
    } catch ($e) {

        # Magick is unavailable, do nothing
        $self->{logger}->debug("ImageMagick is not available , skipping image resizing: $e");
    } finally {
        if (defined($img)) {
            undef $img;
        }
    }
}

sub resize_thumbnail($self, $content, $quality, $use_hq, $format) {

    $self->{logger}->trace("ImageMagick resize_thumbnail");

    no warnings 'experimental::try';
    my $img = undef;
    my $frame = undef;
    try {
        require Image::Magick;
        $img = Image::Magick->new;

        # For JPEG, the size option (or jpeg:size option) provides a hint to the JPEG decoder
        # that it can reduce the size on-the-fly during decoding. This saves memory because
        # it never has to allocate memory for the full-sized image
        if ( $format eq 'jpg' ) {
            $img->Set( option => 'jpeg:size=500x' );
        }

        $img->BlobToImage($content);

        # Only use the first frame (relevant for animated gif/webp/whatever)
        $frame = $img->[0];

        # The "-scale" resize operator is a simplified, faster form of the resize command.
        if ($use_hq) {
            $frame->Scale( geometry => '500x1000' );
        } else {    # Sample is very fast due to not applying filters.
            $frame->Sample( geometry => '500x1000' );
        }

        # Set format to jpeg and quality
        return $frame->ImageToBlob(magick => $format, quality => $quality);
    } catch ($e) {

        # Magick is unavailable, do nothing
        $self->{logger}->debug("ImageMagick is not available , skipping image resizing: $e");
    } finally {
        if (defined($img)) {
            undef $img;
        }
        if (defined($frame)) {
            undef $frame;
        }
    }
}

# Shrink an image to exactly $width x $height (ignoring aspect ratio) and return its pixels as raw
# 8-bit grayscale bytes, row by row. Dies if the image can't be read.
sub grayscale_pixels ( $self, $content, $width, $height ) {
    require Image::Magick;
    my $img = Image::Magick->new;

    # Lets libjpeg decode JPEGs at up to 1/8 scale instead of full size. Other formats ignore it.
    $img->Set( option => "jpeg:size=${width}x${height}" );

    # ImageMagick returns errors as strings, codes 400 and up being errors rather than warnings
    my $err = $img->BlobToImage($content);
    die "ImageMagick couldn't read image: $err\n" if "$err" =~ /(\d+)/ && $1 >= 400;
    $#$img = 0;    # first frame only

    # Box: each output pixel is the plain average of its block of the page, like the libvips resizer
    $err = $img->Resize( geometry => "${width}x${height}!", filter => "Box" );
    die "ImageMagick couldn't resize image: $err\n" if "$err";

    # Match libvips color conversion: convert to linear, make grayscale, then
    # "Gray" for more accurate sRGB rounding
    $img->Colorspace( colorspace => "LinearGray" );
    $img->Colorspace( colorspace => "Gray" );

    return ( $img->ImageToBlob( magick => 'GRAY', depth => 8 ) )[0];
}

1;
