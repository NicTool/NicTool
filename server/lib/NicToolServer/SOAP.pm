package NicToolServer::SOAP;

# ABSTRACT: SOAP implementation for NicToolServer

use strict;
use NicToolServer;
use NicToolServer::Client::SOAP;
use vars qw/ $AUTOLOAD /;

# a lexical sub, not a method, so SOAP::Lite cannot dispatch a request to it
my sub dispatch {
    my ( $class, $action, $data ) = @_;

    $data->{action} = $action;

    my $dbh    = NicToolServer::dbh();
    my $client = NicToolServer::Client::SOAP->new($data);
    my $self   = NicToolServer->new( undef, $client, $dbh, {} );

    $self->{data} = $data;

    my $error = NicToolServer::Session->new( undef, $client, $dbh )->verify();

    return $error if $error;

    #warn "action is ".uc($action);
    if (   uc($action) eq 'LOGIN'
        or uc($action) eq 'VERIFY_SESSION'
        or uc($action) eq 'LOGOUT' )
    {
        my $h = $data->{user};
        $h->{password} = '' if exists $h->{password};

        #warn "result of session verify: ".Data::Dumper::Dumper($h);
        return $h;
    }

    $self->{user} = $client->data()->{user};
    warn "request: " . Data::Dumper::Dumper( $client->data )
        if $self->debug_result;

    if ( my $cmd = $self->api_commands->{$action} ) {

        #warn "data is: ".Data::Dumper::Dumper($data);

        #$error = $self->verify_required($cmd->{required},$data);
        #return $error if $error;
        eval { $error = $self->verify_obj_usage( $cmd, $data, $action ); };
        return $self->error_response( 508, $@ ) if $@;
        return $error                           if $error;

        #$@=undef;
        my $class  = 'NicToolServer::' . $cmd->{class};
        my $obj    = $class->new( undef, undef, $dbh, $self->{meta}, $self->{user} );
        my $method = $cmd->{method};
        warn "calling NicToolServer action: $cmd->{class}::$cmd->{method} (" . lc($action) . ")\n"
            if $self->debug;
        my $res;
        eval { $res = $obj->$method($data); };
        return $self->error_response( 508, $@ )      if $@;
        warn "result: " . Data::Dumper::Dumper($res) if $self->debug_result;
        return $res;
    }
    else {
        warn "unknown NicToolServer action: ", lc($action), "\n"
            if $self->debug;
        return $self->error_response( 500, $action );
    }
}

sub AUTOLOAD {
    my $self = shift;

    # SOAP clients can call AUTOLOAD by name, and Perl leaves $AUTOLOAD holding
    # the previous request's method, so accept only a name Perl set for this call.
    my $method = $AUTOLOAD;
    undef $AUTOLOAD;
    die "Denied access to method (AUTOLOAD)\n"
        unless defined $method && $method =~ s/^NicToolServer::SOAP:://;

    dispatch( $self, $method, @_ );
}

# SOAP::Lite blesses client-typed structs into this class; without DESTROY,
# destroying one would send DESTROY through AUTOLOAD as an action.
sub DESTROY { }

1;

__END__

=pod

=encoding UTF-8

=head1 NAME

NicToolServer::SOAP - SOAP implementation for NicToolServer 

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
