# NicTool v2.00-rc1 Copyright 2001 Damon Edwards, Abraham Ingersoll & Greg Schueler
# NicTool v2.01 Copyright 2004 The Network People, Inc.
#
# NicTool is free software; you can redistribute it and/or modify it under
# the terms of the Affero General Public License as published by Affero,
# Inc.; either version 1 of the License, or any later version.
#
# NicTool is distributed in the hope that it will be useful, but WITHOUT
# ANY WARRANTY; without even the implied warranty of MERCHANTABILITY
# or FITNESS FOR A PARTICULAR PURPOSE. See the Affero GPL for details.
#
# You should have received a copy of the Affero General Public License
# along with this program; if not, write to Affero Inc., 521 Third St,
# Suite 225, San Francisco, CA 94107, USA

=head1 PLAN

 create 2 groups for support
 create new users inside the groups
 test all the user related API calls
 delete the users
 delete the groups

=head1 TODO

 get_user_global_log
 search params on get_group_users,get_user_global_log

=cut

use strict;
use warnings;

use lib '.';
use lib 't';
use lib 'lib';
use NicToolTest;
use NicTool;
use NicToolServer;
use NicToolServer::User;
use Test::More 'no_plan';

my $nt_obj = nt_api_connect();

$NicToolServer::dsn     = Config('dsn');
$NicToolServer::db_user = Config('db_user');
$NicToolServer::db_pass = Config('db_pass');
my $nts = NicToolServer->new( undef, undef, NicToolServer->dbh() );

my ( $uid1, $uid2, $gid1, $gid2, $user1, $user2, $group1, $group2 );
my %expect;

eval {&do_the_tests};
warn $@ if $@;

#delete objects even if other tests bail
eval {&del};
warn $@ if $@;

done_testing();
exit;

sub do_the_tests {

    ####################
    # unit tests       #
    ####################

    test_secure_compare();
    test_valid_password();

    ####################
    # setup            #
    ####################

    test_new_group();
    test_new_user();
    test_get_user();
    test_edit_user();
    test_self_password_change();

    ####################
    # use data later   #
    ####################

    %expect = (
        $uid1 => {
            username   => 'testuser1',
            first_name => 'name1',
            last_name  => '1name',
            email      => 'test1@blah.blah'
        },
        $uid2 => {
            username   => 'testuser2',
            first_name => 'name2',
            last_name  => '2name',
            email      => 'test2@blah.blah'
        },
    );

    test_get_group_users();
    test_move_users();
    test_get_user_list();

    ####################
    # get_user_global_log
    ####################
    #       TODO       #
    ####################

    test_delete_users();
}

sub del {

    ####################
    # delete test users#
    ####################
    if ( defined $uid1 and defined $uid2 ) {

        #delete_users
        my $res = $nt_obj->delete_users( user_list => "$uid1,$uid2" );

        #verify
        noerrok($res);
        $res = $nt_obj->get_user( nt_user_id => $uid1 );
        noerrok($res);
        ok( $res->get('deleted') );
        $res = $nt_obj->get_user( nt_user_id => $uid2 );
        noerrok($res);
        ok( $res->get('deleted') );
    }

    ####################
    # delete support groups
    ####################
    if ( defined $gid1 and defined $gid2 ) {
        my $res = $nt_obj->delete_group( nt_group_id => $gid1 );
        noerrok($res);
        $res = $nt_obj->delete_group( nt_group_id => $gid2 );
        noerrok($res);
    }
}

sub test_new_group {

    $gid1 = new_id_ok( $nt_obj->get_group->new_group( name => 'test_delete_me1' ),
        'nt_group_id', "Couldn't create test group1" );
    $group1 =
        fetched_ok( $nt_obj->get_group( nt_group_id => $gid1 ), $gid1, "Couldn't get test group1" );

    $gid2 = new_id_ok( $nt_obj->get_group->new_group( name => 'test_delete_me2' ),
        'nt_group_id', "Couldn't create test group2" );
    $group2 =
        fetched_ok( $nt_obj->get_group( nt_group_id => $gid2 ), $gid2, "Couldn't get test group2" );
}

sub delete_if_created {
    my ($res) = @_;
    $nt_obj->delete_users( user_list => $res->get('nt_user_id') ) if !$res->is_error;
}

sub test_new_user {

    #no password2
    my $res = $group1->new_user(
        username => 'blah',
        email    => 'blah@blah.com',
        password => 'something'
    );
    param_error_ok( $res, 301, 'password2' );
    delete_if_created($res);

    bad_id_ok(
        'nt_group_id',
        sub {
            my $res = $group1->new_user(
                nt_group_id => shift,
                username    => 'blah',
                email       => 'blah@blah.com',
                password    => 'something',
                password2   => 'something'
            );
            delete_if_created($res);
            return $res;
        }
    );

    #mismatched passwords
    $res = $group1->new_user(
        username  => 'blah',
        email     => 'blah@blah.com',
        password  => 'something',
        password2 => 'somethingelse'
    );
    sanity_error_ok( $res, qr/Passwords must match/ );
    delete_if_created($res);

    # GHSA-2664-4gqq-mh56: an nt_user_id reached SQL unvalidated
    bad_id_ok(
        'nt_user_id',
        sub {
            my $res = $group1->new_user(
                nt_user_id => shift,
                username   => 'blah',
                email      => 'blah@blah.com',
                password   => 'something',
                password2  => 'something'
            );
            delete_if_created($res);
            return $res;
        },
        'abc',
        '1 AND 0 OR (1=1)',
        0
    );

    ####################
    # create test users#
    ####################

    #new_user 1
    $res = $group1->new_user(
        first_name => 'test',
        last_name  => '1',
        email      => 'test@blah.blah',
        username   => 'testuser1',
        password   => 'testpass',
        password2  => 'testpass'
    );
    $uid1 = new_id_ok( $res, 'nt_user_id', "couldn't make test user1" );

    #new_user 2
    $res = $group1->new_user(
        first_name => 'test',
        last_name  => '2',
        email      => 'test@blah.blah',
        username   => 'testuser2',
        password   => 'testpass',
        password2  => 'testpass'
    );
    $uid2 = new_id_ok( $res, 'nt_user_id', "couldn't make test user2" );

    ####################
    # tests for non unique username
    ####################

    #username already taken
    $res = $group1->new_user(
        username  => 'testuser1',
        email     => 'blah@blah.com',
        password  => 'something',
        password2 => 'something'
    );
    sanity_error_ok( $res, qr/is not unique. Please choose a different username/ );
    delete_if_created($res);
}

sub test_get_user {

    bad_id_ok( 'nt_user_id', sub { $nt_obj->get_user( nt_user_id => shift ) } );

    ####################
    # get test users   #
    ####################

    $user1 =
        fetched_ok( $nt_obj->get_user( nt_user_id => $uid1 ), $uid1, "Couldn't get test user1" );
    is( $user1->get('username'), 'testuser1' );

    $user2 =
        fetched_ok( $nt_obj->get_user( nt_user_id => $uid2 ), $uid2, "Couldn't get test user2" );
    is( $user2->get('username'), 'testuser2' );
}

sub test_edit_user {

    ####################
    # edit_user        #
    ####################

    bad_id_ok( 'nt_user_id', sub { $user1->edit_user( nt_user_id => shift ) } );

    # a move is move_users' to check
    noerrok( $nt_obj->edit_user( nt_user_id => $uid1, nt_group_id => $gid2 ) );
    is( $nt_obj->get_user( nt_user_id => $uid1 )->get('nt_group_id'),
        $gid1, 'edit_user leaves the group' );

    #username too small
    for my $username (qw/ bl l /) {
        sanity_error_ok(
            $user1->edit_user( username => $username ),
            qr/Username must be at least 3 characters/
        );
    }

    #change password no old password
    my $res = $user1->edit_user( password => 'another', password2 => 'another' );
    noerrok( $res, 300 );
    ok( $res->get('error_msg')  =~ qr/Current password/, "edit_user, no previous" );
    ok( $res->get('error_desc') =~ qr/Sanity error/,     "edit_user" );

    #change password bad old password
    $res = $user1->edit_user(
        password_current => 'wrong',
        password         => 'another',
        password2        => 'another'
    );
    noerrok( $res, 300 );
    ok( $res->get('error_msg')  =~ qr/Current password/, "edit_user, wrong" );
    ok( $res->get('error_desc') =~ qr/Sanity error/ );

    #change password blank old password
    $res = $user1->edit_user(
        password_current => '',
        password         => 'another',
        password2        => 'another'
    );
    sanity_error_ok( $res, qr/Current password/ );

    #change password mismatched
    $res = $user1->edit_user(
        password_current => 'something',
        password         => 'another',
        password2        => 'other'
    );
    sanity_error_ok( $res, qr/must match/ );

    #username already taken
    sanity_error_ok(
        $user1->edit_user( username => 'testuser2' ),
        qr/is not unique. Please choose a different username/
    );

    ####################
    # edit test users  #
    ####################
    for my $edit (
        [ $user1, $uid1, 'name1', '1name', 'test1@blah.blah' ],
        [ $user2, $uid2, 'name2', '2name', 'test2@blah.blah' ],
        )
    {
        my ( $u, $uid, $first, $last, $email ) = @$edit;
        $res = $u->edit_user( first_name => $first, last_name => $last, email => $email );
        noerrok($res);
        is( $res->get('nt_user_id'), $uid );

        $res = $nt_obj->get_user( 'nt_user_id' => $uid );
        noerrok($res);
        is( $res->get('first_name'), $first );
        is( $res->get('last_name'),  $last );
        is( $res->get('email'),      $email );
    }

    # test changing of password
    my $tuser = nt_client();
    is( ref $tuser, 'NicTool' ) or die "Couldn't create NicTool Object";

    $tuser->login(
        username => 'testuser2@test_delete_me1',
        password => 'testpass',
    );
    noerrok( $tuser->result );
    ok( $tuser->nt_user_session );

    noerrok( $tuser->logout );

    #edit_user 2
    $res = $user2->edit_user(
        username         => 'testuser2',
        current_password => 'testpass',
        password         => 'testpass2',
        password2        => 'testpass2'
    );
    noerrok($res);

    $tuser->login(
        username => 'testuser2@test_delete_me1',
        password => 'testpass2',
    );
    ok( !$tuser->result->is_error );
    ok( $tuser->nt_user_session );

    if ( !$tuser->result->is_error ) {
        noerrok( $tuser->logout );
    }
}

sub test_self_password_change {

    noerrok( $user1->edit_user( self_write => 1 ) );

    my $client = nt_client();
    $client->login( username => 'testuser1@test_delete_me1', password => 'testpass' );
    noerrok( $client->result ) or return;

    my %new = ( username => 'testuser1', password => 'testpass3', password2 => 'testpass3' );
    sanity_error_ok( $client->edit_user( nt_user_id => $uid1, %new ),
        qr/Current password is required/ );
    sanity_error_ok(
        $client->edit_user( nt_user_id => $uid1, current_password => 'wrongpass', %new ),
        qr/Current password is incorrect/ );
    noerrok( $client->edit_user( nt_user_id => $uid1, current_password => 'testpass', %new ) );
    noerrok( $client->logout );

    $client->login( username => 'testuser1@test_delete_me1', password => 'testpass3' );
    noerrok( $client->result, 200, 'logs in with the new password' );
    noerrok( $client->logout );
}

sub users_listed_ok {
    my ($res) = @_;
    noerrok($res);
    is( ref $res,   'NicTool::List' );
    is( $res->size, 2 );
    return if $res->size != 2;

    my @u = $res->list;
    for my $field (qw/ username first_name last_name email /) {
        is( $_->get($field), $expect{ $_->id }{$field} ) for @u;
    }
}

sub user_listed_ok {
    my ( $res, $uid ) = @_;
    noerrok($res);
    is( ref $res,   'NicTool::List' );
    is( $res->size, 1 );
    return if $res->size != 1;

    my ($u) = $res->list;
    is( $u->id,      $uid );
    is( $u->get($_), $expect{$uid}{$_} ) for qw/ username first_name last_name email /;
}

sub test_get_group_users {

    bad_id_ok( 'nt_group_id', sub { $group1->get_group_users( nt_group_id => shift ) } );

    ####################
    # get from test group
    ####################

    users_listed_ok( $group1->get_group_users );
}

sub test_move_users {

    bad_id_ok( 'user_list', sub { $group2->move_users( user_list => shift ) }, '', 'abc,def', '0' );
    bad_id_ok( 'nt_group_id',
        sub { $group2->move_users( nt_group_id => shift, user_list => "$uid1,$uid2" ) } );

    my $res = $user2->edit_user( inherit_group_permissions => 1 );
    noerrok($res);

    $res = $group2->move_users( user_list => "$uid1,$uid2" );
    noerrok($res);

    $user1 = $nt_obj->get_user( nt_user_id => $uid1 );
    noerrok($user1);
    is( $user1->get('nt_group_id'), $gid2 );

    $user2 = $nt_obj->get_user( nt_user_id => $uid2 );
    noerrok($user2);
    is( $user2->get('nt_group_id'), $gid2 );

    my $perms =
        $nts->exec_query( 'SELECT nt_group_id FROM nt_perm WHERE deleted=0 AND nt_user_id=?',
        $uid1 );
    is( scalar @$perms,             1,     'explicit permissions remain present' );
    is( $perms->[0]->{nt_group_id}, $gid2, 'explicit permissions move with user' );

    $perms = $nts->exec_query( 'SELECT nt_group_id FROM nt_perm WHERE deleted=0 AND nt_user_id=?',
        $uid2 );
    is( scalar @$perms, 0, 'move does not create user permissions' );

    # a group edit must change the group's row, not the moved user's
    $res = $group2->edit_group( zone_create => 1 );
    noerrok($res);

    $res = $nt_obj->get_group( nt_group_id => $gid2 );
    noerrok($res);
    is( $res->get('zone_create'), 1, 'group permissions changed' );

    $user1 = $nt_obj->get_user( nt_user_id => $uid1 );
    noerrok($user1);
    is( $user1->get('inherit_group_permissions'), 0 );
    is( $user1->get('zone_create'), 0, 'group edit leaves explicit permissions alone' );

    $user2 = $nt_obj->get_user( nt_user_id => $uid2 );
    noerrok($user2);
    is( $user2->get('inherit_group_permissions'), 1 );
    is( $user2->get('zone_create'), 1, 'inherited permissions follow the group' );

    $res = $nt_obj->get_group->get_group_groups;
    noerrok($res);
    is( scalar( grep { $_->get('nt_group_id') == $gid2 } $res->list ),
        1, 'moved user does not duplicate the group listing' );

    users_listed_ok( $group2->get_group_users );
}

sub test_get_user_list {

    bad_id_ok( 'user_list', sub { $nt_obj->get_user_list( user_list => shift ) }, '', 'abc', '0' );

    ####################
    # get test users   #
    ####################

    users_listed_ok( $nt_obj->get_user_list( user_list => "$uid1,$uid2" ) );
    user_listed_ok( $nt_obj->get_user_list( user_list => "$uid1" ), $uid1 );
    user_listed_ok( $nt_obj->get_user_list( user_list => "$uid2" ), $uid2 );
}

sub test_delete_users {

    bad_id_ok( 'user_list', sub { $nt_obj->delete_users( user_list => shift ) }, '', 'abc', '0' );
}

sub test_secure_compare {

    # equal strings
    ok( NicToolServer::User::_secure_compare( 'abc',    'abc' ),    'equal short' );
    ok( NicToolServer::User::_secure_compare( 'a' x 64, 'a' x 64 ), 'equal long' );
    ok( NicToolServer::User::_secure_compare( '',       '' ),       'equal empty' );

    # unequal same length
    ok( !NicToolServer::User::_secure_compare( 'abc', 'abd' ), 'differ last byte' );
    ok( !NicToolServer::User::_secure_compare( 'xbc', 'abc' ), 'differ first byte' );

    # different length must not match
    ok( !NicToolServer::User::_secure_compare( 'abc', 'abcd' ), 'shorter vs longer' );
    ok( !NicToolServer::User::_secure_compare( '',    'a' ),    'empty vs non-empty' );

    # undef inputs return false, never die
    ok( !NicToolServer::User::_secure_compare( undef, 'abc' ), 'undef a' );
    ok( !NicToolServer::User::_secure_compare( 'abc', undef ), 'undef b' );
    ok( !NicToolServer::User::_secure_compare( undef, undef ), 'undef both' );

    # high-byte / unicode-ish bytes
    ok( NicToolServer::User::_secure_compare( "\xff\x00\xff",  "\xff\x00\xff" ), 'binary equal' );
    ok( !NicToolServer::User::_secure_compare( "\xff\x00\xff", "\xff\x01\xff" ), 'binary differ' );
}

sub test_valid_password {
    my $user = bless {}, 'NicToolServer::User';
    my ( $pass, $salt ) = ( 'S3cret!pass', 'abcdefghijklmnop' );

    # self-describing "iterations$hexHash" rows as the v3 api writes them;
    # fixtures built via Crypt::KeyDerivation, not get_pbkdf2_hash
    for my $cost ( 5_000, 220_000 ) {
        my $stored = $cost . '$'
            . unpack( "H*", Crypt::KeyDerivation::pbkdf2( $pass, $salt, $cost, 'SHA512' ) );
        ok( $user->valid_password( $pass, $stored, 'u@example.com', $salt ),
            "self-describing cost $cost accepts correct password"
        );
        ok( !$user->valid_password( 'wrong', $stored, 'u@example.com', $salt ),
            "self-describing cost $cost rejects wrong password" );
    }

    # stored cost is untrusted input: refuse amplification beyond v3's cap,
    # and refuse a zero cost
    my $over_cap = '1000001$' . ( 'ab' x 32 );
    ok( !$user->valid_password( $pass, $over_cap, 'u@example.com', $salt ),
        'self-describing cost above cap rejected' );
    ok( !$user->valid_password( $pass, "0\$" . ( 'ab' x 32 ), 'u@example.com', $salt ),
        'self-describing zero cost rejected' );

    # malformed hex length must not match anything
    ok( !$user->valid_password( $pass, "5000\$deadbeef", 'u@example.com', $salt ),
        'self-describing short hash rejected' );

    # a self-describing mismatch falls through to LDAP instead of returning 0
    {
        my $ldap_user = bless { ldap_hit => 0 }, 'NicToolServer::User';
        no warnings 'redefine';
        local *NicToolServer::User::verify_ldap_user = sub { $_[0]->{ldap_hit} = 1; return 1 };
        local $NicToolServer::ldap_servers           = ['ldap.example.com'];
        my $stored = "220000\$"
            . unpack( "H*", Crypt::KeyDerivation::pbkdf2( $pass, $salt, 220_000, 'SHA512' ) );
        ok( $ldap_user->valid_password( 'wrong', $stored, 'u@example.com', $salt ),
            'self-describing mismatch falls through to LDAP' );
        ok( $ldap_user->{ldap_hit}, 'LDAP was consulted on local hash mismatch' );
    }

    # legacy raw PBKDF2-5000 hex rows still verify
    my $legacy = $user->get_pbkdf2_hash( $pass, $salt );
    ok( $user->valid_password( $pass, $legacy, 'u@example.com', $salt ),
        'legacy PBKDF2-5000 accepts correct password' );
    ok( !$user->valid_password( 'wrong', $legacy, 'u@example.com', $salt ),
        'legacy PBKDF2-5000 rejects wrong password' );
}
