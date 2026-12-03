use strict;
use warnings;
use utf8;

# How duplicate detection results and marked pairs are stored.

use Test::More;
use Mojo::JSON qw(encode_json decode_json);

use LANraragi::Model::Config;
use LANraragi::Model::Duplicates;

# Minimal in-memory stand-in for the config database, and for the archives in the main one
my ( %db, %deleted );

package FakeRedis {
    sub new     { return bless {}, shift }
    sub quit    { 1 }
    sub multi   { 1 }
    sub exec    { 1 }
    sub del     { my $self = shift; delete @db{@_} }
    sub hset    { $db{ $_[1] }{ $_[2] } = $_[3] }
    sub hgetall { %{ $db{ $_[1] } // {} } }
    sub sadd    { my ( $self, $key, @members ) = @_; $db{$key}{$_} = 1 for @members }
    sub srem    { my ( $self, $key, @members ) = @_; delete @{ $db{$key} }{@members} }
    sub sdiff   { my ( $self, $key, $without ) = @_; grep { !$db{$without}{$_} } keys %{ $db{$key} // {} } }
    sub smembers { keys %{ $db{ $_[1] } // {} } }
    sub exists  { !$deleted{ $_[1] } }
}

no warnings 'redefine';
*LANraragi::Model::Config::get_redis_config = sub { FakeRedis->new };
*LANraragi::Model::Config::get_redis        = sub { FakeRedis->new };
use warnings 'redefine';

my $redis = FakeRedis->new;
my ( $A, $B, $C, $D ) = map { $_ x 40 } qw(a b c d);

sub save   { LANraragi::Model::Duplicates::_save_results( $redis, [@_], [] ) }
sub groups { LANraragi::Model::Duplicates::get_groups() }
sub marks  { LANraragi::Model::Duplicates::get_marks("not-duplicate") }

# A scan stores its pairs, and drops the groups older versions stored
{
    $redis->hset( "LRR_DUPLICATE_GROUPS", "dupgp_old", encode_json( [ $C, $D ] ) );
    is_deeply( groups(), [], "groups stored by older versions aren't shown" );

    save( [ $A, $B ], [ $B, $C ] );
    is_deeply( groups(), [ [ $A, $B, $C ] ], "groups built from the pairs" );
    ok( !$db{LRR_DUPLICATE_GROUPS}, "groups of older versions are deleted" );

    save( [ $C, $D ] );
    is_deeply( groups(), [ [ $C, $D ] ], "a new scan replaces the pairs" );

    save();
    is_deeply( groups(), [], "a scan finding nothing leaves no groups" );
}

# Marking: filters the groups right away, and undoing brings the pair back
{
    %db = ();
    save( [ $A, $B ], [ $B, $C ] );

    LANraragi::Model::Duplicates::mark( "not-duplicate", $C, $B );
    is_deeply( marks(),  [ [ $B, $C ] ], "a marked pair is stored in ID order" );
    is_deeply( groups(), [ [ $A, $B ] ], "and no longer links the group" );

    LANraragi::Model::Duplicates::mark( "not-duplicate", $B, $A, $C );
    is_deeply( marks(),  [ [ $A, $B ], [ $B, $C ] ], "marking against several archives, one of them again" );
    is_deeply( groups(), [],                           "no group left" );

    save( [ $A, $B ], [ $B, $C ] );
    is_deeply( groups(), [], "a new scan finding the pairs again doesn't bring them back" );

    LANraragi::Model::Duplicates::unmark( "not-duplicate", $C, $B );
    is_deeply( marks(),  [ [ $A, $B ] ], "undoing removes the mark" );
    is_deeply( groups(), [ [ $B, $C ] ], "and the pair shows up again without a scan" );
}

# Clearing results keeps the marks
{
    %db = ();
    save( [ $A, $B ] );
    LANraragi::Model::Duplicates::mark( "not-duplicate", $C, $D );
    LANraragi::Model::Duplicates::clear_results();

    is_deeply( groups(), [],             "no groups after clearing" );
    is_deeply( marks(),  [ [ $C, $D ] ], "marks are kept" );
}

# An archive deleted since the scan no longer holds its group together
{
    %db = ();
    save( [ $A, $B ], [ $B, $C ], [ $C, $D ], [ $A, $D ] );
    $deleted{$B} = 1;
    is_deeply( groups(), [ [ $A, $C, $D ] ], "a group still linked without the deleted archive stays whole" );

    $deleted{$D} = 1;
    is_deeply( groups(), [], "archives only linked through deleted ones aren't grouped" );
    %deleted = ();
}

# Contained pairs: stored in their own key, marked per pair and direction, never grouped
{
    %db = ();
    my $in        = sub { my ( $x, $y ) = @_; return { a => $x, b => $y, usable => 2, matched => 2, pairs => [ [ 1, 5 ], [ 2, 6 ] ] } };
    my $contained = sub { [ map {"$_->{a},$_->{b}"} @{ LANraragi::Model::Duplicates::get_contained() } ] };

    LANraragi::Model::Duplicates::_save_results( $redis, [ [ $A, $B ] ], [ $in->( $C, $A ), $in->( $C, $B ), $in->( $D, $A ) ] );
    is_deeply( $contained->(), [ "$C,$A", "$C,$B", "$D,$A" ], "contained pairs are listed with the contained archive first" );
    is_deeply( LANraragi::Model::Duplicates::get_contained()->[0], $in->( $C, $A ), "with their matching pages" );
    is_deeply( decode_json( $db{LRR_DUPLICATE_CONTAINED}{"$C,$A"} ), { usable => 2, matched => 2, pairs => [ [ 1, 5 ], [ 2, 6 ] ] }, "stored under both IDs" );
    is_deeply( groups(), [ [ $A, $B ] ], "and don't join duplicate groups" );

    LANraragi::Model::Duplicates::mark( "not-contained", $C, $A );
    is_deeply( LANraragi::Model::Duplicates::get_marks("not-contained"), [ [ $C, $A ] ], "a pair marked as not contained keeps its direction" );
    is_deeply( $contained->(), [ "$C,$B", "$D,$A" ], "it's left out, the archive is still in its other parent" );

    LANraragi::Model::Duplicates::mark( "not-duplicate", $D, $A );
    is_deeply( $contained->(), [ "$C,$B", "$D,$A" ], "marking as not duplicates doesn't hide contained pairs" );

    $deleted{$B} = 1;
    is_deeply( $contained->(), ["$D,$A"], "pairs with a deleted archive are left out" );
    %deleted = ();

    LANraragi::Model::Duplicates::unmark( "not-contained", $C, $A );
    is_deeply( $contained->(), [ "$C,$A", "$C,$B", "$D,$A" ], "the undone pair shows up again without a scan" );

    LANraragi::Model::Duplicates::mark( "not-contained", $C, $B );
    LANraragi::Model::Duplicates::clear_results();
    is_deeply( $contained->(), [], "clearing results removes the contained pairs" );
    is_deeply( LANraragi::Model::Duplicates::get_marks("not-contained"), [ [ $C, $B ] ], "but keeps the marks" );
}

done_testing();
