#!/usr/bin/perl

# SPDX-License-Identifier: AGPL-3.0-or-later

use Modern::Perl;
use Test::More tests => 8;
use Test::MockModule;
use JSON::MaybeXS qw(encode_json decode_json);

use lib '.';
use Koha::Plugin::Com::OpenFifth::TransportBrowser;

# Shared ordered log of everything that happens, to assert ordering.
our @EVENTS;

{

    package Test::TB;
    BEGIN { $INC{'Test/TB.pm'} = $INC{'Koha/Plugin/Com/OpenFifth/TransportBrowser.pm'}; }
    our @ISA = ('Koha::Plugin::Com::OpenFifth::TransportBrowser');
    our %STORE;
    sub store_data    { my ( $self, $d ) = @_; $STORE{$_} = $d->{$_} for keys %$d }
    sub retrieve_data { my ( $self, $k ) = @_; $STORE{$k} }

    package Test::Transport;
    sub new { my ( $c, %a ) = @_; bless { cd_ok => 1, del_ok => 1, %a }, $c }
    sub change_directory { my ( $s, @a ) = @_; push @main::EVENTS, [ 'change_directory', @a ]; $s->{cd_ok} }
    sub delete_file      { my ( $s, @a ) = @_; push @main::EVENTS, [ 'delete_file',      @a ]; $s->{del_ok} }
    sub object_messages  { $_[0]->{messages} // [] }

    package Test::Message;
    sub new     { my ( $c, %a ) = @_; bless {%a}, $c }
    sub type    { $_[0]{type} }
    sub payload { $_[0]{payload} }
    sub message { $_[0]{message} }
}

my $log     = Test::MockModule->new('C4::Log');
my $log_die = 0;
my @logged;
$log->mock(
    logaction => sub {
        my @a = @_;
        die "audit store unavailable\n" if $log_die;
        push @logged, [@a];
        push @EVENTS, [ 'logaction', @a ];
        return 1;
    }
);

sub setup {
    my (%o) = @_;
    @EVENTS = ();
    @logged = ();
    $log_die = $o{log_die} // 0;
    %Test::TB::STORE = ();
    my $p = Test::TB->new( {} );
    %Test::TB::STORE = ();
    $Test::TB::STORE{config} = encode_json(
        {
            transports => { 7 => { delete => $o{delete_enabled} // 1, rename => 1 } },
            writers    => $o{writers} // ['alice'],
        }
    );
    my $t = Test::Transport->new( %{ $o{transport} // {} } );
    return ( $p, $t );
}

sub run {
    my ( $p, $t, %o ) = @_;
    return $p->_run_operation(
        {
            transport    => $t,
            transport_id => 7,
            userid       => 'alice',
            op           => 'delete',
            path         => '/in',
            name         => 'a.csv',
            %o,
        }
    );
}

subtest 'allowed delete: audit first, then change_directory, then delete_file' => sub {
    plan tests => 6;
    my ( $p, $t ) = setup();
    my $r = run( $p, $t );
    is( $r->{ok}, 1, 'ok' );
    is_deeply( [ map { $_->[0] } @EVENTS ], [qw(logaction change_directory delete_file)], 'order: audit, cd, delete' );
    is_deeply( $EVENTS[1], [ 'change_directory', '/in' ], 'change_directory called with path' );
    is_deeply( $EVENTS[2], [ 'delete_file',      'a.csv' ], 'delete_file called once with name' );
    is_deeply( [ @{ $logged[0] }[ 0 .. 2 ] ], [ 'TRANSPORT_BROWSER', 'DELETE', 7 ], 'logaction module/action/object' );
    my $info = decode_json( $logged[0][3] );
    is_deeply(
        { map { $_ => $info->{$_} } qw(userid op path name) },
        { userid => 'alice', op => 'delete', path => '/in', name => 'a.csv' },
        'audit info carries userid, op, path, name'
    );
};

subtest 'user not in writers: refused, untouched, denial audited' => sub {
    plan tests => 5;
    my ( $p, $t ) = setup();
    my $r = run( $p, $t, userid => 'mallory' );
    is( $r->{ok}, 0, 'not ok' );
    ok( length $r->{message}, 'has message' );
    is_deeply( [ map { $_->[0] } @EVENTS ], ['logaction'], 'only the audit happened' );
    is( $logged[0][1], 'DELETE', 'denial audited as DELETE' );
    my $info = decode_json( $logged[0][3] );
    is( $info->{outcome}, 'denied', 'outcome denied' );
};

subtest 'op disabled for transport: refused' => sub {
    plan tests => 3;
    my ( $p, $t ) = setup( delete_enabled => 0 );
    my $r = run($p, $t);
    is( $r->{ok}, 0, 'not ok' );
    is_deeply( [ map { $_->[0] } @EVENTS ], ['logaction'], 'transport untouched, denial audited' );
    is( decode_json( $logged[0][3] )->{outcome}, 'denied', 'outcome denied' );
};

subtest 'logaction dies: fail closed' => sub {
    plan tests => 3;
    my ( $p, $t ) = setup( log_die => 1 );
    my $r = run( $p, $t );
    is( $r->{ok}, 0, 'not ok' );
    is( scalar @EVENTS, 0, 'transport untouched' );
    like( $r->{message}, qr/audit/i, 'message mentions audit' );
};

subtest 'invalid name or path: refused untouched, no exception' => sub {
    plan tests => 14;
    for my $bad (
        [ name => '' ], [ name => 'a/b' ], [ name => "a\0b" ], [ name => '.' ], [ name => '..' ],
        [ path => '/a/../b' ], [ path => '..' ], [ path => "/a\0" ],
    ) {
        my ( $p, $t ) = setup();
        my $r = run( $p, $t, @$bad );
        is( $r->{ok}, 0, "refused: $bad->[0]=" . ( $bad->[1] =~ s/\0/\\0/gr ) );
        is( scalar @EVENTS, 0, 'untouched' ) if $bad->[0] eq 'path' && $bad->[1] eq '..';
    }
    my ( $p, $t ) = setup();
    my $r = run( $p, $t, name => undef );
    is( $r->{ok}, 0, 'undef name refused' );
    is( scalar @EVENTS, 0, 'untouched after undef name' );
    ( $p, $t ) = setup();
    $r = run( $p, $t, path => undef );
    is( $r->{ok}, 0, 'undef path refused' );
    is( scalar @EVENTS, 0, 'untouched after undef path' );
    ( $p, $t ) = setup();
    $r = run( $p, $t, op => 'chmod' );
    is( $r->{ok}, 0, 'unknown op refused' );
};

subtest 'transport errors are surfaced' => sub {
    plan tests => 5;
    my ( $p, $t ) = setup( transport => { del_ok => 0, messages => [ Test::Message->new( type => 'error', payload => { error => 'Permission denied' } ) ] } );
    my $r = run( $p, $t );
    is( $r->{ok}, 0, 'delete failure -> not ok' );
    like( $r->{message}, qr/Permission denied/, 'transport error in message' );

    ( $p, $t ) = setup( transport => { cd_ok => 0, messages => [ Test::Message->new( type => 'error', payload => { error => 'No such dir' } ) ] } );
    $r = run( $p, $t );
    is( $r->{ok}, 0, 'cd failure -> not ok' );
    is_deeply( [ map { $_->[0] } @EVENTS ], [qw(logaction change_directory)], 'delete_file not attempted after cd failure' );
    like( $r->{message}, qr/No such dir/, 'cd error in message' );
};

subtest 'unsupported op in runner is refused (no branch yet)' => sub {
    plan tests => 2;
    my ( $p, $t ) = setup();
    my $r = run( $p, $t, op => 'rename', new_name => 'b.csv' );
    is( $r->{ok}, 0, 'rename not implemented yet -> not ok' );
    is( scalar( grep { $_->[0] eq 'delete_file' } @EVENTS ), 0, 'no delete' );
};

subtest 'resolve_path joins base and display path' => sub {
    plan tests => 4;
    my $p = Test::TB->new( {} );
    is( $p->_resolve_path( '/',     '/' ),      '/',        'root/root' );
    is( $p->_resolve_path( '/base', undef ),    '/base',    'no path -> base' );
    is( $p->_resolve_path( '/base', '/a/b' ),   '/base/a/b', 'relative to base' );
    is( $p->_resolve_path( '/',     '/a' ),     '/a',       'root base' );
};
