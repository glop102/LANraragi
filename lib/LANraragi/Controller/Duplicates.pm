package LANraragi::Controller::Duplicates;
use Mojo::Base 'Mojolicious::Controller', -signatures;
use utf8;
use POSIX qw(strftime);

use LANraragi::Utils::Redis    qw(redis_decode);
use LANraragi::Utils::Generic  qw(generate_themes_header);
use LANraragi::Model::Duplicates;

# Build the duplicates page: settings, the last scan's summary, its duplicate groups
# and the pairs the user chose to ignore.
sub index ($self) {

    if ( $self->req->param('delete') ) {
        $self->LRR_LOGGER->debug("Cleared all detected duplicates!");
        LANraragi::Model::Duplicates::clear_results();
    }

    my $redis = $self->LRR_CONF->get_redis;

    # What the page shows of an archive
    my $archive = sub ($id) {
        my %arc = $redis->hgetall($id);
        $arc{$_} = redis_decode( $arc{$_} ) for qw(name title tags);
        $arc{arcid} = $id;
        if ( $arc{tags} =~ /date_added:(\d+)/ ) {
            $arc{date_added} = strftime( "%Y-%m-%d %H:%M:%S", localtime($1) );
        }
        return \%arc;
    };

    my @duplicates = map { [ map { $archive->($_) } @$_ ] } @{ LANraragi::Model::Duplicates::get_groups() };
    my @ignored    = map { [ map { $archive->($_) } @$_ ] } @{ LANraragi::Model::Duplicates::get_ignored() };

    $redis->quit();

    # Sort the groups by the title of their first archive
    @duplicates = sort { lc $a->[0]{title} cmp lc $b->[0]{title} } @duplicates;

    my $last_scan = LANraragi::Model::Duplicates::get_last_scan();
    if ($last_scan) {
        $last_scan->{finished_at_str} = strftime( "%Y-%m-%d %H:%M:%S", localtime( $last_scan->{finished_at} ) );
    }

    $self->render(
        template   => "duplicates",
        title      => $self->LRR_CONF->get_htmltitle,
        duplicates => \@duplicates,
        ignored    => \@ignored,
        last_scan  => $last_scan,
        defaults   => { LANraragi::Utils::Duplicates::default_settings() },
        csshead    => generate_themes_header($self)
    );
}

# Ignore the pairs of archive "a" with each archive "b", or stop ignoring them (the route says which).
sub ignore ($self) {
    my ( $id, @others ) = ( $self->req->param('a'), @{ $self->req->every_param('b') } );

    # IDs end up in the page as they are
    return $self->render( json => { success => 0, error => "No valid archive pair given." } )
      if !@others || grep { !defined || !/^[0-9a-f]{40}$/ } $id, @others;

    my $undo = $self->stash('undo');
    if   ($undo) { LANraragi::Model::Duplicates::unignore( $id, @others ) }
    else         { LANraragi::Model::Duplicates::ignore( $id, @others ) }

    $self->LRR_LOGGER->info( "Duplicate detection: " . ( $undo ? "stopped ignoring" : "ignoring" ) . " the pairs of $id with @others" );
    $self->render( json => { success => 1 } );
}

1;
