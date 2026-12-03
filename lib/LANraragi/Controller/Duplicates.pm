package LANraragi::Controller::Duplicates;
use Mojo::Base 'Mojolicious::Controller', -signatures;
use utf8;
use POSIX qw(strftime);

use LANraragi::Utils::Redis    qw(redis_decode);
use LANraragi::Utils::Generic  qw(generate_themes_header);
use LANraragi::Model::Duplicates;

# Build the duplicates page: settings, the last scan's summary, its duplicate groups
# and the pairs the user marked as not duplicates.
sub index ($self) {

    if ( $self->req->param('delete') ) {
        $self->LRR_LOGGER->debug("Cleared all detected duplicates!");
        LANraragi::Model::Duplicates::clear_results();
    }

    my $redis = $self->LRR_CONF->get_redis;

    # What the page shows of an archive. One that's gone only has its ID.
    my $archive = sub ($id) {
        my %arc = $redis->hgetall($id);
        return { arcid => $id, title => $id } unless %arc;

        $arc{$_} = redis_decode( $arc{$_} ) for qw(name title tags);
        $arc{arcid} = $id;
        if ( $arc{tags} =~ /date_added:(\d+)/ ) {
            $arc{date_added} = strftime( "%Y-%m-%d %H:%M:%S", localtime($1) );
        }
        return \%arc;
    };

    my @duplicates    = map { [ map { $archive->($_) } @$_ ] } @{ LANraragi::Model::Duplicates::get_groups() };
    my @not_duplicate = map { [ map { $archive->($_) } @$_ ] } @{ LANraragi::Model::Duplicates::get_marks("not-duplicate") };

    $redis->quit();

    my $last_scan = LANraragi::Model::Duplicates::get_last_scan();
    if ($last_scan) {
        $last_scan->{finished_at_str} = strftime( "%Y-%m-%d %H:%M:%S", localtime( $last_scan->{finished_at} ) );
    }

    $self->render(
        template      => "duplicates",
        title         => $self->LRR_CONF->get_htmltitle,
        duplicates    => \@duplicates,
        not_duplicate => \@not_duplicate,
        last_scan     => $last_scan,
        defaults      => { LANraragi::Utils::Duplicates::default_settings() },
        csshead       => generate_themes_header($self)
    );
}

# Mark archive "a" against each archive "b", or undo those marks (the route says which, and the kind of mark).
sub mark ($self) {
    my ( $id, @others ) = ( $self->req->param('a'), @{ $self->req->every_param('b') } );

    # IDs end up in the page as they are
    return $self->render( json => { success => 0, error => "No valid archive pair given." } )
      if !@others || grep { !defined || !/^[0-9a-f]{40}$/ } $id, @others;

    my ( $kind, $undo ) = ( $self->stash('kind'), $self->stash('undo') );
    if   ($undo) { LANraragi::Model::Duplicates::unmark( $kind, $id, @others ) }
    else         { LANraragi::Model::Duplicates::mark( $kind, $id, @others ) }

    $self->LRR_LOGGER->info( "Duplicate detection: " . ( $undo ? "undid" : "marked" ) . " $kind for $id and @others" );
    $self->render( json => { success => 1 } );
}

1;
