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

package Koha::Plugin::Com::OpenFifth::TransportBrowser::Policy;

use Modern::Perl;
use JSON::MaybeXS qw(decode_json);

=head1 NAME

Koha::Plugin::Com::OpenFifth::TransportBrowser::Policy - pure authorization and validation rules for file operations

=head1 DESCRIPTION

No Koha dependencies. Settings shape:

    { "transports": { "<id>": { "download":0|1, "upload":0|1, "rename":0|1, "delete":0|1 } },
      "writers": [ "<userid>", ... ] }

=cut

our @OPS              = qw(download upload rename delete);
our $MAX_UPLOAD_BYTES = 50 * 1024 * 1024;

=head2 parse_settings

    my $settings = parse_settings($json_or_undef);

Returns C<< { transports => {...}, writers => [...] } >>. Empty, invalid or
wrongly shaped input yields all-off defaults; never dies.

=cut

sub parse_settings {
    my ($json) = @_;
    my %settings = ( transports => {}, writers => [] );
    return \%settings unless defined $json && length $json;

    my $data = eval { decode_json($json) };
    return \%settings unless ref $data eq 'HASH';

    $settings{transports} = $data->{transports} if ref $data->{transports} eq 'HASH';
    $settings{writers}    = [ grep { defined $_ && !ref $_ } @{ $data->{writers} } ]
        if ref $data->{writers} eq 'ARRAY';

    return \%settings;
}

=head2 allowed

    my $ok = allowed( $settings, $userid, $transport_id, $op );

Returns 1 only if C<$op> is a known operation enabled for the transport AND
C<$userid> is in C<writers>; otherwise 0. No superlibrarian exemption.

=cut

sub allowed {
    my ( $settings, $userid, $transport_id, $op ) = @_;
    return 0 unless ref $settings eq 'HASH' && defined $userid && defined $transport_id && defined $op;
    return 0 unless grep { $_ eq $op } @OPS;

    my $transports = $settings->{transports};
    return 0 unless ref $transports eq 'HASH';
    my $transport = $transports->{$transport_id};
    return 0 unless ref $transport eq 'HASH' && $transport->{$op};

    my $writers = $settings->{writers};
    return 0 unless ref $writers eq 'ARRAY';
    return ( grep { defined $_ && $_ eq $userid } @$writers ) ? 1 : 0;
}

=head2 valid_name

    valid_name($name);

Returns 1 unless the name is empty, C<.>, C<..>, or contains C</> or any control
character (C<[\x00-\x1F\x7F]>; a bare CR on FTP's control channel could
smuggle a second command).

=cut

sub valid_name {
    my ($name) = @_;
    return 0 unless defined $name && length $name;
    return 0 if $name eq '.' || $name eq '..';
    return 0 if $name =~ m{/} || $name =~ /[\x00-\x1F\x7F]/;
    return 1;
}

=head2 valid_path

    valid_path($path);

Returns 0 if the path contains a control character or any whole C<..> segment, else 1.

=cut

sub valid_path {
    my ($path) = @_;
    return 0 unless defined $path;
    return 0 if $path =~ /[\x00-\x1F\x7F]/;
    return 0 if grep { $_ eq '..' } split m{/}, $path, -1;
    return 1;
}

=head2 name_exists

    name_exists( $name, \@listing_names );

Case-insensitive check of C<$name> against a directory listing. Returns 0|1.

=cut

sub name_exists {
    my ( $name, $names ) = @_;
    return 0 unless defined $name && ref $names eq 'ARRAY';
    my $lc = lc $name;
    return ( grep { defined $_ && lc $_ eq $lc } @$names ) ? 1 : 0;
}

1;
