#!/usr/bin/perl

# SPDX-License-Identifier: AGPL-3.0-or-later

use Modern::Perl;
use Test::More tests => 12 + 6;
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
    sub new { my ( $c, %a ) = @_; bless { cd_ok => 1, del_ok => 1, ren_ok => 1, listing => [], %a }, $c }
    sub change_directory { my ( $s, @a ) = @_; push @main::EVENTS, [ 'change_directory', @a ]; $s->{cd_ok} }
    sub delete_file      { my ( $s, @a ) = @_; push @main::EVENTS, [ 'delete_file',      @a ]; die $s->{die} if $s->{die}; $s->{del_ok} }
    sub list_files       { my ( $s, @a ) = @_; push @main::EVENTS, [ 'list_files',       @a ]; $s->{listing} }
    sub download_file    { my ( $s, @a ) = @_; push @main::EVENTS, [ 'download_file',    @a ]; if ( $s->{dl_ok} // 1 ) { open my $fh, '>', $a[1] or die; print $fh 'payload'; close $fh } $s->{dl_ok} // 1 }
    sub upload_file      { my ( $s, @a ) = @_; push @main::EVENTS, [ 'upload_file',      @a ]; $s->{up_ok} // 1 }
    sub rename_file      { my ( $s, @a ) = @_; push @main::EVENTS, [ 'rename_file',      @a ]; $s->{ren_ok} }
    sub object_messages  { $_[0]->{messages} // [] }

    package Test::Message;
    sub new     { my ( $c, %a ) = @_; bless {%a}, $c }
    sub type    { $_[0]{type} }
    sub payload { $_[0]{payload} }
    sub message { $_[0]{message} }
}

my $log     = Test::MockModule->new('C4::Log');
my $log_die = 0;
my $log_die_from = 0;    # die from the Nth logaction call onwards (0 = never)
my $log_calls    = 0;
my @logged;
$log->mock(
    logaction => sub {
        my @a = @_;
        $log_calls++;
        die "audit store unavailable\n" if $log_die || ( $log_die_from && $log_calls >= $log_die_from );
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
    $log_die_from = $o{log_die_from} // 0;
    $log_calls    = 0;
    %Test::TB::STORE = ();
    my $p = Test::TB->new( {} );
    %Test::TB::STORE = ();
    $Test::TB::STORE{config} = encode_json(
        {
            transports => { 7 => { delete => $o{delete_enabled} // 1, rename => 1, download => $o{download_enabled} // 1, upload => $o{upload_enabled} // 1 } },
            writers    => $o{writers} // ['alice'],
        }
    );
    my $t = Test::Transport->new( listing => [ { filename => 'a.csv', type => 'f' } ], %{ $o{transport} // {} } );
    return ( $p, $t );
}

sub tev { [ grep { $_->[0] ne 'logaction' } @EVENTS ] }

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
    is_deeply( [ map { $_->[0] } @EVENTS ], [qw(logaction change_directory list_files delete_file logaction)], 'order: audit, cd, list, delete, outcome' );
    is_deeply( $EVENTS[1], [ 'change_directory', '/in' ], 'change_directory called with path' );
    is_deeply( $EVENTS[3], [ 'delete_file',      'a.csv' ], 'delete_file called once with name' );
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
        is( scalar @{ tev() }, 0, 'untouched' ) if $bad->[0] eq 'path' && $bad->[1] eq '..';
    }
    my ( $p, $t ) = setup();
    my $r = run( $p, $t, name => undef );
    is( $r->{ok}, 0, 'undef name refused' );
    is( scalar @{ tev() }, 0, 'untouched after undef name' );
    ( $p, $t ) = setup();
    $r = run( $p, $t, path => undef );
    is( $r->{ok}, 0, 'undef path refused' );
    is( scalar @{ tev() }, 0, 'untouched after undef path' );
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
    is_deeply( [ map { $_->[0] } @EVENTS ], [qw(logaction change_directory logaction)], 'delete_file not attempted after cd failure' );
    like( $r->{message}, qr/No such dir/, 'cd error in message' );
};

subtest 'unsupported op in runner is refused' => sub {
    plan tests => 2;
    my ( $p, $t ) = setup();
    my $r = run( $p, $t, op => 'chmod' );
    is( $r->{ok}, 0, 'unknown op -> not ok' );
    is( scalar @{ tev() }, 0, 'untouched' );
};

sub rrun { my ( $p, $t, %o ) = @_; return run( $p, $t, op => 'rename', new_name => 'b.csv', %o ) }
sub ev   { [ map { $_->[0] } @EVENTS ] }

subtest 'rename' => sub {
    plan tests => 26;
    my @listing = ( { filename => 'a.csv', type => 'f' }, { filename => 'report.csv', type => 'f' } );

    my ( $p, $t ) = setup( transport => { listing => \@listing } );
    my $r = rrun( $p, $t );
    is( $r->{ok}, 1, 'rename ok' );
    is_deeply( ev(), [qw(logaction change_directory list_files rename_file logaction)], 'order: audit, cd, list, rename' );
    is_deeply( $EVENTS[1], [ 'change_directory', '/in' ], 'cd args' );
    is_deeply( $EVENTS[3], [ 'rename_file', 'a.csv', 'b.csv' ], 'rename_file exact args' );
    is( $logged[0][1], 'RENAME', 'audited as RENAME' );
    is( decode_json( $logged[0][3] )->{new_name}, 'b.csv', 'audit includes new name' );

    ( $p, $t ) = setup( transport => { listing => \@listing } );
    $r = rrun( $p, $t, new_name => 'a/b' );
    is( $r->{ok}, 0, 'slash in new_name refused' );
    is( scalar @{ tev() }, 0, 'transport untouched (rejection audited)' );

    ( $p, $t ) = setup( transport => { listing => \@listing } );
    $r = rrun( $p, $t, new_name => undef );
    is( $r->{ok}, 0, 'missing new_name refused' );
    is( scalar @{ tev() }, 0, 'untouched' );

    ( $p, $t ) = setup( transport => { listing => \@listing } );
    $r = rrun( $p, $t, new_name => 'REPORT.csv' );
    is( $r->{ok}, 0, 'case-insensitive collision refused' );
    like( $r->{message}, qr/exist/i, 'message says exists' );
    is( scalar( grep { $_ eq 'rename_file' } @{ ev() } ), 0, 'rename_file never called' );

    ( $p, $t ) = setup( transport => { listing => \@listing } );
    $r = rrun( $p, $t, userid => 'mallory' );
    is( $r->{ok}, 0, 'not-allowed refused' );
    is_deeply( ev(), ['logaction'], 'only denial audit' );
    is( decode_json( $logged[0][3] )->{outcome}, 'denied', 'denial audited' );

    ( $p, $t ) = setup( transport => { listing => undef, messages => [ Test::Message->new( type => 'error', payload => { error => 'Listing broke' } ) ] } );
    $r = rrun( $p, $t );
    is( $r->{ok}, 0, 'listing failure refuses rename' );
    like( $r->{message}, qr/Listing broke/, 'transport error surfaced' );
    is( scalar( grep { $_ eq 'rename_file' } @{ ev() } ), 0, 'rename_file not called' );

    my @dl = ( @listing, { filename => 'd', type => 'directory' } );
    ( $p, $t ) = setup( transport => { listing => \@dl } );
    $r = rrun( $p, $t, name => 'd' );
    is( $r->{ok}, 0, 'directory source refused' );
    like( $r->{message}, qr/not a file|directory/i, 'message explains' );
    is( scalar( grep { $_ eq 'rename_file' } @{ ev() } ), 0, 'rename_file not called for directory' );

    ( $p, $t ) = setup( transport => { listing => \@dl } );
    $r = rrun( $p, $t, name => 'missing.csv' );
    is( $r->{ok}, 0, 'nonexistent source refused' );
    is( scalar( grep { $_ eq 'rename_file' } @{ ev() } ), 0, 'rename_file not called for missing source' );

    ( $p, $t ) = setup( transport => { listing => \@dl } );
    $r = rrun( $p, $t, new_name => 'D' );
    is( $r->{ok}, 0, 'collision with directory name refused' );

    ( $p, $t ) = setup( log_die => 1, transport => { listing => \@listing } );
    rrun( $p, $t );
    is( scalar @EVENTS, 0, 'logaction dies: transport untouched' );
};

sub drun { my ( $p, $t, %o ) = @_; return run( $p, $t, op => 'download', %o ) }

subtest 'download' => sub {
    plan tests => 26;
    my @listing = ( { filename => 'a.csv', type => 'f' }, { filename => 'd', type => 'directory' } );

    my ( $p, $t ) = setup( transport => { listing => \@listing } );
    my $r = drun( $p, $t );
    is( $r->{ok}, 1, 'download ok' );
    ok( $r->{local_file} && -e "$r->{local_file}", 'local_file exists' );
    is( do { local ( @ARGV, $/ ) = ("$r->{local_file}"); <> }, 'payload', 'content downloaded into local_file' );
    is_deeply( ev(), [qw(logaction change_directory list_files download_file logaction)], 'order: audit, cd, list, download' );
    is( $logged[0][1], 'DOWNLOAD', 'audited as DOWNLOAD' );
    is( decode_json( $logged[0][3] )->{outcome}, 'attempted', 'audited before transfer' );
    is_deeply( $EVENTS[1], [ 'change_directory', '/in' ], 'cd args' );
    is( $EVENTS[3][1], 'a.csv', 'download_file remote name' );
    is( $EVENTS[3][2], "$r->{local_file}", 'download_file local path is local_file' );
    my $name = "$r->{local_file}";
    undef $r;
    ok( !-e $name, 'temp file removed when result released' );

    ( $p, $t ) = setup( transport => { listing => \@listing } );
    $r = drun( $p, $t, userid => 'mallory' );
    is( $r->{ok}, 0, 'not-allowed refused' );
    is_deeply( ev(), ['logaction'], 'only denial audit' );
    is( decode_json( $logged[0][3] )->{outcome}, 'denied', 'denial audited' );

    ( $p, $t ) = setup( download_enabled => 0, transport => { listing => \@listing } );
    $r = drun( $p, $t );
    is( $r->{ok}, 0, 'download-off transport refused' );
    is( scalar( grep { $_ eq 'download_file' } @{ ev() } ), 0, 'download_file never called (off)' );

    ( $p, $t ) = setup( transport => { listing => \@listing } );
    $r = drun( $p, $t, name => '../x' );
    is( $r->{ok}, 0, 'traversal name refused' );
    is( scalar @{ tev() }, 0, 'untouched' );

    ( $p, $t ) = setup( transport => { listing => \@listing } );
    $r = drun( $p, $t, name => 'd' );
    is( $r->{ok}, 0, 'directory refused' );
    is( scalar( grep { $_ eq 'download_file' } @{ ev() } ), 0, 'download_file not called for directory' );

    ( $p, $t ) = setup( transport => { listing => \@listing } );
    $r = drun( $p, $t, name => 'missing.csv' );
    is( $r->{ok}, 0, 'missing source refused' );
    is( scalar( grep { $_ eq 'download_file' } @{ ev() } ), 0, 'download_file not called for missing' );

    ( $p, $t ) = setup( log_die => 1, transport => { listing => \@listing } );
    drun( $p, $t );
    is( scalar @EVENTS, 0, 'logaction dies: transport untouched' );

    ( $p, $t ) = setup( transport => { listing => \@listing, dl_ok => 0, messages => [ Test::Message->new( type => 'error', payload => { error => 'Read failed' } ) ] } );
    $r = drun( $p, $t );
    is( $r->{ok}, 0, 'transport failure -> not ok' );
    like( $r->{message}, qr/Read failed/, 'error surfaced' );
    ok( !$r->{local_file}, 'no local_file on failure' );

    my $hdr = Koha::Plugin::Com::OpenFifth::TransportBrowser::_content_disposition(qq{a"b\r\nSet-Cookie: x=1.csv});
    unlike( $hdr, qr/[\r\n]/, 'content-disposition has no CR/LF' );
};

sub urun {
    my ( $p, $t, %o ) = @_;
    open my $fh, '<', \'some,csv' or die;
    return run( $p, $t, op => 'upload', name => 'new.csv', fh => $fh, size => 8, %o );
}

subtest 'upload' => sub {
    plan tests => 35;
    my $max     = $Koha::Plugin::Com::OpenFifth::TransportBrowser::Policy::MAX_UPLOAD_BYTES;
    my @listing = ( { filename => 'report.csv', type => 'f' }, { filename => 'd', type => 'directory' } );

    my ( $p, $t ) = setup( transport => { listing => \@listing } );
    open my $fh, '<', \'abc' or die;
    my $r = urun( $p, $t, fh => $fh );
    is( $r->{ok}, 1, 'upload ok' );
    is_deeply( ev(), [qw(logaction change_directory list_files upload_file logaction)], 'order: audit, cd, list, upload' );
    is_deeply( $EVENTS[1], [ 'change_directory', '/in' ], 'cd args' );
    is( scalar( grep { $_ eq 'upload_file' } @{ ev() } ), 1, 'upload_file called once' );
    is( $EVENTS[3][1], $fh, 'upload_file given the handle' );
    is( $EVENTS[3][2], 'new.csv', 'upload_file given the name' );
    is( $logged[0][1], 'UPLOAD', 'audited as UPLOAD' );
    my $info = decode_json( $logged[0][3] );
    is( $info->{name}, 'new.csv', 'audit has name' );
    is( $info->{size}, 8,         'audit has size' );
    is( $info->{outcome}, 'attempted', 'audited before transfer' );

    ( $p, $t ) = setup( transport => { listing => \@listing } );
    $r = urun( $p, $t, name => 'Report.CSV' );
    is( $r->{ok}, 0, 'case-insensitive collision refused' );
    like( $r->{message}, qr/exist/i, 'message says exists' );
    is( scalar( grep { $_ eq 'upload_file' } @{ ev() } ), 0, 'upload_file never called (collision)' );

    ( $p, $t ) = setup( transport => { listing => \@listing } );
    $r = urun( $p, $t, name => 'D' );
    is( $r->{ok}, 0, 'collision with directory name refused' );

    ( $p, $t ) = setup( transport => { listing => \@listing } );
    $r = urun( $p, $t, size => $max + 1 );
    is( $r->{ok}, 0, 'over cap refused' );
    like( $r->{message}, qr/50 MB|too large|limit/i, 'size message' );
    is( scalar( grep { $_ eq 'upload_file' } @{ ev() } ), 0, 'nothing sent (over cap)' );

    ( $p, $t ) = setup( transport => { listing => \@listing } );
    $r = urun( $p, $t, size => $max );
    is( $r->{ok}, 1, 'exactly at cap accepted' );

    ( $p, $t ) = setup( transport => { listing => \@listing } );
    $r = eval { urun( $p, $t, size => 0 ) };
    ok( !$@, 'zero-byte does not die' );
    is( $r->{ok}, 0, 'zero-byte refused' );
    like( $r->{message}, qr/empty/i, 'message says empty' );
    is( scalar( grep { $_ eq 'upload_file' } @{ ev() } ), 0, 'nothing sent (empty)' );

    ( $p, $t ) = setup( transport => { listing => \@listing } );
    $r = urun( $p, $t, name => 'a/b' );
    is( $r->{ok}, 0, 'name with slash refused' );
    is( scalar @{ tev() }, 0, 'untouched' );

    my $base = \&Koha::Plugin::Com::OpenFifth::TransportBrowser::_upload_basename;
    is( $base->('C:\x\y.csv'),   'y.csv', 'windows client path reduced' );
    is( $base->('/tmp/x/y.csv'), 'y.csv', 'unix client path reduced' );
    is( $base->('y.csv'),        'y.csv', 'plain name unchanged' );

    ( $p, $t ) = setup( transport => { listing => \@listing } );
    $r = urun( $p, $t, fh => undef );
    is( $r->{ok}, 0, 'missing handle refused' );

    ( $p, $t ) = setup( transport => { listing => \@listing } );
    $r = urun( $p, $t, userid => 'mallory' );
    is( $r->{ok}, 0, 'not-allowed refused' );
    is_deeply( ev(), ['logaction'], 'only denial audit; upload_file never called' );

    ( $p, $t ) = setup( upload_enabled => 0, transport => { listing => \@listing } );
    $r = urun( $p, $t );
    is( $r->{ok}, 0, 'upload-off transport refused' );
    is( scalar( grep { $_ eq 'upload_file' } @{ ev() } ), 0, 'upload_file never called (off)' );

    ( $p, $t ) = setup( log_die => 1, transport => { listing => \@listing } );
    urun( $p, $t );
    is( scalar @EVENTS, 0, 'logaction dies: transport untouched' );

    ( $p, $t ) = setup( transport => { listing => \@listing, up_ok => 0, messages => [ Test::Message->new( type => 'error', payload => { error => 'Disk full' } ) ] } );
    $r = urun( $p, $t );
    is( $r->{ok}, 0, 'transport failure -> not ok' );
    like( $r->{message}, qr/Disk full/, 'error surfaced' );
};

subtest 'audit outcome (best-effort second record)' => sub {
    plan tests => 16;
    my ( $p, $t ) = setup();
    my $r = run( $p, $t );
    is( $r->{ok}, 1, 'ok' );
    is( scalar @logged, 2, 'two audit records' );
    is( decode_json( $logged[0][3] )->{outcome}, 'attempted', 'first is attempted' );
    my $i = decode_json( $logged[1][3] );
    is( $i->{outcome}, 'success', 'second is success' );
    is_deeply( [ @{ $logged[1] }[ 0 .. 2 ] ], [ 'TRANSPORT_BROWSER', 'DELETE', 7 ], 'same module/action/object' );
    is_deeply( { map { $_ => $i->{$_} } qw(userid op path name) }, { userid => 'alice', op => 'delete', path => '/in', name => 'a.csv' }, 'same info' );

    ( $p, $t ) = setup( transport => { del_ok => 0, messages => [ Test::Message->new( type => 'error', payload => { error => 'Permission denied' } ) ] } );
    $r = run( $p, $t );
    is( scalar @logged, 2, 'failure: two records' );
    $i = decode_json( $logged[1][3] );
    is( $i->{outcome}, 'failure', 'failure outcome' );
    like( $i->{error}, qr/Permission denied/, 'error text recorded' );

    ( $p, $t ) = setup( transport => { die => "boom\n" } );
    $r = run( $p, $t );
    is( $r->{ok}, 0, 'dying transport call: not ok' );
    $i = decode_json( $logged[1][3] );
    is( $i->{outcome}, 'failure', 'dying transport call recorded as failure' );
    like( $i->{error}, qr/boom/, 'die text recorded' );

    ( $p, $t ) = setup( log_die_from => 2 );
    $r = eval { run( $p, $t ) };
    ok( !$@, 'second logaction dying does not propagate' );
    is( $r->{ok}, 1, 'real (success) result still returned' );

    ( $p, $t ) = setup( log_die_from => 2, transport => { del_ok => 0, messages => [ Test::Message->new( type => 'error', payload => { error => 'Nope' } ) ] } );
    $r = run( $p, $t );
    is( $r->{ok}, 0, 'failure result still returned when outcome audit dies' );
    like( $r->{message}, qr/Nope/, 'with the real error' );
};

subtest 'rejected requests are audited' => sub {
    plan tests => 31;
    my @cases = (
        [ 'bad name',     [ name => 'a/b' ] ],
        [ 'control name', [ name => "a\rb" ] ],
        [ 'bad path',     [ path => '/a/../b' ] ],
        [ 'undef name',   [ name => undef ] ],
    );
    for my $c (@cases) {
        my ( $p, $t ) = setup();
        my $r = run( $p, $t, @{ $c->[1] } );
        is( $r->{ok}, 0, "$c->[0]: refused" );
        is( scalar @logged, 1, "$c->[0]: one audit record" );
        my $i = decode_json( $logged[0][3] );
        is( $i->{outcome}, 'rejected', "$c->[0]: outcome rejected" );
        ok( length $i->{reason}, "$c->[0]: reason recorded" );
        is( $logged[0][1], 'DELETE', "$c->[0]: logged under the op" );
        is( scalar @{ tev() }, 0, "$c->[0]: transport untouched" );
    }

    my ( $p, $t ) = setup();
    my $r = run( $p, $t, op => 'rename', new_name => undef );
    is( decode_json( $logged[0][3] )->{outcome}, 'rejected', 'missing new_name audited' );
    ( $p, $t ) = setup();
    $r = run( $p, $t, op => 'rename', new_name => 'a/b' );
    is( decode_json( $logged[0][3] )->{outcome}, 'rejected', 'bad new_name audited' );

    ( $p, $t ) = setup();
    $r = run( $p, $t, op => 'x' x 100 );
    is( $r->{ok}, 0, 'unknown op refused' );
    is( $logged[0][1], 'UNKNOWN', 'unknown op logged as UNKNOWN' );
    my $i = decode_json( $logged[0][3] );
    is( length $i->{op}, 64, 'raw op truncated to 64' );
    is( $i->{outcome}, 'rejected', 'unknown op rejected' );

    ( $p, $t ) = setup( log_die => 1 );
    $r = eval { run( $p, $t, name => 'a/b' ) };
    ok( !$@, 'audit failure on rejection does not die' );
};

subtest 'no-file upload: denial audited once for non-writers' => sub {
    plan tests => 6;
    my ( $p, $t ) = setup();
    my $r = run( $p, $t, op => 'upload', name => '(no file)', fh => undef, size => undef, userid => 'mallory' );
    is( $r->{ok}, 0, 'refused' );
    like( $r->{message}, qr/not permitted/, 'told not permitted' );
    is( scalar @logged, 1, 'one record' );
    is( decode_json( $logged[0][3] )->{outcome}, 'denied', 'denied' );

    ( $p, $t ) = setup();
    $r = run( $p, $t, op => 'upload', name => '(no file)', fh => undef, size => undef );
    like( $r->{message}, qr/No file/i, 'writer is told no file was selected' );
    is( join( ',', map { decode_json( $_->[3] )->{outcome} } @logged ), 'attempted,failure', 'attempt then failure audited' );
};

subtest 'delete source check' => sub {
    plan tests => 6;
    my @dl = ( { filename => 'a.csv', type => 'f' }, { filename => 'd', type => 'directory' } );
    my ( $p, $t ) = setup( transport => { listing => \@dl } );
    my $r = run( $p, $t, name => 'd' );
    is( $r->{ok}, 0, 'directory refused' );
    like( $r->{message}, qr/not a file|directory/i, 'message explains' );
    is( scalar( grep { $_ eq 'delete_file' } @{ ev() } ), 0, 'delete_file not called for directory' );

    ( $p, $t ) = setup( transport => { listing => \@dl } );
    $r = run( $p, $t, name => 'missing.csv' );
    is( $r->{ok}, 0, 'missing source refused' );
    is( scalar( grep { $_ eq 'delete_file' } @{ ev() } ), 0, 'delete_file not called for missing source' );

    ( $p, $t ) = setup( transport => { listing => undef, messages => [ Test::Message->new( type => 'error', payload => { error => 'Listing broke' } ) ] } );
    $r = run( $p, $t );
    is( scalar( grep { $_ eq 'delete_file' } @{ ev() } ), 0, 'delete_file not called when listing fails' );
};

subtest 'rename to the unchanged name is refused clearly' => sub {
    plan tests => 4;
    my @listing = ( { filename => 'a.csv', type => 'f' } );
    my ( $p, $t ) = setup( transport => { listing => \@listing } );
    my $r = rrun( $p, $t, new_name => 'a.csv' );
    is( $r->{ok}, 0, 'refused' );
    like( $r->{message}, qr/same as the current name/, 'clear message' );
    is( scalar( grep { $_ eq 'rename_file' } @{ ev() } ), 0, 'rename_file not called' );
    ( $p, $t ) = setup( transport => { listing => \@listing } );
    $r = rrun( $p, $t, new_name => 'A.csv' );
    like( $r->{message}, qr/exist/, 'case-only change still hits the collision rule' );
};

subtest 'upload size from handle' => sub {
    plan tests => 3;
    require File::Temp;
    my $sz = \&Koha::Plugin::Com::OpenFifth::TransportBrowser::_handle_size;
    my $e  = File::Temp->new;
    is( $sz->($e), 0, 'empty file -> 0 (defined, numeric)' );
    my $f = File::Temp->new;
    print $f 'abc'; $f->flush;
    is( $sz->($f), 3, 'size of non-empty file' );
    open my $m, '<', \'abcd' or die;
    is( $sz->($m), 0, 'handle without a file size -> 0' );
};

subtest 'content-disposition header building' => sub {
    plan tests => 5;
    my $cd = \&Koha::Plugin::Com::OpenFifth::TransportBrowser::_content_disposition;
    is( $cd->('a.csv'), q{attachment; filename="a.csv"; filename*=UTF-8''a.csv}, 'plain name' );
    my $h = $cd->(qq{x"y\\z\r\nEvil: 1.csv});
    like( $h, qr/^attachment; filename="[A-Za-z0-9._ -]*"; filename\*=UTF-8''[A-Za-z0-9%._-]+\z/, 'only safe characters' );
    unlike( $h, qr/[\r\n]/, 'no CRLF' );
    like( $cd->("caf\x{e9}.csv"), qr/filename\*=UTF-8''caf%C3%A9\.csv/, 'utf-8 percent-encoded' );
    like( $cd->("caf\x{e9}.csv"), qr/filename="caf_\.csv"/, 'ascii fallback' );
};

subtest 'resolve_path joins base and display path' => sub {
    plan tests => 4;
    my $p = Test::TB->new( {} );
    is( $p->_resolve_path( '/',     '/' ),      '/',        'root/root' );
    is( $p->_resolve_path( '/base', undef ),    '/base',    'no path -> base' );
    is( $p->_resolve_path( '/base', '/a/b' ),   '/base/a/b', 'relative to base' );
    is( $p->_resolve_path( '/',     '/a' ),     '/a',       'root base' );
};
