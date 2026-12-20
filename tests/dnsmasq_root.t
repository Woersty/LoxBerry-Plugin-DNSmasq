#!/usr/bin/perl
# Static tests for the root helper (sbin/dnsmasq-root), the sudoers file and the
# root-run scripts. Nothing here executes a root sub-command: valid commands are
# only run when the test is NOT root, where the helper must refuse with exit 77.
# Run: perl tests/dnsmasq_root.t

use strict;
use warnings;
use Test::More;
use FindBin;

my $root   = "$FindBin::Bin/..";
my $helper = "$root/sbin/dnsmasq-root";

sub read_file {
    my ($path) = @_;
    open(my $fh, '<', $path) or die "Cannot read $path: $!";
    local $/;
    return <$fh>;
}

# Runs bash with the helper sourced, calls $fn with $input on stdin.
# Returns (stdout, stderr).
sub call_fn {
    my ($fn, $input) = @_;
    my $in = "$FindBin::Bin/.tmp_input_$$";
    open(my $o, '>', $in) or die $!;
    print $o $input;
    close $o;
    my $err = "$in.err";
    my $out = `bash -c 'source "$helper"; $fn < "$in" 2> "$err"'`;
    my $e = -s $err ? read_file($err) : '';
    unlink $in, $err;
    return ($out, $e);
}

sub run_helper {
    my @args = @_;
    my $cmd = join(' ', 'bash', "'$helper'", @args, '2>&1');
    my $out = `$cmd`;
    return ($? >> 8, $out);
}

# --- Whitelist: harmless options pass --------------------------------------
my ($out, $err) = call_fn('filter_cfg', <<'CFG');
no-hosts 
bogus-priv
# comment
server=1.1.1.1#53
dhcp-range=192.168.178.2,192.168.178.253,30m
dhcp-option=option:router,192.168.178.1
dhcp-host=11:22:33:44:55:66,example,30m              #.222
address=/weather.loxone.com/192.168.1.5
CFG
is($err, '', 'valid configuration: no warnings');
is($out, join("\n",
    'no-hosts', 'bogus-priv', 'server=1.1.1.1#53',
    'dhcp-range=192.168.178.2,192.168.178.253,30m',
    'dhcp-option=option:router,192.168.178.1',
    'dhcp-host=11:22:33:44:55:66,example,30m',
    'address=/weather.loxone.com/192.168.1.5') . "\n",
    'valid configuration: comments removed, lines kept');

# --- Whitelist: code execution and file options are rejected ----------------
for my $bad ('dhcp-script=/opt/loxberry/x.sh', 'dhcp-luascript=/x.lua',
             'conf-file=/opt/loxberry/config/x', 'conf-dir=/opt/loxberry/config',
             'user=root', 'group=root', 'log-facility=/etc/passwd', 'pid-file=/etc/x',
             'dhcp-leasefile=/etc/x', 'addn-hosts=/etc/shadow', 'hostsdir=/x',
             'resolv-file=/x', 'dhcp-hostsfile=/x', 'dhcp-optsfile=/x',
             'enable-tftp', 'tftp-root=/', 'read-ethers', 'dhcp-script = /x',
             'dhcp-script', 'no-hosts=1', 'domain=', 'server=1.1.1.1;id',
             'server=$(id)', 'server=`id`', 'address=/a/b\\c', 'server="x"') {
    my ($o, $e) = call_fn('filter_cfg', "$bad\n");
    is($o, '', "rejected: $bad");
    like($e, qr/rejected/, "warning for: $bad");
}

# --- Mixed file: only the bad line is dropped -------------------------------
($out, $err) = call_fn('filter_cfg', "no-hosts\ndhcp-script=/x\nbogus-priv\n");
is($out, "no-hosts\nbogus-priv\n", 'mixed file: dhcp-script dropped, rest kept');

# --- Hosts file --------------------------------------------------------------
($out, $err) = call_fn('filter_hosts', "192.168.1.5 a b.c\n# x\n999.1.1.1 x\n1.2.3.4 bad_name\n1.2.3.4 ok # c\n");
is($out, "192.168.1.5 a b.c\n1.2.3.4 ok\n", 'hosts: valid lines kept, invalid dropped');

# --- Helper command line -----------------------------------------------------
my ($rc, $o) = run_helper();
is($rc, 64, 'no command: usage');
($rc, $o) = run_helper('rm -rf /');
is($rc, 64, 'unknown command: usage');
($rc, $o) = run_helper('apply', 'extra');
is($rc, 64, 'extra argument: usage');
SKIP: {
    skip 'running as root, would execute the command', 2 if $> == 0;
    ($rc, $o) = run_helper('apply');
    is($rc, 77, 'valid command as non-root: refused (77)');
    ($rc, $o) = run_helper('remove');
    is($rc, 77, 'remove as non-root: refused (77)');
}

# --- sudoers: exactly one rule, only the helper -----------------------------
my @rules = grep { !/^\s*(#|$)/ } split /\n/, read_file("$root/sudoers/sudoers");
is(scalar @rules, 1, 'sudoers: exactly one active rule');
like($rules[0], qr{^%loxberry ALL = NOPASSWD: REPLACELBHOMEDIR/sbin/plugins/dnsmasq/dnsmasq-root$},
     'sudoers: only the root-owned helper, no arguments wildcard');

# --- Root-run scripts must not run loxberry-writable code as root -----------
my $daemon = read_file("$root/daemon/daemon");
unlike($daemon, qr/REPLACELBPCONFIGDIR|REPLACELBPLOGDIR|modify\.me/, 'daemon: no config/log folder access as root');
like($daemon, qr{runuser -u loxberry}, 'daemon: control server is started as loxberry');
my $uninstall = read_file("$root/uninstall/uninstall");
unlike($uninstall, qr/REPLACELBPHTMLAUTHDIR|REPLACELBPCONFIGDIR|REPLACELBPBINDIR/, 'uninstall: no plugin folder code as root');
unlike($uninstall, qr/kill -9/, 'uninstall: no kill -9 on parsed ps output');
my $cgi = read_file("$root/webfrontend/htmlauth/bin/server_control.pl");
unlike($cgi, qr{service dnsmasq (?:stop|start|restart)|system/daemons/plugins}, 'server_control: root actions only via helper');
like($cgi, qr/LocalHost => '127\.0\.0\.1'/, 'server_control: listens on localhost only');

# --- Shell syntax -------------------------------------------------------------
for my $f ('sbin/dnsmasq-root', 'daemon/daemon', 'uninstall/uninstall', 'postroot.sh') {
    system("bash -n '$root/$f'");
    is($? >> 8, 0, "bash -n $f");
}

done_testing();
