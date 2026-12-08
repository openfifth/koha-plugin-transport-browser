#!/usr/bin/perl

# SPDX-License-Identifier: AGPL-3.0-or-later
#
# Copyright 2026 Open Fifth
#
# This program is free software: you can redistribute it and/or modify it
# under the terms of the GNU Affero General Public License as published by
# the Free Software Foundation, either version 3 of the License, or (at your
# option) any later version.
#
# This program is distributed in the hope that it will be useful, but WITHOUT
# ANY WARRANTY; without even the implied warranty of MERCHANTABILITY or
# FITNESS FOR A PARTICULAR PURPOSE. See the GNU Affero General Public License
# for more details.
#
# You should have received a copy of the GNU Affero General Public License
# along with this program. If not, see <https://www.gnu.org/licenses/>.

use Modern::Perl;
use Test::More tests => 6;
no warnings "once";

my $plugin_dir = $ENV{KOHA_PLUGIN_DIR} || '.';
unshift @INC, $plugin_dir;

use_ok('Koha::Plugin::Com::OpenFifth::TransportBrowser::Policy');
my $P = 'Koha::Plugin::Com::OpenFifth::TransportBrowser::Policy';

subtest 'parse_settings' => sub {
    plan tests => 14;

    for my $case ( [ undef, 'undef' ], [ '', 'empty string' ], [ 'not json', 'invalid JSON' ] ) {
        my $s = $P->can('parse_settings')->( $case->[0] );
        is_deeply( $s->{transports}, {}, "$case->[1]: no transports" );
        is_deeply( $s->{writers},    [], "$case->[1]: no writers" );
    }

    for my $json ( '[]', '"x"', '42', 'null', '{"writers":"bob"}', '{"transports":[]}' ) {
        my $s;
        ok( eval { $s = $P->can('parse_settings')->($json); 1 }, "wrong shape $json does not die" );
    }
    my $s = $P->can('parse_settings')->('{"writers":"bob","transports":[]}');
    is_deeply( $s, { transports => {}, writers => [] }, 'wrong types yield safe defaults' );

    my $ok = $P->can('parse_settings')->('{"transports":{"3":{"download":1}},"writers":["bob"]}');
    is( $ok->{transports}{3}{download}, 1, 'valid settings kept' );
};

my $settings = $P->can('parse_settings')->(
    '{"transports":{"3":{"download":1,"upload":0,"rename":1}},"writers":["bob"]}');

subtest 'allowed' => sub {
    plan tests => 11;
    my $allowed = $P->can('allowed');
    is( $allowed->( $settings, 'bob',   3, 'download' ), 1, 'op on and user in writers' );
    is( $allowed->( $settings, 'bob',   '3', 'download' ), 1, 'transport id as string' );
    is( $allowed->( $settings, 'bob',   3, 'upload' ),   0, 'op explicitly off' );
    is( $allowed->( $settings, 'bob',   3, 'delete' ),   0, 'op key missing' );
    is( $allowed->( $settings, 'alice', 3, 'download' ), 0, 'user not in writers' );
    is( $allowed->( $settings, 'bob',   4, 'download' ), 0, 'transport missing' );
    is( $allowed->( $settings, 'bob',   3, 'chmod' ),    0, 'unknown op' );
    is( $allowed->( $settings, undef,   3, 'download' ), 0, 'undef userid' );
    is( $allowed->( $settings, 'bob',   undef, 'download' ), 0, 'undef transport' );
    is( $allowed->( undef,     'bob',   3, 'download' ), 0, 'undef settings' );
    is( $allowed->( $P->can('parse_settings')->(undef), 'bob', 3, 'download' ), 0, 'default settings deny' );
};

subtest 'valid_name' => sub {
    plan tests => 13;
    my $v = $P->can('valid_name');
    is( $v->("a\rb"),      0, 'CR rejected' );
    is( $v->("a\nb"),      0, 'LF rejected' );
    is( $v->("a\tb"),      0, 'TAB rejected' );
    is( $v->("a\x7Fb"),    0, 'DEL rejected' );
    is( $v->("a\x1Bb"),    0, 'ESC rejected' );
    is( $v->(''),           0, 'empty rejected' );
    is( $v->(undef),        0, 'undef rejected' );
    is( $v->('a/b'),        0, 'slash rejected' );
    is( $v->("a\0b"),       0, 'NUL rejected' );
    is( $v->('Report.CSV'), 1, 'normal name accepted' );
    is( $v->('..a'),        1, 'dots in name accepted' );
    is( $v->('.'),          0, '. rejected' );
    is( $v->('..'),         0, '.. rejected' );
};

subtest 'valid_path' => sub {
    plan tests => 11;
    my $v = $P->can('valid_path');
    is( $v->("/a\rb"),   0, 'CR rejected' );
    is( $v->("/a\nb"),   0, 'LF rejected' );
    is( $v->("/a\tb"),   0, 'TAB rejected' );
    is( $v->("/a\x7Fb"), 0, 'DEL rejected' );
    is( $v->('/a/../b'),  0, '.. segment rejected' );
    is( $v->('..'),       0, 'bare .. rejected' );
    is( $v->('/a/b/..'),  0, 'trailing .. rejected' );
    is( $v->('/a/b'),     1, 'normal path accepted' );
    is( $v->('/'),        1, 'root accepted' );
    is( $v->('/a/..b/c'), 1, '..b segment accepted' );
    is( $v->("/a\0b"),    0, 'NUL rejected' );
};

subtest 'name_exists and constants' => sub {
    plan tests => 5;
    is( $P->can('name_exists')->( 'Report.CSV', ['report.csv'] ), 1, 'case-insensitive match' );
    is( $P->can('name_exists')->( 'x.csv',      ['report.csv'] ), 0, 'no match' );
    is( $P->can('name_exists')->( 'x.csv',      [] ),             0, 'empty listing' );
    is_deeply( \@Koha::Plugin::Com::OpenFifth::TransportBrowser::Policy::OPS,
        [qw(download upload rename delete)], 'OPS' );
    is( $Koha::Plugin::Com::OpenFifth::TransportBrowser::Policy::MAX_UPLOAD_BYTES, 50 * 1024 * 1024, 'max upload' );
};
