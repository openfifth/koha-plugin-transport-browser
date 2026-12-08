#!/usr/bin/perl

# SPDX-License-Identifier: AGPL-3.0-or-later

use Modern::Perl;
use Test::More tests => 22;
use JSON::MaybeXS qw(decode_json);

use lib '.';
use CGI;
use Koha::Plugin::Com::OpenFifth::TransportBrowser;
use_ok('Koha::Plugin::Com::OpenFifth::TransportBrowser');

# Test double: no live session, DB, templates or transports needed.
{

    package Test::TB;
    BEGIN { $INC{'Test/TB.pm'} = $INC{'Koha/Plugin/Com/OpenFifth/TransportBrowser.pm'}; }
    our @ISA = ('Koha::Plugin::Com::OpenFifth::TransportBrowser');

    our %STORE;
    our ( $USERID, $PERMITTED, $CSRF_OK, $OUT, $STATUS, $PARAMS, @BROWSED, @KNOWN );

    sub reset_state {
        %STORE     = ();
        $USERID    = 'alice';
        $PERMITTED = 1;
        $CSRF_OK   = 1;
        ( $OUT, $STATUS, $PARAMS ) = ( undef, undef, undef );
        @BROWSED = ();
        @KNOWN   = qw(alice bob);
    }

    sub _current_userid        { $USERID }
    sub _has_manage_permission { $PERMITTED ? 1 : 0 }
    sub _check_csrf            { $CSRF_OK ? 1 : 0 }
    # Canonical userid lookup, case-insensitive like the DB collation.
    sub _patron_userid         { my ( $self, $u ) = @_; my ($k) = grep { lc $_ eq lc $u } @KNOWN; $k }
    sub _list_transports       { [ { id => 1, name => 'One' }, { id => 2, name => 'Two' } ] }
    sub store_data             { my ( $self, $d ) = @_; $STORE{$_} = $d->{$_} for keys %$d }
    sub retrieve_data          { my ( $self, $k ) = @_; $STORE{$k} }
    sub _browse_transport      { push @BROWSED, [ @_[ 1 .. $#_ ] ] }

    sub get_template {
        return bless {}, 'Test::TB::Template';
    }
    sub output_html { my ( $self, $html, $status ) = @_; $OUT = $html; $STATUS = $status }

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
    %Test::TB::STORE = ();    # Base::new stores __ENABLED__
    $p->{cgi} = $cgi;
    return $p;
}

# --- _load_settings
{
    my $p = plugin_with();
    my $s = $p->_load_settings;
    is_deeply( $s, { transports => {}, writers => [] }, 'no stored data: all-off, no writers' );
}

# --- tool gate
{
    my $p = plugin_with( transport_id => 1 );
    $Test::TB::PERMITTED = 0;
    $p->tool;
    is( $Test::TB::STATUS, '403 Forbidden', 'tool denies user without manage_file_transports (403)' );
    is( scalar @Test::TB::BROWSED, 0, 'denied tool never calls _browse_transport' );
}
{
    my $p = plugin_with( transport_id => 1, path => '/x' );
    $p->tool;
    is( scalar @Test::TB::BROWSED, 1, 'permitted tool browses' );
    isnt( $Test::TB::STATUS, '403 Forbidden', 'permitted tool is not 403' );
}

# --- configure gate
{
    my $p = plugin_with( op => 'cud-save', 'perm_1_upload' => 1, writers => "alice" );
    $Test::TB::PERMITTED = 0;
    $p->configure( {} );
    is( $Test::TB::STATUS, '403 Forbidden', 'configure denied without permission' );
    is_deeply( {%Test::TB::STORE}, {}, 'denied configure POST stores nothing' );
}

# --- configure GET renders form, stores nothing
{
    my $p = plugin_with();
    $p->configure( {} );
    is_deeply( {%Test::TB::STORE}, {}, 'GET stores nothing' );
    is( $Test::TB::PARAMS->{view}, 'configure', 'GET renders configure view' );
    is( scalar @{ $Test::TB::PARAMS->{transports} }, 2, 'GET lists transports' );
}

# --- configure POST saves
{
    my $p = plugin_with(
        op              => 'cud-save',
        perm_1_download => 1,
        perm_1_upload   => 1,
        perm_2_delete   => 1,
        writers         => "alice\r\n bob \r\n\r\nalice\r\n",
    );
    $p->configure( {} );
    ok( defined $Test::TB::STORE{config}, 'POST with permission stores config' );
    my $c = decode_json( $Test::TB::STORE{config} );
    is_deeply(
        $c->{transports},
        {
            1 => { download => 1, upload => 1, rename => 0, delete => 0 },
            2 => { download => 0, upload => 0, rename => 0, delete => 1 },
        },
        'posted matrix stored with 0/1 for every op'
    );
    is_deeply( $c->{writers}, [qw(alice bob)], 'writers trimmed and de-duplicated' );
    ok( $Test::TB::PARAMS->{saved}, 'saved flag set' );
}

# --- unknown login dropped and reported
{
    my $p = plugin_with( op => 'cud-save', writers => "alice\nmallory\n" );
    $p->configure( {} );
    my $c = decode_json( $Test::TB::STORE{config} );
    is_deeply( $c->{writers}, ['alice'], 'unknown login dropped from writers' );
    is_deeply( $Test::TB::PARAMS->{unknown_writers}, ['mallory'], 'unknown login reported' );
}

# --- canonical userid stored, not the typed string
{
    my $p = plugin_with( op => 'cud-save', writers => "Alice\nALICE\n bob\n" );
    $p->configure( {} );
    my $c = decode_json( $Test::TB::STORE{config} );
    is_deeply( $c->{writers}, [qw(alice bob)], 'typed "Alice" saves canonical "alice"; de-duplicated on canonical id' );
    is_deeply( $Test::TB::PARAMS->{unknown_writers}, [], 'no unknowns' );
}

# --- CSRF failure stores nothing
{
    my $p = plugin_with( op => 'cud-save', writers => "alice" );
    $Test::TB::CSRF_OK = 0;
    $p->configure( {} );
    is_deeply( {%Test::TB::STORE}, {}, 'bad CSRF token stores nothing' );
    is( $Test::TB::STATUS, '403 Forbidden', 'bad CSRF token is 403' );
}

# --- superlibrarian-style user not in writers gets no exemption (settings round trip)
{
    my $p = plugin_with( op => 'cud-save', writers => "bob" );
    $p->configure( {} );
    my $s = $p->_load_settings;
    is_deeply( $s->{writers}, ['bob'], '_load_settings round-trips stored writers' );
}
