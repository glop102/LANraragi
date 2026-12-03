package LANraragi::Model::Duplicates;

# Library-wide duplicate detection using perceptual hashes of every page of each archive.
# The hashing/matching math lives in LANraragi::Utils::Duplicates; this module deals with
# reading archives, caching hashes in Redis, parallelism, progress reporting, scan settings, and
# storing the duplicate and contained pairs found, and the pairs the user marked as not related.

use v5.36;

use strict;
use warnings;

use Config;
use MCE;
use Time::HiRes qw(time);
use Mojo::JSON  qw(encode_json decode_json);
use List::Util  qw(min max);
use Archive::Libarchive::Peek;

use LANraragi::Model::Config;
use LANraragi::Utils::Logging    qw(get_logger);
use LANraragi::Utils::Archive    qw(get_filelist extract_single_file is_cbw);
use LANraragi::Utils::Path       qw(get_archive_path);
use LANraragi::Utils::Resizer    qw(get_resizer);
use LANraragi::Utils::Duplicates qw(
  DHASH_WIDTH DHASH_HEIGHT
  default_settings dhash_from_pixels find_relations groups_from_relations
  serialize_hash_entry parse_hash_entry
);

use constant IS_UNIX => ( $Config{osname} ne 'MSWin32' );

# Keys in the config database
use constant HASHES_KEY     => "LRR_DUPLICATE_HASHES";        # archive id => serialized page hashes
use constant DUPLICATES_KEY => "LRR_DUPLICATE_DUPLICATES";    # set of "idA,idB" (idA lt idB): the last scan's duplicate pairs
use constant CONTAINED_KEY  => "LRR_DUPLICATE_CONTAINED";     # "contained id,containing id" => JSON: the last scan's contained pairs
use constant LASTSCAN_KEY   => "LRR_DUPLICATE_LASTSCAN";      # JSON summary of the last finished scan
use constant OLD_GROUPS_KEY => "LRR_DUPLICATE_GROUPS";        # groups stored by older versions, deleted by the next scan

# Pairs the user marked, by kind of mark: the set of "idA,idB" they're stored in
use constant MARK_KEYS => {
    "not-duplicate" => "LRR_DUPLICATE_NOT_DUPLICATE",
    "not-contained" => "LRR_DUPLICATE_NOT_CONTAINED",    # "contained id,containing id"
};

# The archives among @ids that still exist: { id => 1 }
sub _existing (@ids) {
    my $redis = LANraragi::Model::Config->get_redis;
    my %exists;
    $exists{$_} //= $redis->exists($_) for @ids;
    $redis->quit;
    return { map { $_ => 1 } grep { $exists{$_} } keys %exists };
}

use constant SETTINGS_LIMITS => {
    threshold => [ 0,  10 ],
    coverage  => [ 50, 100 ],
};

# Scan settings from the job's arguments: whole numbers, brought within SETTINGS_LIMITS.
# Anything else gets the default.
sub sanitize_settings (%in) {
    my %out = default_settings();
    for my $key ( keys %out ) {
        next unless ( $in{$key} // "" ) =~ /^\d+$/;
        my ( $min, $max ) = @{ SETTINGS_LIMITS->{$key} };
        $out{$key} = max( $min, min( $max, $in{$key} ) );
    }
    return %out;
}

# Summary of the last finished scan, or undef.
sub get_last_scan () {
    my $redis = LANraragi::Model::Config->get_redis_config;
    my $json  = $redis->get(LASTSCAN_KEY);
    $redis->quit;
    return $json ? decode_json($json) : undef;
}

# Duplicate groups to show: sorted arrayrefs of archive IDs, built from the last scan's duplicate pairs.
# Pairs marked as not duplicates are left out, and so are pairs with an archive deleted since: a group
# is held together by its pairs, so they'd still group archives that were only linked through it.
sub get_groups () {
    my $redis_cfg = LANraragi::Model::Config->get_redis_config;
    my @pairs     = map { [ split /,/ ] } $redis_cfg->sdiff( DUPLICATES_KEY, MARK_KEYS->{"not-duplicate"} );
    $redis_cfg->quit;

    my $exists = _existing( map { @$_ } @pairs );
    return groups_from_relations( [ grep { $exists->{ $_->[0] } && $exists->{ $_->[1] } } @pairs ] );
}

# Contained pairs to show, sorted: the last scan's (see find_relations) without the ones marked as not
# contained or with an archive deleted since.
sub get_contained () {
    my $redis_cfg = LANraragi::Model::Config->get_redis_config;
    my %stored    = $redis_cfg->hgetall(CONTAINED_KEY);
    delete @stored{ $redis_cfg->smembers( MARK_KEYS->{"not-contained"} ) };
    $redis_cfg->quit;

    my $exists = _existing( map { split /,/ } keys %stored );
    my @contained;
    for my $key ( sort keys %stored ) {
        my ( $id, $parent ) = split /,/, $key;
        push @contained, { a => $id, b => $parent, %{ decode_json( $stored{$key} ) } } if $exists->{$id} && $exists->{$parent};
    }
    return \@contained;
}

# The stored contained pair of $id in $parent (see find_relations), or undef.
sub get_contained_pair ( $id, $parent ) {
    my $redis = LANraragi::Model::Config->get_redis_config;
    my $json  = $redis->hget( CONTAINED_KEY, "$id,$parent" );
    $redis->quit;
    return $json ? decode_json($json) : undef;
}

# Forget the last scan's results. Page hashes and marked pairs are kept.
sub clear_results () {
    my $redis = LANraragi::Model::Config->get_redis_config;
    $redis->del( DUPLICATES_KEY, CONTAINED_KEY, OLD_GROUPS_KEY );
    $redis->quit;
}

# Store a scan's duplicate and contained pairs (from find_relations), replacing the previous ones in one
# transaction, and drop the groups of older versions.
sub _save_results ( $redis_cfg, $duplicates, $contained ) {
    $redis_cfg->multi;
    $redis_cfg->del( DUPLICATES_KEY, CONTAINED_KEY, OLD_GROUPS_KEY );
    $redis_cfg->sadd( DUPLICATES_KEY, map { join( ",", @$_ ) } @$duplicates ) if @$duplicates;
    for my $rel (@$contained) {
        my %stored = %$rel;
        my $key    = join( ",", delete @stored{qw(a b)} );
        $redis_cfg->hset( CONTAINED_KEY, $key, encode_json( \%stored ) );
    }
    $redis_cfg->exec;
}

# What a mark of $id against $other is stored as. Duplicates go both ways, so their pair is sorted.
sub _mark ( $kind, $id, $other ) {
    return join( ",", $kind eq "not-duplicate" ? sort( $id, $other ) : ( $id, $other ) );
}

# Mark $id as not a duplicate of each of @others, or as not contained in them ($kind is a key of
# MARK_KEYS). Scans still find the pairs, but they're left out of the results until the mark is undone.
# An archive marked as not contained in another can still be listed in others, and as a duplicate.
sub mark ( $kind, $id, @others ) {
    my $redis = LANraragi::Model::Config->get_redis_config;
    $redis->sadd( MARK_KEYS->{$kind}, map { _mark( $kind, $id, $_ ) } @others );
    $redis->quit;
}

sub unmark ( $kind, $id, @others ) {
    my $redis = LANraragi::Model::Config->get_redis_config;
    $redis->srem( MARK_KEYS->{$kind}, map { _mark( $kind, $id, $_ ) } @others );
    $redis->quit;
}

# The marked pairs of a kind, as [ idA, idB ], sorted.
sub get_marks ($kind) {
    my $redis = LANraragi::Model::Config->get_redis_config;
    my @marks = sort $redis->smembers( MARK_KEYS->{$kind} );
    $redis->quit;
    return [ map { [ split /,/ ] } @marks ];
}

# Hash every page of an archive. Returns the serialized entry to store.
sub hash_archive ( $redis, $id ) {

    my $logger   = get_logger( "Duplicates", "lanraragi" );
    my $file     = get_archive_path( $redis, $id );
    my @filelist = get_filelist( $file, $id );

    # CBW pages are downloaded from remote servers: they're left out rather than hammering those
    return serialize_hash_entry( scalar @filelist, (undef) x @filelist ) if is_cbw($file);

    # undef for pages that are blank or can't be read
    my $hash_page = sub ( $data, $name ) {
        my $hash = eval { dhash_from_pixels( get_resizer()->grayscale_pixels( $data, DHASH_WIDTH, DHASH_HEIGHT ) ) };
        $logger->debug("Couldn't hash page $name of $id: $@") if $@;
        return $hash;
    };

    my @hashes;
    if ( LANraragi::Utils::Archive::is_pdf($file) ) {

        # PDF pages are rendered one by one
        @hashes = map { $hash_page->( extract_single_file( $file, $_ ), $_ ) } @filelist;

    } else {

        # Read the whole archive in a single pass: extracting pages one at a time would
        # re-read the archive from the start for every page, which is very slow for solid RAR/7z.
        my %position;
        @position{@filelist} = ( 0 .. $#filelist );
        @hashes = (undef) x @filelist;

        Archive::Libarchive::Peek->new( filename => $file )->iterate(
            sub ( $path, $content, $entry ) {
                my $i = $position{$path};
                $hashes[$i] = $hash_page->( $content, $path ) if defined $i;
            }
        );
    }

    return serialize_hash_entry( scalar @filelist, @hashes );
}

# Hash an archive and store its entry. Returns an error message if the archive couldn't be read.
# Opens its own connections: it runs in forked workers.
sub _hash_and_store ($id) {
    my $redis = LANraragi::Model::Config->get_redis;
    my $entry = eval { hash_archive( $redis, $id ) };
    my $error = $@;
    $redis->quit;
    return $error || "Unknown error" unless defined $entry;

    my $redis_cfg = LANraragi::Model::Config->get_redis_config;
    $redis_cfg->hset( HASHES_KEY, $id, $entry );
    $redis_cfg->quit;
    return "";
}

# Run a full scan with the given settings (see sanitize_settings), and replace the stored pairs
# and the summary of the last scan. $job is the Minion job, which gets the scan's progress as notes.
sub scan ( $job, %settings ) {

    my $logger = get_logger( "Duplicates", "lanraragi" );
    my %s      = sanitize_settings(%settings);
    my $start  = time;

    $logger->info("Starting duplicate scan (threshold $s{threshold}, $s{coverage}% coverage)");

    # Work out which archives need (re)hashing
    my $redis     = LANraragi::Model::Config->get_redis;
    my $redis_cfg = LANraragi::Model::Config->get_redis_config;
    my @ids       = $redis->keys('????????????????????????????????????????');
    my %existing  = $redis_cfg->hgetall(HASHES_KEY);
    my %alive     = map { $_ => 1 } @ids;

    my @stale = grep { !$alive{$_} } keys %existing;
    $redis_cfg->hdel( HASHES_KEY, @stale ) if @stale;

    # An entry is reused if it has the archive's current page count (when that's known)
    my @todo;
    for my $id (@ids) {
        my ($stored) = parse_hash_entry( $existing{$id} );
        my $pagecount = $redis->hget( $id, "pagecount" );
        push @todo, $id unless defined $stored && ( !$pagecount || $pagecount == $stored );
    }

    # Don't carry these connections into forked workers
    $redis->quit;
    $redis_cfg->quit;

    # Phase 1: hash pages
    my ( $done, $failed ) = ( 0, 0 );
    $job->note( phase => "hashing", processed => 0, total => scalar @todo, failed => 0 );

    my $on_result = sub ( $id, $error ) {
        $done++;
        if ($error) {
            $failed++;
            $logger->warn("Couldn't hash archive $id for duplicate detection: $error");
        }
        $job->note( processed => $done, failed => $failed );
    };

    if ( @todo && IS_UNIX ) {

        # Don't process images in this process before forking the workers: a forked copy inherits libvips'
        # thread pool state but not its threads, and hangs on its first image. vips_init alone is fine.
        my $mce = MCE->new(
            max_workers => 'auto',
            chunk_size  => 1,
            user_func   => sub ( $mce, $chunk, $chunk_id ) {
                MCE->gather( $chunk->[0], _hash_and_store( $chunk->[0] ) );
            },

            # Runs in the manager process, which owns the Minion job
            gather => $on_result,
        );
        $mce->process( \@todo );
        $mce->shutdown;
    } else {

        # libarchive does not support threading on Windows
        $on_result->( $_, _hash_and_store($_) ) for @todo;
    }

    # Phase 2: compare
    $redis_cfg = LANraragi::Model::Config->get_redis_config;
    my %entries = $redis_cfg->hgetall(HASHES_KEY);

    my %hashes_by_id;
    my $no_usable_pages = 0;
    for my $id ( keys %entries ) {
        my ( undef, @hashes ) = parse_hash_entry( $entries{$id} );
        $no_usable_pages++ unless grep { defined } @hashes;
        $hashes_by_id{$id} = \@hashes;
    }

    $job->note( phase => "comparing", processed => 0, total => 0 );
    my ( $duplicates, $contained ) = find_relations(
        \%hashes_by_id, %s,
        progress => sub ( $done, $total ) {
            $job->note( processed => $done, total => $total );
        }
    );

    # Phase 3: save results, replacing the previous scan's
    _save_results( $redis_cfg, $duplicates, $contained );

    my %summary = (
        finished_at       => time,
        duration          => sprintf( "%.1f", time - $start ),
        archives_hashed   => @todo - $failed,
        archives_failed   => $failed,
        archives_no_pages => $no_usable_pages,
    );
    $redis_cfg->set( LASTSCAN_KEY, encode_json( \%summary ) );
    $redis_cfg->quit;

    $logger->info( sprintf "Duplicate scan done in %.1fs: %d duplicate and %d contained pairs from %d archives (%d read, %d of them failed)",
        time - $start, scalar @$duplicates, scalar @$contained, scalar @ids, scalar @todo, $failed );
}

1;
