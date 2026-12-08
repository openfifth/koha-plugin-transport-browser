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

package Koha::Plugin::Com::OpenFifth::TransportBrowser;

# This file is part of Koha.
#
# Koha is free software; you can redistribute it and/or modify it
# under the terms of the GNU General Public License as published by
# the Free Software Foundation; either version 3 of the License, or
# (at your option) any later version.
#
# Koha is distributed in the hope that it will be useful, but
# WITHOUT ANY WARRANTY; without even the implied warranty of
# MERCHANTABILITY or FITNESS FOR A PARTICULAR PURPOSE. See the
# GNU General Public License for more details.
#
# You should have received a copy of the GNU General Public License
# along with Koha; if not, see <http://www.gnu.org/licenses>.

use Modern::Perl;

use base qw(Koha::Plugins::Base);

use CGI;
use File::Temp ();
use Try::Tiny qw(catch try);

use C4::Auth ();
use C4::Context;
use C4::Log ();
use JSON::MaybeXS qw(encode_json);

use Koha::File::Transports;
use Koha::Logger;
use Koha::Patrons;
use Koha::Token;

use Koha::Plugin::Com::OpenFifth::TransportBrowser::Policy;

our $VERSION         = '1.1.2';

our $metadata = {
    name            => 'Transport Browser',
    author          => 'Martin Renvoize',
    date_authored   => '2026-01-19',
    date_updated    => '2026-11-05',
    minimum_version => '25.11.00.000',
    maximum_version => undef,
    version         => $VERSION,
    license         => 'AGPL-3.0-or-later',
    license_url     => 'https://www.gnu.org/licenses/agpl-3.0.html',
    description     => 'A Koha plugin tool that provides a simple FTP/SFTP directory browser using the Koha::File::Transport infrastructure. Licensed under AGPL-3.0-or-later.',
};

=head1 NAME

Koha::Plugin::Com::OpenFifth::TransportBrowser - FTP/SFTP directory browser plugin

=head1 DESCRIPTION

This plugin provides a staff interface tool for browsing remote FTP/SFTP
servers configured in Koha. It allows users to:

- Select from configured transport servers
- Browse remote directory structures
- View file listings with size and modification times

=cut

sub new {
    my ( $class, $args ) = @_;

    $args->{'metadata'} = $metadata;
    $args->{'metadata'}->{'class'} = $class;

    my $self = $class->SUPER::new($args);
    $self->{cgi} = CGI->new();
    $self->{logger} = Koha::Logger->get;

    return $self;
}

=head2 tool

Main tool entry point. Handles transport selection and directory browsing.

=cut

sub tool {
    my ( $self, $args ) = @_;
    my $cgi = $self->{'cgi'};

    return $self->_deny('tool.tt')
        unless $self->_has_manage_permission( $self->_current_userid );

    my $transport_id = $cgi->param('transport_id');
    my $path = $cgi->param('path');
    my $op   = $cgi->param('op') // '';

    # Write operations: cud-<op> performs it (POST, CSRF-checked);
    # confirm-<op> renders a confirmation page (GET, performs nothing).
    if ( $transport_id && $op =~ /^cud-([a-z]+)$/ ) {
        return $self->_handle_operation( $1, $transport_id, $path );
    }
    if ( $transport_id && $op =~ /^confirm-([a-z]+)$/ ) {
        return $self->_confirm_operation( $1, $transport_id, $path );
    }

    if ( $transport_id ) {
        $self->_browse_transport( $transport_id, $path );
    }
    else {
        $self->_show_transport_list();
    }
}

=head2 configure

Settings page. Requires C<manage_file_transports> (on top of Koha's own plugin
configure access). GET renders the form; POST (C<op=cud-save>) is CSRF-checked,
drops writers that match no patron userid (reporting them) and stores the
result under the C<config> plugin data key.

CSRF: Koha's Plack middleware (Koha::Middleware::CSRF) already rejects POSTs to
C<plugins/run.pl> without a valid C<csrf_token> and an C<op> starting with
C<cud->; the explicit check here is defence in depth.

=cut

sub configure {
    my ( $self, $args ) = @_;
    my $cgi = $self->{'cgi'};

    return $self->_deny('configure.tt')
        unless $self->_has_manage_permission( $self->_current_userid );

    my $template        = $self->get_template( { file => 'configure.tt' } );
    my $transports      = $self->_list_transports;
    my ( $saved, @unknown );

    my $op = $cgi->param('op') // '';
    if ( $op eq 'cud-save' ) {
        return $self->_deny( 'configure.tt', 'Wrong CSRF token: the form was not accepted. Reload the page and try again.' )
            unless $self->_check_csrf;

        my %matrix;
        for my $t (@$transports) {
            my $id = $t->{id};
            $matrix{$id} = {
                map { $_ => ( $cgi->param("perm_${id}_$_") ? 1 : 0 ) }
                    @Koha::Plugin::Com::OpenFifth::TransportBrowser::Policy::OPS
            };
        }

        my ( %seen, @writers );
        for my $login ( split /\r?\n/, scalar( $cgi->param('writers') // '' ) ) {
            $login =~ s/^\s+|\s+$//g;
            next unless length $login;
            my $canonical = $self->_patron_userid($login);
            if ( defined $canonical ) {
                push @writers, $canonical unless $seen{$canonical}++;
            }
            else {
                push @unknown, $login unless $seen{"?$login"}++;
            }
        }

        $self->store_data( { config => encode_json( { transports => \%matrix, writers => \@writers } ) } );
        $saved = 1;
    }

    my $settings = $self->_load_settings;

    $template->param(
        view            => 'configure',
        transports      => $transports,
        settings        => $settings,
        writers_text    => join( "\n", @{ $settings->{writers} } ),
        saved           => $saved,
        unknown_writers => \@unknown,
    );

    $self->output_html( $template->output() );
}

=head2 _deny

Render an access-denied page with HTTP 403.

=cut

sub _deny {
    my ( $self, $file, $message ) = @_;

    my $template = $self->get_template( { file => $file } );
    $template->param( view => 'denied', denied_message => $message );
    $self->output_html( $template->output(), '403 Forbidden' );
    return;
}

=head2 _current_userid

Login (userid) of the current staff user.

=cut

sub _current_userid {
    my ($self) = @_;
    my $userenv = C4::Context->userenv;
    return $userenv ? $userenv->{id} : undef;
}

=head2 _has_manage_permission

True if the user holds the C<manage_file_transports> permission.

=cut

sub _has_manage_permission {
    my ( $self, $userid ) = @_;
    return 0 unless defined $userid;
    return C4::Auth::haspermission( $userid, { parameters => 'manage_file_transports' } ) ? 1 : 0;
}

=head2 _check_csrf

Validate the posted C<csrf_token> against the CGISESSID session.

=cut

sub _check_csrf {
    my ($self) = @_;
    my $cgi = $self->{cgi};
    return Koha::Token->new->check_csrf(
        {
            session_id => scalar $cgi->cookie('CGISESSID'),
            token      => scalar $cgi->param('csrf_token'),
        }
    ) ? 1 : 0;
}

=head2 _patron_userid

The canonical C<userid> of the patron matching the typed login (the database
match may be case-insensitive), or undef if there is none. Writers are stored
by this canonical id, which is what C<userenv> reports at request time.

=cut

sub _patron_userid {
    my ( $self, $login ) = @_;
    my $patron = Koha::Patrons->find( { userid => $login } ) or return;
    return $patron->userid;
}

=head2 _transport_name

Display name of a transport (for breadcrumbs), or undef.

=cut

sub _transport_name {
    my ( $self, $transport_id ) = @_;
    my $transport = Koha::File::Transports->find($transport_id) or return;
    return $transport->name || "Transport $transport_id";
}

=head2 _list_transports

Arrayref of C<< { id, name } >> hashes for every configured transport.

=cut

sub _list_transports {
    my ($self) = @_;
    return [ map { { id => $_->id, name => $_->name } } Koha::File::Transports->search->as_list ];
}

=head2 _load_settings

Stored settings, parsed by Policy::parse_settings (all-off if none stored, so
existing installs stay view-only).

=cut

sub _load_settings {
    my ($self) = @_;
    return Koha::Plugin::Com::OpenFifth::TransportBrowser::Policy::parse_settings( $self->retrieve_data('config') );
}

=head2 _capabilities

    my $can = $self->_capabilities($transport_id);

Hashref C<< { download => 0|1, upload => 0|1, rename => 0|1, delete => 0|1 } >>
saying which operations Policy::allowed permits the current user on the
transport. Used only to decide which controls the template shows; the server
re-checks in L</_run_operation> regardless.

=cut

sub _capabilities {
    my ( $self, $transport_id ) = @_;
    my $settings = $self->_load_settings;
    my $userid   = $self->_current_userid;
    return {
        map { $_ => Koha::Plugin::Com::OpenFifth::TransportBrowser::Policy::allowed( $settings, $userid, $transport_id, $_ ) }
            @Koha::Plugin::Com::OpenFifth::TransportBrowser::Policy::OPS
    };
}

=head2 _csrf_token

A fresh CSRF token bound to the current CGISESSID session, for forms.

=cut

sub _csrf_token {
    my ($self) = @_;
    return Koha::Token->new->generate_csrf( { session_id => scalar $self->{cgi}->cookie('CGISESSID') } );
}

=head2 _resolve_path

    my $actual = $self->_resolve_path( $base_path, $display_path );

Convert a UI path (absolute from the user's point of view) into the path on
the transport, relative to its initial working directory. Mirrors the mapping
used for browsing.

=cut

sub _resolve_path {
    my ( $self, $base_path, $path ) = @_;
    $base_path //= '/';
    return $base_path if !defined $path || $path eq '' || $path eq '/';
    ( my $relative = $path ) =~ s|^/||;
    return $base_path eq '/' ? "/$relative" : "$base_path/$relative";
}

=head2 _open_transport

    my ( $transport, $base_path, $error ) = $self->_open_transport($transport_id);

Find and connect a transport. On failure C<$transport> is undef and C<$error>
says why.

=cut

sub _open_transport {
    my ( $self, $transport_id ) = @_;

    my $transport = Koha::File::Transports->find($transport_id)
        or return ( undef, undef, "Transport with ID $transport_id not found" );

    my ( $connected, $error, $base_path );
    try {
        $connected = $transport->connect();
        if ($connected) {
            $base_path = $transport->current_directory // '/';
        }
        else {
            $error = $self->_get_transport_error($transport) || 'Unknown connection error';
        }
    }
    catch {
        $error = $_;
    };

    return ( undef, undef, "Failed to connect to transport: $error" ) unless $connected;
    return ( $transport, $base_path, undef );
}

=head2 _confirm_operation

Render the confirmation page for a destructive operation (currently only
C<delete>). Performs nothing; the page's form POSTs C<cud-E<lt>opE<gt>> with a
CSRF token. Refuses (403) if the current user could not perform the operation.

=cut

sub _confirm_operation {
    my ( $self, $op, $transport_id, $path ) = @_;
    my $cgi  = $self->{cgi};
    my $name = $cgi->param('name');

    return $self->_deny( 'tool.tt', 'This operation is not available.' )
        unless $op eq 'delete'
        && Koha::Plugin::Com::OpenFifth::TransportBrowser::Policy::allowed(
        $self->_load_settings, $self->_current_userid, $transport_id, $op );

    return $self->_browse_transport( $transport_id, $path, { ok => 0, message => 'Invalid file name or path.' } )
        unless Koha::Plugin::Com::OpenFifth::TransportBrowser::Policy::valid_name($name)
        && Koha::Plugin::Com::OpenFifth::TransportBrowser::Policy::valid_path( $path // '/' );

    my $template = $self->get_template( { file => 'tool.tt' } );
    $template->param(
        view           => 'confirm',
        transport_name => $self->_transport_name($transport_id),
        confirm_op     => $op,
        transport_id => $transport_id,
        current_path => $path // '/',
        file_name    => $name,
        csrf_token   => $self->_csrf_token,
    );
    $self->output_html( $template->output() );
}

=head2 _handle_operation

POST handler for C<op=cud-E<lt>opE<gt>>: verifies CSRF, connects, runs the
operation through L</_run_operation> and re-renders the listing with the
result as a status message.

=cut

sub _handle_operation {
    my ( $self, $op, $transport_id, $path ) = @_;
    my $cgi = $self->{cgi};

    return $self->_deny( 'tool.tt', 'Wrong CSRF token' )
        unless $self->_check_csrf;

    my ( $transport, $base_path, $error ) = $self->_open_transport($transport_id);
    return $self->_browse_transport( $transport_id, $path, { ok => 0, message => $error } )
        unless $transport;

    my %upload;
    if ( $op eq 'upload' ) {
        my $fh = $cgi->upload('file');
        if ($fh) {
            $upload{fh}   = $fh;
            $upload{size} = _handle_size($fh);
            $upload{name} = _upload_basename( scalar $cgi->param('file') );
        }
        else {

            # No file: still go through the runner so that authorization and
            # auditing happen first; _op_upload refuses once allowed. The
            # placeholder name only exists to pass name validation.
            $upload{fh}   = undef;
            $upload{size} = undef;
            $upload{name} = '(no file)';
        }
    }

    my $result = $self->_run_operation(
        {
            transport    => $transport,
            transport_id => $transport_id,
            userid       => $self->_current_userid,
            op           => $op,
            path         => $self->_resolve_path( $base_path, $path ),
            name         => scalar $cgi->param('name'),
            new_name     => scalar $cgi->param('new_name'),
            %upload,
        }
    );

    if ( $result->{ok} && $result->{local_file} ) {
        return if $self->_stream_download( $result, scalar $cgi->param('name') );
        $result = { ok => 0, message => 'The downloaded file could not be read back for sending.' };
    }

    return $self->_browse_transport( $transport_id, $path, $result );
}

=head2 _audit

    $self->_audit( $op, $transport_id, \%info );

Write a C<TRANSPORT_BROWSER> action log entry (action is the upper-cased
C<$op>, object number the transport id, info the JSON-encoded C<%info>).
Dies if the entry cannot be written; callers must treat that as a refusal.

=cut

sub _audit {
    my ( $self, $op, $transport_id, $info ) = @_;
    C4::Log::logaction( 'TRANSPORT_BROWSER', uc($op), $transport_id, encode_json($info) );
    return 1;
}

# Operation table. Each entry's C<run> is called as
# C<< $handler->( $self, $transport, \%args ) >> AFTER the audit entry is
# written and the transport has been moved to C<< $args{path} >>; it returns
# true on success, false on failure (details in the transport's
# object_messages). To add an operation (rename, download, upload), add an
# entry here and a handler sub; the runner does validation, authorization,
# audit, change_directory and error surfacing for it.
my %OPERATIONS = (
    delete => { run => \&_op_delete, done => 'Deleted' },
    rename => { run => \&_op_rename, done => 'Renamed', needs_new_name => 1 },
    download => { run => \&_op_download, done => 'Downloaded' },
    upload   => { run => \&_op_upload,   done => 'Uploaded' },
);

=head2 _run_operation

    my $result = $self->_run_operation( {
        transport    => $transport,    # connected Koha::File::Transport
        transport_id => $id,
        userid       => $userid,
        op           => 'delete',
        path         => '/dir',        # actual path on the transport
        name         => 'file.csv',
        new_name     => ...,           # optional (rename)
        fh           => ..., size => ...,  # optional (upload)
    } );
    # => { ok => 0|1, message => $text, local_file => $tmp }  (local_file: download only)

Order: validate (known operation, name, path; a refusal is audited with
outcome C<rejected>) -> Policy::allowed (denied: audit, then refuse) ->
L</_audit> C<attempted> (if it dies the operation is refused) ->
C<change_directory($path)> -> the operation -> surface the transport error ->
a best-effort second audit record with outcome C<success> or C<failure>
(its failure is swallowed; the attempt record already exists). Never dies.

=cut

sub _run_operation {
    my ( $self, $args ) = @_;
    my $Policy = 'Koha::Plugin::Com::OpenFifth::TransportBrowser::Policy';
    my $fail   = sub { return { ok => 0, message => $_[0] } };

    my ( $transport, $transport_id, $userid, $op, $path, $name ) =
        @{$args}{qw(transport transport_id userid op path name)};
    $op //= '';

    # Best-effort audit write (rejections and outcomes): never dies.
    my $note = sub {
        my ( $action, $info ) = @_;
        eval { $self->_audit( $action, $transport_id, $info ) };
        $self->{logger}->warn("Transport Browser: could not audit $action ($info->{outcome}): $@") if $@;
    };
    my $trunc = sub { defined $_[0] ? substr( $_[0], 0, 255 ) : undef };

    my $spec = $OPERATIONS{$op};
    unless ($spec) {
        $note->( 'UNKNOWN', { userid => $userid, op => substr( $op, 0, 64 ), outcome => 'rejected', reason => 'unsupported operation' } );
        return $fail->( "Unsupported operation '" . substr( $op, 0, 64 ) . "'." );
    }

    my $reject = sub {
        my ($reason) = @_;
        my %rej = ( userid => $userid, op => $op, path => $trunc->($path), name => $trunc->($name), outcome => 'rejected', reason => $reason );
        $rej{new_name} = $trunc->( $args->{new_name} ) if defined $args->{new_name};
        $note->( $op, \%rej );
        return $fail->($reason);
    };

    return $reject->('Invalid file name.')
        unless $Policy->can('valid_name')->($name);
    return $reject->('Invalid new file name.')
        if defined $args->{new_name} && !$Policy->can('valid_name')->( $args->{new_name} );
    return $reject->('Invalid new file name.')
        if $spec->{needs_new_name} && !defined $args->{new_name};
    return $reject->('Invalid path.')
        unless $Policy->can('valid_path')->($path);

    my %info = ( userid => $userid, op => $op, path => $path, name => $name );
    $info{new_name} = $args->{new_name} if defined $args->{new_name};
    $info{size}     = $args->{size}     if $op eq 'upload' && defined $args->{size};

    unless ( $Policy->can('allowed')->( $self->_load_settings, $userid, $transport_id, $op ) ) {
        $note->( $op, { %info, outcome => 'denied' } );
        $self->{logger}->warn("Transport Browser: denied $op by '" . ( $userid // '' ) . "' on transport $transport_id");
        return $fail->("You are not permitted to $op files on this transport.");
    }

    # Fail closed: no audit record, no operation.
    eval { $self->_audit( $op, $transport_id, { %info, outcome => 'attempted' } ) };
    if ($@) {
        $self->{logger}->error("Transport Browser: audit failed, refusing $op: $@");
        return $fail->('The operation was refused because it could not be audited.');
    }

    my ( $ok, $died );
    try {
        if ( $transport->change_directory($path) ) {
            $ok = $spec->{run}->( $self, $transport, $args );
        }
    }
    catch {
        $died = $_;
    };

    unless ($ok) {
        my $why = $died || $self->_get_transport_error($transport) || 'Unknown error';
        $self->{logger}->error("Transport Browser: $op failed: $why");
        $note->( $op, { %info, outcome => 'failure', error => "$why" } );
        return $fail->("Could not $op '$name': $why");
    }

    $note->( $op, { %info, outcome => 'success' } );

    my %result = ( ok => 1, message => "$spec->{done} '$name'." );
    $result{local_file} = $args->{local_file} if $args->{local_file};
    return \%result;
}

sub _op_delete {
    my ( $self, $transport, $args ) = @_;

    # Same source check as rename/download (the transports' own delete
    # primitives also refuse directories).
    $self->_find_source_file( $transport, $args->{name}, 'deleted' );
    return $transport->delete_file( $args->{name} );
}

# Rename (files only; the UI never offers it for directories). Lists the
# current directory and refuses if the new name already exists there
# (case-insensitive) or the listing fails. Dies with a message (surfaced by
# the runner) on refusal.
sub _op_rename {
    my ( $self, $transport, $args ) = @_;
    die "The new name is the same as the current name\n" if $args->{new_name} eq $args->{name};
    my ( $source, $entries ) = $self->_find_source_file( $transport, $args->{name}, 'renamed' );
    my @names = map { $_->{name} } @$entries;
    die "'$args->{new_name}' already exists in this directory\n"
        if Koha::Plugin::Com::OpenFifth::TransportBrowser::Policy::name_exists( $args->{new_name}, \@names );
    return $transport->rename_file( $args->{name}, $args->{new_name} );
}

# Download (files only). Fetches the file into a File::Temp object (removed
# when it goes out of scope) which the runner returns as C<local_file>.
sub _op_download {
    my ( $self, $transport, $args ) = @_;
    $self->_find_source_file( $transport, $args->{name}, 'downloaded' );
    my $tmp = File::Temp->new( UNLINK => 1, TEMPLATE => 'transport-browser-XXXXXX', TMPDIR => 1 );
    close $tmp;
    return unless $transport->download_file( $args->{name}, $tmp->filename );
    $args->{local_file} = $tmp;
    return 1;
}

# Upload from the CGI upload handle (never read into memory; the transport
# streams it). Refuses an unreadable handle, an empty or over-cap file, and
# any name that already exists in the directory (case-insensitive; files and
# directories alike). Dies with a message (surfaced by the runner) on refusal.
sub _op_upload {
    my ( $self, $transport, $args ) = @_;
    my $Policy = 'Koha::Plugin::Com::OpenFifth::TransportBrowser::Policy';
    my ( $fh, $size, $name ) = @{$args}{qw(fh size name)};
    die "No file was selected for upload.\n" unless $fh && defined $size && $size =~ /^\d+$/;
    die "The file is empty; nothing to upload\n" if $size == 0;
    my $max = $Koha::Plugin::Com::OpenFifth::TransportBrowser::Policy::MAX_UPLOAD_BYTES;
    die sprintf( "The file is too large (%d bytes); the limit is %d MB\n", $size, $max / ( 1024 * 1024 ) )
        if $size > $max;
    my $raw = $transport->list_files();
    die( ( $self->_get_transport_error($transport) || 'Could not list the directory' ) . "\n" )
        unless defined $raw;
    my @names = map { $_->{name} } @{ $self->_format_file_list($raw) };
    die "'$name' already exists in this directory; uploads never overwrite\n"
        if $Policy->can('name_exists')->( $name, \@names );
    seek( $fh, 0, 0 );
    return $transport->upload_file( $fh, $name );
}

=head2 _handle_size

Size in bytes of an upload handle; 0 when it has none (e.g. an empty file).

=cut

sub _handle_size {
    my ($fh) = @_;
    my $s = -s $fh;
    return $s || 0;
}

=head2 _upload_basename

Strips any client-side directory (Windows or Unix) from an uploaded file's
name, leaving the base name.

=cut

sub _upload_basename {
    my ($name) = @_;
    return undef unless defined $name;
    $name =~ s{.*[\\/]}{};
    return $name;
}

# Lists the current directory and returns ( $entry, \@entries ) for $name.
# Dies (message surfaced by the runner) if the listing fails, the entry is
# missing, or it is a directory. $verb completes "only files can be ...".
sub _find_source_file {
    my ( $self, $transport, $name, $verb ) = @_;
    my $raw = $transport->list_files();
    die( ( $self->_get_transport_error($transport) || 'Could not list the directory' ) . "\n" )
        unless defined $raw;
    my $entries = $self->_format_file_list($raw);
    my ($source) = grep { $_->{name} eq $name } @$entries;
    die "'$name' does not exist in this directory\n" unless $source;
    die "'$name' is a directory, not a file; only files can be $verb\n" if $source->{is_dir};
    return ( $source, $entries );
}

=head2 _content_disposition

    my $header_value = _content_disposition($name);

C<attachment> disposition for a download. The plain C<filename> is an ASCII
fallback with every character outside C<[A-Za-z0-9._ -]> replaced by C<_>
(so quotes, backslashes and CR/LF cannot break out of the header); the
RFC 5987 C<filename*> carries the UTF-8 percent-encoded real name.

=cut

sub _content_disposition {
    my ($name) = @_;
    ( my $ascii = $name ) =~ s/[^A-Za-z0-9._ -]/_/g;
    my $bytes = $name;
    utf8::encode($bytes);
    $bytes =~ s/([^A-Za-z0-9._-])/sprintf( '%%%02X', ord $1 )/ge;
    return qq{attachment; filename="$ascii"; filename*=UTF-8''$bytes};
}

=head2 _stream_download

Prints the download response (headers, then the temp file in chunks) and
nothing else. The temp file is removed when the caller's result is released.

=cut

sub _stream_download {
    my ( $self, $result, $name ) = @_;
    my $file = "$result->{local_file}";
    my $size = -s $file;
    open my $in, '<:raw', $file or do {
        $self->{logger}->error("Transport Browser: cannot read temp file: $!");
        return 0;
    };
    binmode STDOUT;
    print "Content-Type: application/octet-stream\r\n",
        'Content-Disposition: ', _content_disposition($name), "\r\n",
        "Content-Length: $size\r\n",
        "X-Content-Type-Options: nosniff\r\n\r\n";
    my $buf;
    while ( read( $in, $buf, 65536 ) ) { print $buf }
    close $in;
    return 1;
}

=head2 _show_transport_list

Display list of available transports for selection.

=cut

sub _show_transport_list {
    my ( $self ) = @_;

    my $template = $self->get_template( { file => 'tool.tt' } );

    my @transports = Koha::File::Transports->search()->as_list;

    $template->param(
        view       => 'list',
        transports => \@transports,
    );

    $self->output_html( $template->output() );
}

=head2 _browse_transport

Connect to a transport and browse its directory structure. The optional
C<$status> (C<< { ok, message } >>, as returned by L</_run_operation>) is shown
above the listing.

=cut

sub _browse_transport {
    my ( $self, $transport_id, $path, $status ) = @_;

    my $template = $self->get_template( { file => 'tool.tt' } );
    my $transport = Koha::File::Transports->find( $transport_id );

    unless ( $transport ) {
        $template->param(
            view  => 'error',
            error => "Transport with ID $transport_id not found",
        );
        $self->output_html( $template->output() );
        return;
    }

    my $transport_name = $transport->name || "Transport $transport_id";
    my $transport_type = $transport->transport || 'unknown';

    # Attempt connection
    #
    # Note: Koha::File::Transport::connect() returns a true value on success
    # and undef on failure (recording details via object_messages) rather than
    # throwing, so we must check the return value explicitly. The try/catch
    # still guards against the protocol layer die-ing unexpectedly.
    my $connected = 0;
    my $connection_error;
    my $base_path = '/';

    try {
        $connected = $transport->connect();

        if ( $connected ) {
            $self->{logger}->info("Transport Browser: Connected successfully");

            # Determine the base path (initial working directory). Koha core
            # (bug 43088) provides current_directory() as a portable,
            # read-only accessor across FTP/SFTP/Local - do not read
            # $transport->{connection}->cwd directly, since the underlying
            # libraries' own cwd() methods disagree on whether that's a
            # query or a navigation command.
            $base_path = $transport->current_directory // '/';
            $self->{logger}->info("Transport Browser: Base path (initial cwd): '$base_path'");
        }
        else {
            $connection_error = $self->_get_transport_error( $transport )
                || 'Unknown connection error';
            $self->{logger}->error("Transport Browser: Failed to connect to '$transport_name': $connection_error");
        }
    }
    catch {
        $connection_error = $_;
        $self->{logger}->error("Transport Browser: Failed to connect to '$transport_name': $_");
    };

    unless ( $connected ) {
        $template->param(
            view           => 'error',
            error          => "Failed to connect to transport '$transport_name': $connection_error",
            transport_id   => $transport_id,
            transport_name => $transport_name,
        );
        $self->output_html( $template->output() );
        return;
    }

    # Determine the actual path to use for operations
    my $actual_path;
    my $display_path;

    if ( !defined $path || $path eq '' || $path eq '/' ) {
        $actual_path = $base_path;
        $display_path = '/';
    } else {
        # UI paths are absolute from user's perspective, convert to actual paths
        # Remove leading / from UI path and append to base_path
        my $relative_path = $path;
        $relative_path =~ s|^/||;
        $actual_path = $base_path eq '/' ? "/$relative_path" : "$base_path/$relative_path";
        $display_path = $path;
    }

    $self->{logger}->info("Transport Browser: UI path '$path' -> actual path '$actual_path', display path '$display_path'");

    # Navigate to the requested directory, then list it.
    #
    # We use change_directory() followed by an argument-less list_files() rather
    # than passing a path to list_files(). This is the lowest-common-denominator
    # API supported across all Koha 25.11 file-transport variants: some variants
    # accept a { path } option to list_files() while others ignore arguments and
    # simply list the current working directory. Changing directory explicitly
    # works everywhere and, on variants with automatic directory management, also
    # disables auto-switching to a configured download_directory so we list
    # exactly the directory the user navigated to. Both methods return a true
    # value / arrayref on success and undef on failure (details via
    # object_messages).
    my $files = [];
    my $listing_error;

    try {
        $self->{logger}->info("Transport Browser: Changing to directory '$actual_path'");
        unless ( $transport->change_directory($actual_path) ) {

            # Fall back to the base directory so the user still sees something
            my $error = $self->_get_transport_error($transport)
                || "Failed to change to directory '$display_path'";
            $self->{logger}->warn("Transport Browser: $error; falling back to base directory");
            $transport->change_directory($base_path);
            $display_path = '/';
        }

        $self->{logger}->info("Transport Browser: Listing files in '$display_path'");
        my $raw_files = $transport->list_files();

        if ( defined $raw_files ) {
            $files = $self->_format_file_list($raw_files);
            $self->{logger}->info("Transport Browser: Found " . scalar(@$files) . " files/directories");
            foreach my $file (@$files) {
                $self->{logger}->debug("Transport Browser: File: " . $file->{name} . " (dir: " . ($file->{is_dir} ? 'yes' : 'no') . ")");
            }
        }
        else {
            $listing_error = $self->_get_transport_error( $transport )
                || "Failed to list files in '$display_path'";
            $self->{logger}->error("Transport Browser: Failed to list files: $listing_error");
        }
    }
    catch {
        $listing_error = $_;
        $self->{logger}->error("Transport Browser: Failed to list files: $_");
    };

    # Build parent path for navigation (using display paths)
    my $parent_path = $self->_get_parent_path( $display_path );

    $template->param(
        view           => 'browse',
        transport_id   => $transport_id,
        transport_name => $transport_name,
        transport_type => uc($transport_type),
        current_path   => $display_path,
        parent_path    => $parent_path,
        files          => $files,
        listing_error  => $listing_error,
        file_count     => scalar @{$files},
        status         => $status,
        can            => $self->_capabilities($transport_id),
        csrf_token     => $self->_csrf_token,
    );

    $self->output_html( $template->output() );
}

=head2 _get_transport_error

Extract a human-readable error string from a transport's object_messages.

Koha::File::Transport records failures as messages of type 'error' whose
payload hashref carries C<error> (and, for SFTP, C<error_raw>) keys. Returns
the most recent error message, or undef if none is present.

=cut

sub _get_transport_error {
    my ( $self, $transport ) = @_;

    return unless $transport && $transport->can('object_messages');

    my $messages = $transport->object_messages;
    return unless $messages && ref($messages) eq 'ARRAY';

    for my $message ( reverse @{$messages} ) {
        next unless $message->type eq 'error';

        my $payload = $message->payload;
        if ( ref($payload) eq 'HASH' ) {
            return $payload->{error} || $payload->{error_raw} || $message->message;
        }
        return $message->message;
    }

    return;
}

=head2 _format_file_list

Format the raw file list from transport into a consistent structure.

=cut

sub _format_file_list {
    my ( $self, $raw_files ) = @_;

    return [] unless $raw_files && ref($raw_files) eq 'ARRAY';

    my @formatted;

    foreach my $file ( @{$raw_files} ) {
        my $entry = $self->_parse_file_entry($file);
        next unless $entry;
        push @formatted, $entry;
    }

    # Sort: directories first, then by name
    @formatted = sort {
        ( $b->{is_dir} || 0 ) <=> ( $a->{is_dir} || 0 )
            || lc( $a->{name} ) cmp lc( $b->{name} )
    } @formatted;

    return \@formatted;
}

=head2 _parse_file_entry

Parse a single file entry from the transport's list_files output. All three
Koha::File::Transport backends (FTP, Local, SFTP) now return the same flat
shape (filename, size, mtime, perms, type), so no backend-specific parsing
is needed here.

=cut

sub _parse_file_entry {
    my ( $self, $file ) = @_;

    return undef unless ref($file) eq 'HASH' && defined $file->{filename} && length $file->{filename};

    return {
        name   => $file->{filename},
        size   => $file->{size} // 0,
        mtime  => $self->_format_time( $file->{mtime} ),
        is_dir => ( ( $file->{type} // '' ) eq 'directory' ) ? 1 : 0,
        perms  => $self->_format_perms( $file->{perms}, $file->{type} ),
    };
}

=head2 _format_time

Format Unix timestamp to readable date string.

=cut

sub _format_time {
    my ( $self, $timestamp ) = @_;

    return '' unless $timestamp;

    my @t = localtime($timestamp);
    return sprintf(
        "%04d-%02d-%02d %02d:%02d",
        $t[5] + 1900, $t[4] + 1, $t[3], $t[2], $t[1]
    );
}

=head2 _format_perms

Format a Unix octal permissions string (e.g. "0644", as returned by
Koha::File::Transport's list_files) plus a type ('file'/'directory'/'other')
into an rwx display string (e.g. "-rw-r--r--" or "drwxr-xr-x").

=cut

sub _format_perms {
    my ( $self, $perms, $type ) = @_;

    return '' unless defined $perms;

    my $mode = oct($perms) & oct('07777');
    my @chars = qw(--- --x -w- -wx r-- r-x rw- rwx);

    my $out = ( ( $type // '' ) eq 'directory' ) ? 'd' : '-';
    $out .= $chars[ ( $mode >> 6 ) & 7 ];
    $out .= $chars[ ( $mode >> 3 ) & 7 ];
    $out .= $chars[ $mode & 7 ];

    return $out;
}

=head2 _format_size

Format file size with human-readable units.

=cut

sub _format_size {
    my ( $self, $size ) = @_;

    return '0 B' unless $size;

    my @units = qw(B KB MB GB TB);
    my $unit = 0;

    while ( $size >= 1024 && $unit < $#units ) {
        $size /= 1024;
        $unit++;
    }

    return sprintf( "%.1f %s", $size, $units[$unit] );
}

=head2 _get_parent_path

Calculate the parent directory path.

=cut

sub _get_parent_path {
    my ( $self, $path ) = @_;

    return undef if !$path || $path eq '/' || $path eq '';

    # Remove trailing slash
    $path =~ s|/$||;

    # Get parent
    my @parts = split( m|/|, $path );
    pop @parts;

    my $parent = join( '/', @parts ) || '/';

    return $parent;
}

=head2 install

Plugin installation hook.

=cut

sub install {
    my ( $self, $args ) = @_;
    return 1;
}

=head2 upgrade

Plugin upgrade hook.

=cut

sub upgrade {
    my ( $self, $args ) = @_;
    return 1;
}

=head2 uninstall

Plugin uninstallation hook.

=cut

sub uninstall {
    my ( $self, $args ) = @_;
    return 1;
}

1;
