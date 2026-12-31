package NicToolServer::Zone::Record::Sanity;

# ABSTRACT: sanity tests for zone records

use strict;
use Net::IP;

@NicToolServer::Zone::Record::Sanity::ISA = 'NicToolServer::Zone::Record';

sub new_zone_record {
    my ( $self, $data ) = @_;

    if ( $data->{nt_zone_record_id} ) {
        return $self->edit_zone_record($data);
    }

    $self->new_or_edit_basic_verify($data);

    # these are only checked for *validity* above (not required for edit).
    # Here we make sure they're defined.
    if ( $data->{type} eq 'MX' || $data->{type} eq 'SRV' ) {
        if ( !defined $data->{weight} ) {
            $self->error( 'weight', 'weight is required' );
        }
    }
    if ( $data->{type} eq 'SRV' ) {
        if ( !defined $data->{priority} ) {
            $self->error( 'priority', 'priority is required' );
        }
        if ( !defined $data->{other} ) {
            $self->error( 'other', 'port is required' );
        }
    }

    return $self->throw_sanity_error if $self->{errors};
    return $self->_with_rrset_ttl( $self->SUPER::new_zone_record($data) );
}

sub edit_zone_record {
    my ( $self, $data ) = @_;

    my $zr = $self->get_zone_record($data);
    return $zr if $zr->{error_code} ne 200;

    $data->{nt_zone_id} = $zr->{nt_zone_id};

    # name too: without it an edit that omits the name finds no RRset to keep in
    # step. priority and description: _lowercase_names reads them.
    foreach (qw/ type address name priority description /) {
        $data->{$_} = $zr->{$_} if !exists $data->{$_};
    }

    $self->new_or_edit_basic_verify($data);

    # do any edit_zone_record specific checks here
    if (   $self->check_object_deleted( 'zonerecord', $data->{nt_zone_record_id} )
        && $data->{deleted} ne '0' )
    {
        $self->error( 'nt_zone_record_id', "Cannot edit deleted record!" );
    }

    return $self->throw_sanity_error if $self->{errors};
    return $self->_with_rrset_ttl( $self->SUPER::edit_zone_record($data) );
}

sub new_or_edit_basic_verify {
    my ( $self, $data ) = @_;

    delete $self->{rrset_ttl};

    my $z = $self->find_zone( $data->{nt_zone_id} )
        or $self->error( 'nt_zone_id', 'invalid zone_id' );

    if ( $self->check_object_deleted( 'zone', $data->{nt_zone_id} ) ) {
        $self->error( 'nt_zone_id', "Cannot create/edit records in a deleted zone." );
    }

    my $zone_text = $z->{zone};

    $self->_expand_shortcuts( $data, $zone_text );    # expand @ and & shortcuts
    _lowercase_names($data);

    # A name in the zone takes the zone's own spelling, which _valid_name and
    # Export/Base.pm compare exactly. Recovered log rows can hold another.
    if ( lc $data->{name} eq lc "$zone_text." ) {
        $data->{name} = "$zone_text.";
    }
    elsif ( lc $data->{name} eq lc $zone_text ) {
        $data->{name} = $zone_text;
    }
    elsif ( $data->{name} =~ /^(.+)\.\Q$zone_text\E\.*$/i ) {    # ends in domain name
        $data->{name} = $1;    # strip domain. record names are NOT stored absolute
    }

    my $name_collisions = $self->name_collisions($data);

    $self->_valid_rr_type($data);
    $self->_valid_name_chars( $data, $zone_text );    # check for invalid chars
    $self->_valid_name( $data, $zone_text );          # validate name pattern

    my @args = ( $data, $zone_text, $name_collisions );
    $self->_duplicate_record(@args);

    $self->_valid_cname(@args) if $data->{type} eq 'CNAME';
    $self->_valid_a(@args)     if $data->{type} eq 'A';
    $self->_valid_aaaa(@args)  if $data->{type} eq 'AAAA';
    $self->_valid_ns(@args)    if $data->{type} eq 'NS';
    $self->_valid_ptr(@args)   if $data->{type} eq 'PTR';
    $self->_valid_srv(@args)   if $data->{type} eq 'SRV';
    $self->_valid_uri(@args)   if $data->{type} eq 'URI';
    $self->_valid_mx(@args)    if $data->{type} eq 'MX';
    $self->_valid_caa(@args)   if $data->{type} eq 'CAA';

    $self->_name_collision( $data, $z );
    $self->_valid_ttl(@args);
}

sub _valid_ttl {
    my ( $self, $data, $zone_text, $collisions ) = @_;

    if ( !$data->{ttl} && !$data->{nt_zone_record_id} ) {
        $data->{ttl} = 86400;
        return;
    }
    return if !defined $data->{ttl};    # an edit that keeps its ttl
    $self->valid_ttl( $data->{ttl} );

    # RRs with identical Name and type must have identical TTL: RFC 2181.
    # The rest of the RRset follows only once this record is saved, so a
    # rejected request changes nothing.
    $self->{rrset_ttl} = [
        map {
            # collision rows come from the DB with no {user}; without it the
            # cascade logs nt_user_id=0
            { %$_, ttl => $data->{ttl}, user => $data->{user} }
        } grep { $_->{type} eq $data->{type} && $_->{ttl} != $data->{ttl} } @$collisions
    ];
}

sub _with_rrset_ttl {
    my ( $self, $result ) = @_;
    my $rrset = delete $self->{rrset_ttl} || [];
    return $result if $result->{error_code} != 200;
    $self->SUPER::edit_zone_record($_) for @$rrset;
    return $result;
}

sub _duplicate_record {
    my ( $self, $data, $zone_text, $collisions ) = @_;

    my $address = $data->{address};
    if ( $data->{type} eq 'AAAA' ) {

        # AAAA records are stored in DB in expanded notation. Expand the request
        # addr so duplicate detection works #160
        $address = Net::IP::ip_expand_address( $data->{address}, 6 );
    }

    my @matches = grep { $_->{type} eq $data->{type} }
        grep { $_->{address} eq $address } @$collisions;

    if ( scalar @matches == 0 ) { return; }

    if ( $data->{type} eq 'CAA' ) {

        # same address is tolerated if property tag is different, allows
        # setting 'issue' and 'issuewild' for the same CA
        @matches = grep { $_->{other} eq $data->{other} } @matches;
    }
    elsif ( $data->{type} eq 'SRV' ) {

        # same address is okay if different port is specified
        @matches = grep { $_->{other} eq $data->{other} } @matches;
    }

    if ( scalar @matches ) {
        $self->error( 'name', "Duplicate Resource Records are not allowed: RFC 2181" );
    }
}

sub name_collisions {
    my ( $self, $data ) = @_;

    my $sql = "SELECT r.*, t.name AS type
    FROM nt_zone_record r
    LEFT JOIN resource_record_type t ON r.type_id=t.id
      WHERE r.deleted=0
        AND r.nt_zone_id = ?
        AND r.name=?";

    my @params = ( $data->{nt_zone_id}, $data->{name} );
    if ( $data->{nt_zone_record_id} ) {
        $sql .= " AND r.nt_zone_record_id <> ?";
        push @params, $data->{nt_zone_record_id};
    }

    return $self->exec_query( $sql, \@params );
}

sub record_exists {
    my ( $self, $rr_name, $rr_type, $zone_id, $rr_id, $data ) = @_;

    my @params = ( $rr_type, $zone_id, $rr_name );

    my $sql = "SELECT r.*, t.name AS type
    FROM nt_zone_record r
    LEFT JOIN resource_record_type t ON r.type_id=t.id
      WHERE r.deleted=0
        AND t.name=?
        AND r.nt_zone_id = ?
        AND r.name = ?";

    if ($rr_id) {
        $sql .= " AND r.nt_zone_record_id <> ?";
        push @params, $rr_id;
    }
    if ($data) {
        $sql .= " AND r.address = ?";
        push @params, $data;
    }
    my $zrs = $self->exec_query( $sql, \@params );

    return ref( $zrs->[0] ) ? 1 : 0;
}

sub _name_collision {
    my ( $self, $data, $z ) = @_;

    my $zone_text = $z->{zone};

    return if $data->{name} =~ /$zone_text\.$/;

    # permit glue & DNSSEC records for this zone to exist in parent zones
    return if $data->{type} =~ /^(NS|DS)$/;

    # name is something like blah, or blah.blah
    # if zone is zone.com., it's the origin, which should have been checked
    # for subdomain collisions. If it's not the origin:
    # split input in case it's like blah.blah.blah.zone.com and
    #   blah.blah.zone.com exists as a domain.
    my @nparts = split /\./, $data->{name};
    my @tocheck;
    my $basestr = $zone_text;
    while ( my $x = pop @nparts ) {
        $basestr = $x . '.' . $basestr;
        push @tocheck, $basestr;
    }
    @tocheck = reverse @tocheck;
    while ( my $name = pop @tocheck ) {

        #warn "checking if exists $name";
        if ( $self->zone_exists( $name, 0 ) ) {
            $self->error( 'name',
                "Cannot create/edit Record '$data->{name}' in zone '$z->{zone}': it conflicts with existing zone '$name'."
            );
            last;
        }
    }
}

# RFC 4343: names match without regard to ASCII case, and an escape (\X or
# \DDD) stands for the byte written. NicTool 3 stores names lowercase and
# compares them exactly. RRSIG packs its signer's name beside a signature
# whose case matters, so it keeps its spelling.
my %name_rdata = map { $_ => 1 } qw/ CNAME DNAME HTTPS MX NS NSEC NXT PTR SRV SVCB /;

sub lowercase_name {
    my ($name) = @_;
    return $name if !defined $name;
    $name =~ s/(\\(?:[0-9]{3}|.))|([A-Z]+)/defined $1 ? $1 : lc $2/gse;
    return $name;
}

sub _lowercase_names {
    my ($data) = @_;

    $data->{name} = lowercase_name( $data->{name} );

    my $type            = $data->{type} // '';
    my $address_is_name = $name_rdata{$type}
        || ( $type eq 'IPSECKEY' && ( $data->{priority} // '' ) eq '3' );
    $data->{address}     = lowercase_name( $data->{address} )     if $address_is_name;
    $data->{description} = lowercase_name( $data->{description} ) if $type eq 'NAPTR';
}

sub _expand_shortcuts {
    my ( $self, $data, $zone_text ) = @_;

    # expand any @ symbol shortcuts
    if ( $data->{name} =~ /\.\@$/ ) {

        # replace something.@ with something.zone name
        $data->{name} =~ s/\.\@$//;
        $data->{name} = $data->{name} . ".$zone_text.";
    }

    if ( $data->{name} eq '@' ) {    # replace @ with zone name
        $data->{name} = "$zone_text.";
    }

    if ( $data->{address} =~ /\.\@$/ ) {

        # replace something.@ with something.zone name
        $data->{address} =~ s/\.\@$//;
        $data->{address} = $data->{address} . ".$zone_text.";
    }

    if ( $data->{address} eq '@' ) {    # replace @ with zone name
        $data->{address} = "$zone_text.";
    }

    # expand the & shortcut
    if ( $data->{address} =~ /\.\&$/ ) {

        # replace something.& with something.in-addr.arpa.
        $data->{address} =~ s/\.\&$//;
        $data->{address} = $data->{address} . ".in-addr.arpa.";
    }

    # no return, changes are made to the original hash via reference
}

sub _valid_name_chars {
    my ( $self, $data, $zone_text ) = @_;

    return if !defined $data->{name};    # an edit may not have this defined

    my $name = $data->{name};
    if ( $name =~ /\*/ ) {
        return if $name eq '*';
        if ( $name !~ /^\*\.([^*]*)$/ ) {
            return $self->error( 'name',
                "only *.something or * (by itself) is a valid wildcard record" );
        }
        $name = $1;
    }

    my $invalid_match = $self->get_invalid_chars( $data->{type}, 'name', $zone_text );
    if ( $name =~ m/($invalid_match)/ ) {
        $self->error( 'name', "invalid character(s) in record name -- $1" );
    }
}

sub _valid_name {
    my ( $self, $data, $zone_text ) = @_;

    return if !defined $data->{name};    # edit may not include 'name'

    if ( $data->{name} =~ /\.$/ ) {      # ends with .
        if ( $data->{name} eq "$zone_text." ) {

            # no problem
        }
        elsif ( $data->{name} !~ /$zone_text\.$/ ) {    # ends with zone.com.
            $self->error( 'name',
                "absolute host names are NOT allowed. Remove the dot and the host will automatically live within the current zone."
            );
        }
    }

    if ( $zone_text =~ /(in-addr|ip6)\.arpa[\.]{0,1}$/i ) {
        $self->valid_reverse_label( 'name', $data->{name} );
    }
    else {
        $self->valid_label( 'name', $data->{name}, $data->{type} );
    }
}

sub _valid_address {
    my ( $self, $data, $zone_text ) = @_;

    if ( $zone_text =~ /(in-addr|ip6)\.arpa[\.]{0,1}$/i ) {
        $self->valid_reverse_label( 'address', $data->{address} );
    }
    else {
        $self->valid_label( 'address', $data->{address} );
    }

    $data->{address} = $data->{address} . ".$zone_text."
        unless $data->{address} =~ /\.$/;
}

sub _valid_address_chars {
    my ( $self, $data, $zone_text ) = @_;

    # any character is valid in TXT records: RFC 1464
    # SPF format is same as TXT record: RFC 4408
    return if $data->{type} =~ /^TXT|SPF$/;

    my $invalid_chars = $self->get_invalid_chars( $data->{type}, 'address', $zone_text );
    if ( $data->{address} =~ m/($invalid_chars)/g ) {
        $self->error( 'address', "invalid character in record address -- $1" );
    }
}

sub _is_fully_qualified {
    my ( $self, $data, $zone_text ) = @_;

    if ( $data->{address} !~ /\.$/ ) {    # if it does not end in .
        $self->error( 'address',
            "Address for $data->{type} must point to a FQDN (with a '.' at the end): RFCs 1035, 2181. You can use the '\@' character to stand for the zone this record belongs to."
        );
    }
}

sub _valid_rr_type {
    my ( $self, $data ) = @_;

    return if !$data->{type};             # edit may not change type

    # the get_record_type will match numeric record IDs and convert them to
    # their codes. For validation here, exclude that ability.
    $self->error( 'type', "Invalid record type $data->{type}" )
        if $data->{type} =~ /^\d+$/;

    # the form is upper case. The following checks catch
    # the correct type, even if user f's with form input
    $data->{type} =~ tr/a-z/A-Z/;

    $self->error( 'type', "Invalid record type $data->{type}" )
        if !$self->get_record_type( { type => $data->{type} } );
}

sub _valid_cname {
    my ( $self, $data, $zone_text, $collisions ) = @_;

    # NAME
    if ( grep { $_->{type} eq 'CNAME' } @$collisions ) {
        $self->error( 'name',
            "multiple CNAME records with the same name are NOT allowed. (use plain old round robin)"
        );
    }

    my ($crash) = grep { $_->{type} !~ /^(SIG|NXT|KEY|RRSIG|NSEC)$/ } @$collisions;
    if ($crash) {
        $self->error( 'name',
            "record $data->{name} already exists within zone as an ($crash->{type}) record: RFC 1034, 2181, & 4035"
        );
    }

    # ADDRESS
    $self->_valid_address( $data, $zone_text );
    $self->_valid_address_chars( $data, $zone_text );
}

sub _valid_a {
    my ( $self, $data, $zone_text, $collisions ) = @_;

    # NAME
    if ( grep { $_->{type} eq 'CNAME' } @$collisions ) {
        $self->error( 'name',
            "record $data->{name} already exists within zone as an Alias (CNAME) record." );
    }

    # ADDRESS
    $self->_valid_address_chars( $data, $zone_text );

    Net::IP::ip_is_ipv4( $data->{address} )
        or $self->error( 'address', 'Address for A records must be a valid IP address.' );

    $self->valid_ip_address( $data->{address} )
        or $self->error( 'address', 'Address for A records must be a valid IP address.' );
}

sub _valid_aaaa {
    my ( $self, $data, $zone_text, $collisions ) = @_;

    # NAME
    if ( grep { $_->{type} eq 'CNAME' } @$collisions ) {
        $self->error( 'name',
            "record $data->{name} already exists within zone as an Alias (CNAME) record." );
    }

    # ADDRESS
    $data->{address} =~ s/ //g;    # strip out any spaces
    if ( !Net::IP::ip_is_ipv4( $data->{address} ) ) {
        $data->{address} = Net::IP::ip_expand_address( $data->{address}, 6 );
    }

    $self->_valid_address_chars( $data, $zone_text );

    # TODO: add support for IPv4 transitional IPs: 2001:db8::1.2.3.4
    Net::IP::ip_is_ipv6( $data->{address} )
        or $self->error( 'address', 'Address for AAAA records must be a valid IPv6 address.' );

    $self->valid_ip_address( $data->{address} )
        or $self->error( 'address', 'Address for A records must be a valid IP address.' );
}

sub _valid_mx {
    my ( $self, $data, $zone_text, $collisions ) = @_;

    # NAME
    # MX records cannot share a name with a CNAME
    if ( grep { $_->{type} eq 'CNAME' } @$collisions ) {
        $self->error( 'name', "MX records must not exist as a CNAME: RFCs 1034, 2181" );
    }

    # WEIGHT
    # weight must be 16 bit integer
    if ( defined $data->{weight} ) {
        $self->valid_16bit_int( 'weight', $data->{weight} );
    }

    # ADDRESS
    # MX records must not point to a CNAME
    if (
        $self->record_exists(
            $data->{address}, 'CNAME', $data->{nt_zone_id}, $data->{nt_zone_record_id}
        )
        )
    {
        $self->error( 'address', "MX records must not point to a CNAME: RFC 2181" );
    }

    # if MX target is in zone, assure it does not exist as a CNAME
    if ( $data->{address} =~ /(.*)\.$zone_text\.$/ ) {
        if ( $self->record_exists( $1, 'CNAME', $data->{nt_zone_id}, $data->{nt_zone_record_id} ) )
        {
            $self->error( 'address', "MX records must not point to a CNAME: RFC 2181" );
        }
    }
    else {
        # TODO: use Net::DNS to query the target and assure it's not a CNAME
    }

    # reject if CNAME = 'mail'
    # MX records must point to absolute hostnames
    $self->_is_fully_qualified( $data, $zone_text );

    $self->error( 'address', "MX address must be a FQDN (not an IP): RFCs 1035, 2181" )
        if $self->valid_ip_address( $data->{address} );

    if ( !$self->valid_label( 'address', $data->{address} ) ) {
        $self->error( 'address', "MX address must be a FQDN: RFC 2181" );
    }

    $self->_valid_address_chars( $data, $zone_text );
    $self->_valid_address( $data, $zone_text );
}

sub _valid_ns {
    my ( $self, $data, $zone_text ) = @_;

    # ADDRESS

    # NS records must not point to a CNAME
    if (
        $self->record_exists(
            $data->{address}, 'CNAME', $data->{nt_zone_id}, $data->{nt_zone_record_id}
        )
        )
    {
        $self->error( 'address', "NS records must not point to a CNAME: RFC 2181" );
    }

    # NS records must point to absolute hostnames
    $self->_is_fully_qualified( $data, $zone_text );

    if ( $self->valid_ip_address( $data->{address} ) ) {
        $self->error( 'address', "NS address must be a FQDN (not an IP): RFCs 1035, 2181" );
    }

    if ( !$self->valid_label( 'address', $data->{address} ) ) {
        $self->error( 'address', "NS address must be a FQDN: RFC 2181" );
    }

    $self->_valid_address_chars( $data, $zone_text );
    $self->_valid_address( $data, $zone_text );
}

sub _valid_srv {
    my ( $self, $data, $zone_text ) = @_;

    # NAME
    # SRV records allow leading underscore: RFC 2782
    # since we allow _ in the valid_name_chars match, we still need to assure
    # that _ is only allowed in the leading position

    # get more restrictive pattern
    my $invalid_match = $self->get_invalid_chars( 'SRV', 'address', $zone_text );

    # check each domain label
    foreach my $label ( split /\./, $data->{name} ) {
        if ( substr( $label, 0, 1 ) eq '_' ) {
            my $rest_of_chars = substr( $label, 1 );
            if ( $rest_of_chars =~ /($invalid_match)/g ) {
                $self->error( 'name', "invalid characters in SRV record: $1" );
            }
        }
        else {
            if ( $label =~ /($invalid_match)/g ) {
                $self->error( 'name', "invalid characters in SRV record: $1" );
            }
        }
    }

    # WEIGHT, PRIORITY, PORT
    # weight, priority, and port must all be 16 bit integers
    my %values_to_check = (
        'weight'   => 'Weight',
        'priority' => 'Priority',
        'other'    => 'Port',
    );

    foreach my $check ( keys %values_to_check ) {
        next if !defined $data->{$check};
        next if $self->valid_16bit_int( $check, $data->{$check} );
        $self->error( $check,
            "$values_to_check{$check} is required to be a 16bit integer, see RFC 2782" );
    }

    # ADDRESS
    # SRV records must not point to a CNAME
    if (
        $self->record_exists(
            $data->{address}, 'CNAME', $data->{nt_zone_id}, $data->{nt_zone_record_id}
        )
        )
    {
        $self->error( 'address', "SRV records must not point to a CNAME: RFC 2782" );
    }

    $self->_is_fully_qualified( $data, $zone_text );

    if ( !$self->valid_label( 'address', $data->{address} ) ) {
        $self->error( 'address', "SRV address must be a FQDN: RFC 2782" );
    }

    if ( $self->valid_ip_address( $data->{address} ) ) {
        $self->error( 'address', "SRV address must not be an IP: RFC 2782" );
    }

    $self->_valid_address_chars( $data, $zone_text );
    $self->_valid_address( $data, $zone_text );
}

sub _valid_uri {
    my ( $self, $data, $zone_text ) = @_;

    # WEIGHT, PRIORITY
    my %values_to_check = (
        'weight'   => 'Weight',
        'priority' => 'Priority',
    );

    # must be 16 bit integers
    foreach my $check ( keys %values_to_check ) {
        next if !defined $data->{$check};
        next if $self->valid_16bit_int( $check, $data->{$check} );
        $self->error( $check, "$values_to_check{$check} must be a 16bit integer, see RFC 7553" );
    }
}

sub _valid_caa {
    my ( $self, $data, $zone_text ) = @_;

    my $crit  = $data->{weight};
    my $tag   = $data->{other};
    my $value = $data->{address};
    $value =~ s/^"|"$//g;

    if ( $crit != 0 && $crit != 128 ) {
        $self->error( 'weight', "Critical flag must be either 0 or 128, see RFC 6844" );
    }

    my %tags = (
        'issue'     => 1,
        'issuewild' => 1,
        'iodef'     => 1,
    );

    if ( !defined( $tags{$tag} ) ) {
        my $valid_tags = join( " ", keys(%tags) );
        $self->error( 'other', "Tag must be one of $valid_tags, see RFC 6844" );
    }

    if ( $tag eq "iodef" ) {
        my @valid_iodef_schemes = qw/ mailto: http: https: /;
        if ( !grep { $value =~ /^$_/i } @valid_iodef_schemes ) {
            my $valid_uri_methods = join( ", ", @valid_iodef_schemes );
            $self->error( 'address',
                "Tag value for iodef must start with one of $valid_uri_methods, see RFC 6844" );
        }
    }
}

sub _valid_ptr {
    my ( $self, $data, $zone_text ) = @_;

    $self->_valid_address( $data, $zone_text );
    $self->_valid_address_chars( $data, $zone_text );
}

sub _valid_naptr {
    my ( $self, $data, $zone_text ) = @_;

    # Preference and Order must be 16 bit integers
    my %values_to_check = (
        'weight'   => 'Order',
        'priority' => 'Preference',
    );

    foreach my $check ( keys %values_to_check ) {
        if ( !$self->valid_16bit_int( $check, $data->{$check} ) ) {
            $self->error( $check,
                "$values_to_check{$check} is required to be a 16bit integer, see RFC 2782" );
        }
    }

    # TODO: the following fields should be validated:
    # http://www.ietf.org/rfc/rfc2915.txt

    # Flags Service Regexp Replacement
    # IN NAPTR 100  10  ""   ""  "/urn:cid:.+@([^\.]+\.)(.*)$/\2/i"    .
    # IN NAPTR 100  50  "s"  "z3950+I2L+I2C"     ""  _z3950._tcp.gatech.edu.
    # IN NAPTR 100  50  "s"  "rcds+I2C"          ""  _rcds._udp.gatech.edu.
    # IN NAPTR 100  50  "s"  "http+I2L+I2C+I2R"  ""  _http._tcp.gatech.edu.

    # ADDRESS
    $self->_is_fully_qualified( $data, $zone_text );
}

sub get_invalid_chars {
    my ( $self, $type, $field, $zone_text ) = @_;

    # RFC  952 defined valid hostnames
    # RFC 1035 limited domain label chars to letters, digits, and hyphen
    # RFC 1123 allowed hostnames to start with a digit
    # RFC 2181 'any binary string can be used as the label'
    # regexp strings match all characters except those in their definition.

    # allow : char for AAAA
    return '[^a-fA-F0-9:]' if $type eq 'AAAA' && $field eq 'address';
    return '[^0-9\.]'      if $type eq 'A'    && $field eq 'address';

    # DNS & BIND, 4.5: Names that are not host names can consist of any
    # printable ASCII character.
    if ( $field eq 'name' ) {
        return '[^!-~]' if $type !~ /^(?:A|AAAA|MX|LOC|SPF|SSHFP)$/;
    }

    # allow / in reverse zones, for both name & address: RFC 2317
    return '[^a-zA-Z0-9\-\.\/_]'
        if $zone_text =~ /(in-addr|ip6)\.arpa[\.]{0,1}$/i;

    return '[^a-zA-Z0-9\-\._]';
}

sub valid_reverse_label {
    my $self = shift;
    my $type = shift or die "invalid type\n";
    my $name = shift;

    $self->error( $type, "missing label" ) if !defined $name;

    if ( length $name < 1 ) {
        $self->error( $type, "A domain label must have at least 1 octets (character): RFC 2181" );
    }

    if ( length $name > 255 ) {
        $self->error( $type, "A full domain name is limited to 255 octets (characters): RFC 2181" );
    }

    my $label_explain = "(the bits of a name between the dots)";
    foreach my $label ( split( /\./, $name ) ) {
        if ( length $label > 63 ) {
            $self->error( $type,
                "Max length of a label $label_explain is 63 octets (characters): RFC 2181" );
        }

        if ( length $label < 1 ) {
            $self->error( $type,
                "Minimum length of a label $label_explain is 1 octet (character): RFC 2181" );
        }

        if ( substr( $label, 0, 1 ) eq '-' ) {
            $self->error( $type,
                "Domain labels $label_explain must not begin with a hyphen: RFC 1035" );
        }

        if ( substr( $label, -1, 1 ) eq '-' ) {
            $self->error( $type,
                "Domain labels $label_explain must not end with a hyphen: RFC 1035" );
        }
    }
}

1;

__END__

=pod

=encoding UTF-8

=head1 NAME

NicToolServer::Zone::Record::Sanity - sanity tests for zone records

=head1 VERSION

version 2.44

=head1 SYNOPSIS

=head1 AUTHORS

=over 4

=item *

Matt Simerson <msimerson@cpan.org>

=item *

Damon Edwards

=item *

Abraham Ingersoll

=item *

Greg Schueler

=back

=head1 COPYRIGHT AND LICENSE

This software is Copyright (c) 2017 by The Network People, Inc. This software is Copyright (c) 2001 by Damon Edwards, Abraham Ingersoll, Greg Schueler.

This is free software, licensed under:

  The GNU Affero General Public License, Version 3, November 2007

=cut
