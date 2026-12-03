package LANraragi::Controller::Duplicates;
use Mojo::Base 'Mojolicious::Controller', -signatures;
use utf8;
use POSIX qw(strftime);
use List::Util qw(uniq);

use LANraragi::Utils::Redis    qw(redis_decode);
use LANraragi::Utils::Generic  qw(generate_themes_header);
use LANraragi::Model::Duplicates;

# Build the duplicates page: settings, the last scan's summary, the number of results in each tab, and the
# results of one tab (the "tab" parameter): duplicate groups or contained archives, with the pairs the
# user marked in it. Only that tab's archives are loaded and rendered.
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

    my $groups    = LANraragi::Model::Duplicates::get_groups();
    my $contained = LANraragi::Model::Duplicates::get_contained();
    my %counts    = ( duplicates => scalar @$groups, contained => scalar uniq( map { $_->{a} } @$contained ) );

    # The tab to show: the one asked for, or the first one with results
    my $tab = $self->req->param('tab') // "";
    $tab = $counts{contained} && !$counts{duplicates} ? "contained" : "duplicates" unless exists $counts{$tab};

    # The tab's results, and the pairs the user marked in it
    my %results;
    if   ( $tab eq "duplicates" ) { $results{duplicates} = [ map { [ map { $archive->($_) } @$_ ] } @$groups ] }
    else                          { $results{parents}    = _parents( $contained, $archive ) }
    my $mark_kind = $tab eq "duplicates" ? "not-duplicate" : "not-contained";
    my @marked    = map { [ map { $archive->($_) } @$_ ] } @{ LANraragi::Model::Duplicates::get_marks($mark_kind) };

    $redis->quit();

    my $last_scan = LANraragi::Model::Duplicates::get_last_scan();
    if ($last_scan) {
        $last_scan->{finished_at_str} = strftime( "%Y-%m-%d %H:%M:%S", localtime( $last_scan->{finished_at} ) );
    }

    $self->render(
        template    => "duplicates",
        title       => $self->LRR_CONF->get_htmltitle,
        tab         => $tab,
        counts      => \%counts,
        has_results => $counts{duplicates} || $counts{contained},
        %results,
        mark_kind   => $mark_kind,
        marked      => \@marked,
        last_scan   => $last_scan,
        defaults    => { LANraragi::Utils::Duplicates::default_settings() },
        csshead     => generate_themes_header($self)
    );
}

# The Contained tab: each archive that others are contained in (a "parent") with the archives contained in
# it, both sorted by title.
sub _parents ( $contained, $archive ) {
    my %parents;
    for my $rel (@$contained) {
        my $parent = $parents{ $rel->{b} } //= { archive => $archive->( $rel->{b} ), children => [] };
        push @{ $parent->{children} }, { archive => $archive->( $rel->{a} ), matched => $rel->{matched}, usable => $rel->{usable} };
    }

    my $by_title = sub { sort { lc $a->{archive}{title} cmp lc $b->{archive}{title} } @_ };
    $_->{children} = [ $by_title->( @{ $_->{children} } ) ] for values %parents;
    return [ $by_title->( values %parents ) ];
}

# The matching pages of archive "a" and archive "b" it's contained in, for the compare view:
# pairs => [ [ page of a, page of b ], ... ]
sub compare ($self) {
    my $pair = LANraragi::Model::Duplicates::get_contained_pair( $self->req->param('a') // "", $self->req->param('b') // "" );
    return $self->render( json => { success => 0, error => "These archives aren't a contained pair of the last scan." } ) unless $pair;
    $self->render( json => { success => 1, pairs => $pair->{pairs} } );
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
