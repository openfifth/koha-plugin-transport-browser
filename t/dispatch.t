#!/usr/bin/perl

# SPDX-License-Identifier: AGPL-3.0-or-later

use Modern::Perl;
use Test::More tests => 7;
use JSON::MaybeXS qw(encode_json);

use lib '.';
use CGI;
use Koha::Plugin::Com::OpenFifth::TransportBrowser;

# Dispatch-level tests: gates run before anything touches a transport.
{

    package Test::TB;
    BEGIN { $INC{'Test/TB.pm'} = $INC{'Koha/Plugin/Com/OpenFifth/TransportBrowser.pm'}; }
    our @ISA = ('Koha::Plugin::Com::OpenFifth::TransportBrowser');

    our %STORE;
    our ( $USERID, $PERMITTED, $CSRF_OK, $PARAMS, $STATUS, @CALLS, $UPLOAD_RESULT );

    sub reset_state {
        %STORE     = ();
        $USERID    = 'alice';
        $PERMITTED = 1;
        $CSRF_OK   = 1;
        ( $PARAMS, $STATUS ) = ( undef, undef );
        @CALLS = ();
    }

    sub _current_userid        { $USERID }
    sub _has_manage_permission { $PERMITTED ? 1 : 0 }
    sub _check_csrf            { $CSRF_OK ? 1 : 0 }
    sub _csrf_token            { 'tok' }
    sub _transport_name        { 'Named transport' }
    sub store_data             { my ( $self, $d ) = @_; $STORE{$_} = $d->{$_} for keys %$d }
    sub retrieve_data          { my ( $self, $k ) = @_; $STORE{$k} }
    sub _open_transport        { push @CALLS, 'open_transport'; return ( bless( {}, 'Test::Dummy' ), '/', undef ) }
    sub _run_operation         { my ( $self, $a ) = @_; push @CALLS, [ 'run_operation', $a ]; return { ok => 0, message => 'x' } }
    sub _browse_transport      { my ( $self, @a ) = @_; push @CALLS, [ 'browse', @a ] }
    sub get_template           { bless {}, 'Test::TB::Template' }
    sub output_html            { my ( $self, $html, $status ) = @_; $STATUS = $status }

    package Test::TB::Template;
    sub param  { my $s = shift; if (@_) { $Test::TB::PARAMS = { %{ $Test::TB::PARAMS // {} }, @_ } } }
    sub output { 'rendered' }
}

sub plugin_with {
    my (%params) = @_;
    Test::TB::reset_state();
    my $cgi = CGI->new;
    $cgi->param( $_ => $params{$_} ) for keys %params;
    my $p = Test::TB->new( {} );
    %Test::TB::STORE = ();
    $p->{cgi} = $cgi;
    return $p;
}

sub store_config {
    $Test::TB::STORE{config} = encode_json(
        { transports => { 7 => { delete => 1, upload => 1, download => 1, rename => 1 } }, writers => [ $_[0] ] } );
}

subtest 'cud-delete with a bad CSRF token does nothing' => sub {
    plan tests => 4;
    my $p = plugin_with( transport_id => 7, op => 'cud-delete', name => 'a.csv', path => '/' );
    store_config('alice');
    $Test::TB::CSRF_OK = 0;
    $p->tool;
    is( $Test::TB::STATUS, '403 Forbidden', '403 Forbidden is returned' );
    is( scalar @Test::TB::CALLS, 0, 'no transport opened, nothing run or browsed' );
    is_deeply( [ keys %Test::TB::STORE ], ['config'], 'nothing else stored' );
    is( $Test::TB::PARAMS->{denied_message}, 'Wrong CSRF token', 'denied message is the CSRF reason' );
};

subtest 'user without manage_file_transports never reaches _handle_operation' => sub {
    plan tests => 3;
    my $p = plugin_with( transport_id => 7, op => 'cud-delete', name => 'a.csv', path => '/' );
    store_config('alice');
    $Test::TB::PERMITTED = 0;
    my $reached = 0;
    no warnings 'redefine';
    local *Test::TB::_handle_operation = sub { $reached++ };
    $p->tool;
    is( $reached, 0, '_handle_operation not reached' );
    is( $Test::TB::STATUS, '403 Forbidden', '403 Forbidden is returned' );
    is( scalar @Test::TB::CALLS, 0, 'nothing opened or run' );
};

subtest 'confirm-delete for a non-writer is denied and does nothing' => sub {
    plan tests => 4;
    my $p = plugin_with( transport_id => 7, op => 'confirm-delete', name => 'a.csv', path => '/' );
    store_config('bob');
    $p->tool;
    is( $Test::TB::STATUS, '403 Forbidden', '403 Forbidden is returned' );
    is( $Test::TB::PARAMS->{view}, 'denied', 'denied view' );
    isnt( $Test::TB::PARAMS->{view}, 'confirm', 'no confirmation page' );
    is( scalar @Test::TB::CALLS, 0, 'nothing opened or run' );
};

subtest 'confirm page carries the transport name' => sub {
    plan tests => 2;
    my $p = plugin_with( transport_id => 7, op => 'confirm-delete', name => 'a.csv', path => '/' );
    store_config('alice');
    $p->tool;
    is( $Test::TB::PARAMS->{view}, 'confirm', 'confirm view' );
    is( $Test::TB::PARAMS->{transport_name}, 'Named transport', 'transport_name passed for the breadcrumb' );
};

subtest 'upload without a file goes through the runner (not an early return)' => sub {
    plan tests => 5;
    my $p = plugin_with( transport_id => 7, op => 'cud-upload', path => '/' );
    store_config('bob');    # alice is not a writer
    $p->tool;
    my ($run) = grep { ref $_ && $_->[0] eq 'run_operation' } @Test::TB::CALLS;
    ok( $run, '_run_operation called' );
    is( $run->[1]{op}, 'upload', 'as upload' );
    ok( !$run->[1]{fh}, 'with no handle' );
    ok( defined $run->[1]{name} && length $run->[1]{name}, 'with a placeholder name that passes validation' );
    is( $run->[1]{userid}, 'alice', 'for the current user' );
};

subtest '_stream_download open failure returns false' => sub {
    plan tests => 2;
    my $p = plugin_with();
    $p->{logger} = bless {}, 'Test::Logger';
    { package Test::Logger; sub error { } sub warn { } sub info { } }
    my $out = '';
    my $r;
    {
        local *STDOUT;
        open STDOUT, '>', \$out or die;
        $r = $p->_stream_download( { local_file => '/nonexistent/nope' }, 'a.csv' );
    }
    ok( !$r, 'returns false' );
    is( $out, '', 'nothing printed' );
};

subtest '_handle_operation: unreadable download renders the browse view with an error' => sub {
    plan tests => 3;
    my $p = plugin_with( transport_id => 7, op => 'cud-download', name => 'a.csv', path => '/' );
    store_config('alice');
    no warnings 'redefine';
    local *Test::TB::_run_operation  = sub { return { ok => 1, message => 'Downloaded', local_file => '/nonexistent/x' } };
    local *Test::TB::_stream_download = sub { return 0 };
    $p->tool;
    my ($browse) = grep { ref $_ && $_->[0] eq 'browse' } @Test::TB::CALLS;
    ok( $browse, 'browse view rendered' );
    is( $browse->[3]{ok}, 0, 'with a failure status' );
    ok( length $browse->[3]{message}, 'and a message' );
};
