#!/usr/bin/perl
# Offline tests for the DNSmasq plugin: root helper (validation, whitelist, config
# generation), configuration migration, templates/language files and the scripts
# that run as root. Nothing here executes a root sub-command; no network access.
# Run: perl tests/dnsmasq_root.t
use strict;
use warnings;
use Test::More;
use FindBin;
use File::Temp qw(tempdir);
use JSON::PP ();

my $root = "$FindBin::Bin/..";
sub read_file { my ($p) = @_; open(my $fh, '<', $p) or die "Cannot read $p: $!"; local $/; my $d = <$fh>; $d =~ s/\r//g; return $d; }

# --- Load the helper (it does not run main when loaded) --------------------------
{ package main; do "$root/sbin/dnsmasq-root" or die "load helper: $@ $!"; }
ok(defined &main::build, 'helper loads without running');

# --- Whitelist (free-text options) -------------------------------------------------
my ($ok, $rej) = main::filter_extra(<<'CFG');
no-hosts 
bogus-priv
# comment
server=1.1.1.1#53
dhcp-host=11:22:33:44:55:66,example,30m              #.222
address=/weather.loxone.com/192.168.1.5
CFG
is_deeply($ok, ['no-hosts', 'bogus-priv', 'server=1.1.1.1#53', 'dhcp-host=11:22:33:44:55:66,example,30m',
                'address=/weather.loxone.com/192.168.1.5'], 'whitelist: valid lines kept, comments removed');
is(scalar @$rej, 0, 'whitelist: nothing rejected');

for my $bad ('dhcp-script=/opt/loxberry/x.sh', 'dhcp-luascript=/x.lua', 'conf-file=/opt/loxberry/config/x',
             'conf-dir=/opt/loxberry/config', 'user=root', 'group=root', 'log-facility=/etc/passwd',
             'pid-file=/etc/x', 'dhcp-leasefile=/etc/x', 'addn-hosts=/etc/shadow', 'hostsdir=/x',
             'resolv-file=/x', 'dhcp-hostsfile=/x', 'dhcp-optsfile=/x', 'enable-tftp', 'tftp-root=/',
             'read-ethers', 'dhcp-script = /x', 'dhcp-script', 'no-hosts=1', 'domain=',
             'server=1.1.1.1;id', 'server=$(id)', 'server=`id`', 'address=/a/b\\c', 'server="x"',
             "dhcp-script\t=\t/x") {
    my ($o, $r) = main::filter_extra("$bad\n");
    is_deeply($o, [], "rejected: $bad");
    is(scalar @$r, 1, "reported: $bad");
}
# dnsmasq splits lines longer than 1024 bytes: the tail would become an option of its own
{
    my $head = 'txt-record=a,';
    my ($o, $r) = main::filter_extra($head . ('x' x (1024 - length $head)) . "dhcp-script=/tmp/evil\n");
    is_deeply($o, [], 'long line: not accepted');
    is($r->[0]{reason}, 'line_too_long', 'long line: reported');
    ($o) = main::filter_extra($head . ('x' x (1000 - length $head)) . "\n");
    is(scalar @$o, 1, 'line of 1000 bytes: accepted');
}
($ok, $rej) = main::filter_extra("no-hosts\ndhcp-script=/x\nbogus-priv\n");
is_deeply($ok, ['no-hosts', 'bogus-priv'], 'mixed: only the bad line is dropped');
is($rej->[0]{line}, 2, 'mixed: line number reported');
is($rej->[0]{option}, 'dhcp-script', 'mixed: option name reported');

# --- Structured configuration -> dnsmasq lines ------------------------------------
{ package main; require "$root/bin/lib/DNSmasqPlugin.pm" if 0; }
unshift @INC, "$root/bin/lib";
require DNSmasqPlugin;
my $cfg = DNSmasqPlugin::defaults();
$cfg->{DNS}{domain} = 'home.lan';
$cfg->{DNS}{upstream} = ['1.1.1.1', '192.168.1.1'];
$cfg->{DHCP} = { %{ $cfg->{DHCP} }, enabled => JSON::PP::true, range_start => '192.168.1.100', range_end => '192.168.1.200',
    lease_time => '12h', router => '192.168.1.1', dns_servers => ['192.168.1.2'],
    static => [{ mac => 'aa:bb:cc:dd:ee:ff', ip => '192.168.1.50', name => 'printer', lease_time => '' }] };
$cfg->{HOSTS} = [{ ip => '192.168.1.10', names => 'nas nas.home.lan' }];
$cfg->{EXTRA} = "cache-size=300\ndhcp-script=/tmp/evil\n";
my $b = main::build($cfg);
is_deeply($b->{errors}, [], 'build: valid configuration has no errors');
my $conf = main::render_conf($b);
like($conf, qr{^dhcp-leasefile=/var/lib/dnsmasq-loxberry/dnsmasq\.leases$}m, 'build: lease file in root-owned folder');
like($conf, qr{^addn-hosts=/etc/dnsmasq-loxberry/hosts$}m, 'build: hosts file in root-owned folder');
like($conf, qr{^dhcp-range=192\.168\.1\.100,192\.168\.1\.200,12h$}m, 'build: dhcp-range');
like($conf, qr{^dhcp-host=aa:bb:cc:dd:ee:ff,192\.168\.1\.50,printer$}m, 'build: static lease');
like($conf, qr{^server=1\.1\.1\.1$}m, 'build: upstream server');
like($conf, qr{^cache-size=300$}m, 'build: extra option accepted');
unlike($conf, qr/dhcp-script/, 'build: dhcp-script from extra options never reaches the config');
is(scalar @{ $b->{rejected} }, 1, 'build: rejected extra line reported');
is_deeply($b->{hosts}, ['192.168.1.10 nas nas.home.lan'], 'build: hosts');

# Invalid structured values are errors; nothing is generated from them
for my $case (
    [ 'DNS.domain',        sub { $_[0]{DNS}{domain} = 'bad domain;id' } ],
    [ 'DNS.upstream[1]',   sub { $_[0]{DNS}{upstream} = ['1.1.1.1;rm'] } ],
    [ 'DHCP.range_start',  sub { $_[0]{DHCP}{range_start} = '999.1.1.1' } ],
    [ 'DHCP.lease_time',   sub { $_[0]{DHCP}{lease_time} = '12h,dhcp-script=/x' } ],
    [ 'DHCP.router',       sub { $_[0]{DHCP}{router} = '1.1.1.1,2.2.2.2' } ],
    [ 'DHCP.static[1].mac', sub { $_[0]{DHCP}{static}[0]{mac} = 'zz' } ],
    [ 'DHCP.static[1].name', sub { $_[0]{DHCP}{static}[0]{name} = "x\ndhcp-script=/x" } ],
    [ 'HOSTS[1].ip',       sub { $_[0]{HOSTS}[0]{ip} = '1.2.3' } ],
    [ 'HOSTS[1].names',    sub { $_[0]{HOSTS}[0]{names} = 'bad_name' } ],
    [ 'DNS.cache_size',    sub { $_[0]{DNS}{cache_size} = '1;x' } ],
    [ 'DNS.interfaces',    sub { $_[0]{DNS}{interfaces} = ['eth0 --x'] } ],
) {
    my $c = JSON::PP->new->decode(JSON::PP->new->encode($cfg));
    $case->[1]->($c);
    my $r = main::build($c);
    ok((grep { $_->{field} eq $case->[0] } @{ $r->{errors} }), "build: error for $case->[0]");
}
# no injected line in any generated output
for my $line (@{ $b->{lines} }) { unlike($line, qr/script|conf-file|conf-dir/, "no dangerous line: $line"); }

# --- Missing nmap: notice only, no error ------------------------------------------------
{
    no warnings qw(redefine once);
    my $json = JSON::PP->new->canonical->encode($cfg);
    local *main::read_as_lbuser = sub { return $json };
    local *main::have_nmap = sub { return 0 };
    my $r = main::cmd_apply('unused', 1);
    ok($r->{ok}, 'nmap missing: not an error');
    ok((grep { $_ eq 'dhcp_probe_unavailable' } @{ $r->{messages} }), 'nmap missing with DHCP: reported');
    local *main::have_nmap = sub { return 1 };
    $r = main::cmd_apply('unused', 1);
    ok(!(grep { $_ eq 'dhcp_probe_unavailable' } @{ $r->{messages} }), 'nmap present: no notice');
    local *main::have_nmap = sub { return 0 };
    my $off = JSON::PP->new->decode($json);
    $off->{DHCP}{enabled} = JSON::PP::false;
    $json = JSON::PP->new->encode($off);
    $r = main::cmd_apply('unused', 1);
    ok(!(grep { $_ eq 'dhcp_probe_unavailable' } @{ $r->{messages} }), 'nmap missing without DHCP: no notice');
}

# --- Upgrade ("legacy"): install the settings before the old init script block is removed ------
SKIP: {
    skip 'needs Linux', 17 unless $^O eq 'linux';
    my $d = tempdir(CLEANUP => 1);
    my $c = "$d/dnsmasq.d";
    local %main::P = (%main::P, confdir => $c, conffile => "$c/loxberry-dnsmasq.conf",
        hostsdir => "$d/h", hostsfile => "$d/h/hosts", statedir => "$d/s", leasefile => "$d/s/l", status => "$d/s/st",
        initsrv => "$d/init", maincfg => "$d/dnsmasq.conf", defaults => "$d/default", systemd_helper => "$d/systemd-helper");
    mkdir $c or die;
    my $write = sub { my ($p, $t) = @_; open(my $o, '>', $p) or die "$p: $!"; print $o $t; close $o; };
    # fake dnsmasq: fails for a "bad" file of others, for a bad own file, or if both do not fit together
    my $bin = tempdir(CLEANUP => 1);
    $write->("$bin/dnsmasq", <<"SH");
#!/bin/sh
own='$c/loxberry-dnsmasq.conf'
case "\$*" in
*--conf-dir=*) [ -e '$c/zz-bad.conf' ] && exit 1
    [ -e '$c/zz-conflict.conf' ] && [ -e "\$own" ] && exit 1 ;;
*--conf-file=*) grep -q '^cache-size=666' "\$own" && exit 1 ;;
esac
grep -qs '^cache-size=666' "\$own" && exit 1
exit 0
SH
    chmod 0755, "$bin/dnsmasq";
    local $ENV{PATH} = "$bin:$ENV{PATH}";

    my $block = "#!/bin/sh\n#### Start LoxBerry-Plugin DNSmasq\nDNSMASQ_OPTS=--conf-file=/x\n#### End LoxBerry-Plugin DNSmasq\necho rest\n";
    my $on = JSON::PP->new->decode(JSON::PP->new->encode($cfg));
    $on->{MAIN}{enabled} = JSON::PP::true;
    $on->{EXTRA} = '';
    my ($json, @service, $r);
    no warnings qw(redefine once);
    local *main::read_as_lbuser = sub { return $json };
    local *main::restart_dnsmasq = sub { push @service, 'restart'; 1 };
    local *main::stop_dnsmasq = sub { push @service, 'stop'; 1 };
    local *main::active_dnsmasq = sub { 1 };
    local *main::have_nmap = sub { push @service, 'nmap'; 1 };

    # state: exit status of the report, messages, error reasons, files, block, service/nmap calls
    my $run = sub {
        my (%o) = @_;
        unlink glob("$c/*"), $main::P{hostsfile}, $main::P{systemd_helper};
        $write->($main::P{initsrv}, exists $o{init} ? $o{init} : $block);
        my $data = JSON::PP->new->decode(JSON::PP->new->encode($on));
        $o{change}->($data) if $o{change};
        $json = exists $o{json} ? $o{json} : JSON::PP->new->encode($data);
        $o{files}->() if $o{files};
        @service = ();
        $r = eval { main::cmd_legacy('unused') };
        return 'no cmd_legacy' unless $r;
        return join ' | ', "ok=$r->{ok}", "@{ $r->{messages} }", join(' ', map { $_->{reason} } @{ $r->{errors} }),
            (-e $main::P{conffile} ? 'conf' : 'noconf'),
            (read_file($main::P{initsrv}) =~ /LoxBerry-Plugin/ ? 'block' : 'noblock'), "@service";
    };
    my $taken = 'ok=1 | settings_installed legacy_done |  | conf | noblock | ';

    is($run->(), $taken, 'upgrade, init script in use: installed, block removed, no restart/stop/nmap');
    like(-e $main::P{conffile} ? read_file($main::P{conffile}) . read_file($main::P{hostsfile}) : '',
        qr/^dhcp-range=.*^192\.168\.1\.10 nas/ms, 'upgrade: DHCP and hosts are in the installed files');
    {
        my $seen;
        my $real = \&main::write_atomic;
        local *main::write_atomic = sub { $seen = -e $main::P{conffile} if $_[0] eq $main::P{initsrv}; return $real->(@_) };
        is($run->() . ' | ' . ($seen ? 'conf first' : 'block first'), "$taken | conf first", 'upgrade: block removed only after the files are written');
    }
    is($run->(change => sub { $_[0]{MAIN}{enabled} = JSON::PP::false }), 'ok=1 | legacy_done |  | noconf | noblock | ',
        'upgrade, plugin disabled: nothing installed, block removed');
    is($run->(files => sub { $write->($main::P{systemd_helper}, '') }), 'ok=1 | legacy_done |  | noconf | noblock | ',
        'upgrade, Debian 12+ (block not in use): nothing installed, so no restart activates DHCP');
    is($run->(init => "#!/bin/sh\necho rest\n"), 'ok=1 | legacy_done |  | noconf | noblock | ', 'no old block (new install): nothing installed');
    for my $case ([ 'unchanged', "old\n", "old\n" ], [ 'changed settings', "other\n", "other\n" ]) {
        my $res = $run->(init => "#!/bin/sh\n", files => sub { $write->($main::P{conffile}, $case->[1]) });
        is($res . ' | ' . read_file($main::P{conffile}), "ok=1 | legacy_done |  | conf | noblock |  | $case->[2]",
            "update of a new version ($case->[0]): installed file not touched");
    }
    is($run->(change => sub { $_[0]{DHCP}{range_start} = 'x' }), 'ok=0 | legacy_done | invalid_ip | noconf | noblock | ',
        'upgrade, invalid settings: reported, nothing installed, block removed');
    is($run->(json => undef), 'ok=0 | legacy_done | config_unreadable | noconf | noblock | ', 'upgrade, settings unreadable: reported');
    is($run->(change => sub { $_[0]{DNS}{cache_size} = '666' }), 'ok=0 | previous_restored legacy_done | dnsmasq_test_failed | noconf | noblock | ',
        'upgrade, dnsmasq rejects the new file: withdrawn, block removed');
    is($run->(files => sub { $write->("$c/zz-bad.conf", "x\n") }),
        'ok=0 | settings_installed legacy_done | dnsmasq_test_failed_other | conf | noblock | ',
        'upgrade, broken file of others: reported, own tested file stays');
    is($run->(files => sub { $write->("$c/zz-conflict.conf", "x\n") }),
        'ok=0 | previous_restored legacy_done | dnsmasq_test_failed_other | noconf | noblock | ',
        'upgrade, own file does not fit a file of others: withdrawn, dnsmasq can still start');
    is($run->(change => sub { $_[0]{EXTRA} = "dhcp-script=/x\n" }), 'ok=1 | settings_installed lines_rejected legacy_done |  | conf | noblock | ',
        'upgrade: rejected advanced line is announced');
    my $target = "$d/old.cfg";
    $write->($target, "no-hosts\n");
    my $link = "$c/dnsmasq_plugin.conf";
    is($run->(files => sub { symlink($target, $link) or die }) . (-l $link ? ' link' : ' nolink') . (-f $target ? ' target' : ''),
        "$taken nolink target", 'upgrade with old symlink: link removed, target kept');
    is($run->(files => sub { symlink($target, $link) or die; $write->($main::P{systemd_helper}, '') }) . (-l $link ? ' link' : ' nolink'),
        'ok=1 | legacy_done |  | noconf | noblock |  link', 'Debian 12+ with old symlink: left until the next boot or save');
    {
        local *main::write_atomic = sub { return 0 };
        is($run->(change => sub { $_[0]{MAIN}{enabled} = JSON::PP::false }), 'ok=0 |  | write_failed | noconf | block | ',
            'old block cannot be removed: reported');
    }
}

# --- The JSON report is the only output (have_nmap must not print the path) -------------------
SKIP: {
    skip 'needs Linux', 1 unless $^O eq 'linux';
    my $d = tempdir(CLEANUP => 1);
    open(my $o, '>', "$d/nmap") or die; print $o "#!/bin/sh\n"; close $o; chmod 0755, "$d/nmap";
    open($o, '>', "$d/cfg.json") or die; print $o JSON::PP->new->encode($cfg); close $o;
    open($o, '>', "$d/run.pl") or die;
    print $o "do '$root/sbin/dnsmasq-root' or die; no warnings; *main::read_as_lbuser = \\&main::slurp;\n",
        "print JSON::PP->new->canonical->encode(main::cmd_apply('$d/cfg.json', 1)), \"\\n\";\n";
    close $o;
    my @out = `PATH='$d':"\$PATH" perl '$d/run.pl'`;
    is(join('', map { /^\{.*\}$/ ? "json\n" : $_ } @out), "json\n", 'DHCP with nmap: stdout is exactly one JSON line');
}

# --- Helper command line (non-root: refuses) ------------------------------------------
sub run_helper { my $o = `perl '$root/sbin/dnsmasq-root' @_ 2>&1`; return ($? >> 8, $o); }
my ($rc) = run_helper();
is($rc, 64, 'no command: usage');
($rc) = run_helper('rm -rf /');
is($rc, 64, 'unknown command: usage');
($rc) = run_helper('apply', 'extra');
is($rc, 64, 'extra argument: usage');
SKIP: {
    skip 'running as root, would execute the command', 2 if $> == 0;
    ($rc) = run_helper('apply');
    is($rc, 77, 'apply as non-root: refused (77)');
    ($rc) = run_helper('remove');
    is($rc, 77, 'remove as non-root: refused (77)');
}

# --- Migration of the old configuration ---------------------------------------------
my $dir = tempdir(CLEANUP => 1);
sub put { my ($n, $c) = @_; open(my $o, '>', "$dir/$n") or die $!; print $o $c; close $o; }
put('DNSmasq.cfg', "CONTROL_PORT=50003\nDNSMASQ_USE=on\nSORT_BY_IP=off\n");
put('DNSmasq_dnsmasq.cfg', <<'OLD');
no-hosts 
no-resolv  
bogus-priv
domain=woersty
server=192.168.178.1
local=/woersty/
expand-hosts

dhcp-range=192.168.178.2,192.168.178.253,30m
dhcp-option=option:router,192.168.178.1
dhcp-option=option:ntp-server,130.149.7.7
dhcp-host=11:22:33:44:55:66,example,30m              #.222
dhcp-host=aa:bb:cc:dd:ee:ff,192.168.178.40
dhcp-script=/opt/loxberry/evil.sh
conf-dir=/etc/dnsmasq.d/,*.conf
user=dnsmasq
OLD
put('DNSmasq_hosts.cfg', "192.168.178.222 example\n# c\n192.168.178.223 a b # x\n");
my $m = DNSmasqPlugin::migrate_legacy($dir);
ok($m, 'migration: old configuration found');
ok(-e "$dir/pluginconfig.json", 'migration: pluginconfig.json written');
ok(-e "$dir/DNSmasq_dnsmasq.cfg", 'migration: old files untouched');
ok($m->{MAIN}{enabled}, 'migration: enabled');
is($m->{DNS}{domain}, 'woersty', 'migration: domain');
is_deeply($m->{DNS}{upstream}, ['192.168.178.1'], 'migration: upstream');
is($m->{DHCP}{range_start}, '192.168.178.2', 'migration: dhcp range');
is($m->{DHCP}{lease_time}, '30m', 'migration: lease time');
is($m->{DHCP}{router}, '192.168.178.1', 'migration: router');
is_deeply($m->{DHCP}{ntp_servers}, ['130.149.7.7'], 'migration: ntp');
is(scalar @{ $m->{DHCP}{static} }, 2, 'migration: static leases');
is($m->{DHCP}{static}[1]{ip}, '192.168.178.40', 'migration: static lease without name');
is_deeply($m->{HOSTS}[1], { ip => '192.168.178.223', names => 'a b' }, 'migration: hosts');
is($m->{EXTRA}, 'dhcp-script=/opt/loxberry/evil.sh', 'migration: only the dangerous line stays visible, system lines dropped');
my $mb = main::build($m);
is_deeply($mb->{errors}, [], 'migration: result passes the helper validation');
is(scalar @{ $mb->{rejected} }, 1, 'migration: dhcp-script is rejected by the helper');
unlike(main::render_conf($mb), qr/dhcp-script/, 'migration: dhcp-script not in the generated config');
my $again = DNSmasqPlugin::load($dir);
is($again->{DNS}{domain}, 'woersty', 'load: reads the migrated JSON');
my $empty = tempdir(CLEANUP => 1);
ok(!DNSmasqPlugin::migrate_legacy($empty), 'migration: nothing to do without old files');
ok(DNSmasqPlugin::defaults()->{DNS}, 'load: defaults on a fresh install');

# --- Coexistence with Weather4Lox (/etc/dnsmasq.d/weather4lox.conf) ---------------------------
{
    my $d = tempdir(CLEANUP => 1);
    local %main::P = (%main::P, confdir => "$d/dnsmasq.d", conffile => "$d/dnsmasq.d/loxberry-dnsmasq.conf",
        hostsdir => "$d/h", hostsfile => "$d/h/hosts", statedir => "$d/s", leasefile => "$d/s/l", status => "$d/s/st",
        maincfg => "$d/dnsmasq.conf", defaults => "$d/default");
    mkdir "$d/dnsmasq.d"; mkdir "$d/h";
    my $w4lconf = "$d/dnsmasq.d/weather4lox.conf";
    for my $f ($main::P{conffile}, $main::P{hostsfile}, $w4lconf) { open(my $o, '>', $f) or die; print $o "x\n"; close $o; }
    my $target = "$d/legacy.cfg";
    open(my $legacy, '>', $target) or die;
    print $legacy "local=/home.test/\n";
    close $legacy;
    my $link = "$d/dnsmasq.d/dnsmasq_plugin.conf";
    symlink($target, $link) or die;
    no warnings "once";
    local $main::DRY_SERVICES = 1;
    my $r = main::cmd_stop();
    is_deeply($r->{messages}, ['stopped'], 'stop: allowed with weather4lox.conf, the web interface warns');
    ok(-f $main::P{conffile} && -f $main::P{hostsfile} && -f $w4lconf && -l $link, 'stop leaves all configuration intact');
    unlink $w4lconf;
    is(main::cmd_restart()->{errors}[0]{reason}, 'legacy_config_present', 'restart does not load the old symlink');
    open(my $w4l, '>', $w4lconf) or die;
    print $w4l "address=/x/192.0.2.9\n";
    close $w4l;
    $r = main::cmd_deactivate();
    is_deeply($r->{messages}, ['deactivated'], 'deactivation is distinct from stopping');
    ok(!-e $main::P{conffile} && !-e $main::P{hostsfile}, 'deactivate withdraws only generated files');
    ok(!-l $link && -f $target, 'deactivate removes the old link and keeps its target');
    $r = main::cmd_remove();
    ok(-f $w4lconf, 'remove (uninstall): weather4lox.conf is not removed');

    is_deeply([main::test_args_full()], ['dnsmasq', '--test', "--conf-dir=$d/dnsmasq.d,*.conf"],
        'dnsmasq --test reads the conf directory explicitly (Debian passes it only via /etc/default/dnsmasq)');
    like(join(' ', main::test_args_own()), qr{--conf-file=\Q$d\E/dnsmasq\.d/loxberry-dnsmasq\.conf$}, 'own file is tested alone');
    SKIP: {
        skip 'needs a POSIX shell', 8 if $^O eq 'MSWin32';
        # fake dnsmasq: "bad" file in the conf dir makes the full test fail, the own file alone is fine
        my $bin = tempdir(CLEANUP => 1);
        open(my $o, '>', "$bin/dnsmasq") or die;
        print $o "#!/bin/sh\ncase \"\$*\" in *--conf-dir=*) [ -e '$d/dnsmasq.d/zz-bad.conf' ] && { echo 'bad option at line 1 of zz-bad.conf'; exit 1; };; esac\ncase \"\$*\" in *--conf-file=*) grep -q bogus '$main::P{conffile}' && exit 1;; esac\nexit 0\n";
        close $o; chmod 0755, "$bin/dnsmasq";
        local $ENV{PATH} = "$bin:$ENV{PATH}";
        my ($rc, $out, $own) = main::test_dnsmasq();
        is($rc, 0, 'test_dnsmasq: ok if all files are fine');
        is_deeply(main::cmd_restart()->{messages}, ['restarted'], 'restart works with a valid configuration');
        open($o, '>', "$d/dnsmasq.d/zz-bad.conf") or die; print $o "x\n"; close $o;
        ($rc, $out, $own) = main::test_dnsmasq();
        isnt($rc, 0, 'test_dnsmasq: another file in the conf directory makes it fail');
        like($out, qr/zz-bad\.conf/, 'test_dnsmasq: output names the file');
        is($own, 1, 'test_dnsmasq: own file is reported as fine');
        is(main::cmd_restart()->{errors}[0]{reason}, 'restart_config_invalid', 'restart refuses an invalid configuration');
        open($o, '>', $main::P{conffile}) or die; print $o "bogus\n"; close $o;
        ($rc, $out, $own) = main::test_dnsmasq();
        isnt($rc, 0, 'test_dnsmasq: fails with own bad file');
        is($own, 0, 'test_dnsmasq: own file is reported as bad');
    }
}

# --- Files of others: what is warned about, what is shown --------------------------------
{
    my $d = tempdir(CLEANUP => 1);
    my $c = "$d/dnsmasq.d";
    mkdir $c or die;
    local %main::P = (%main::P, confdir => $c, conffile => "$c/loxberry-dnsmasq.conf",
        maincfg => "$d/dnsmasq.conf", defaults => "$d/default");
    no warnings 'once';
    local $main::DRY_SERVICES = 1;
    my $write = sub { my ($p, $t) = @_; open(my $o, '>', $p) or die "$p: $!"; print $o $t; close $o; chmod 0644, $p; };
    my $listed = sub { join ' ', map { $_->{name} . ($_->{active} ? '' : '(off)') } @{ main::other_configs() } };
    my $readme = "# All files in this directory will be read by dnsmasq as \n# configuration files\n#\n\n";
    my $debian = "#CONFIG_DIR=/nowhere\nCONFIG_DIR=/etc/x\nCONFIG_DIR=$c,.dpkg-dist,.dpkg-old,.dpkg-new\n";

    for my $case ([ 'plugin conf-dir', '', "conf-dir=$c/,*.conf\n" ], [ 'Debian CONFIG_DIR', $debian, "#conf-dir=$c\n" ], [ 'no setting', '', '' ]) {
        my ($label, $def, $main) = @$case;
        unlink glob("$c/*");
        $write->("$d/default", $def);
        $write->("$d/dnsmasq.conf", $main);
        is($listed->(), '', "$label: no foreign file");
        $write->("$c/README", $readme);
        $write->("$c/loxberry-dnsmasq.conf", "no-hosts\n");
        $write->("$c/empty.conf", "\n   # only a comment\n");
        $write->("$c/.hidden.conf", "no-hosts\n");
        $write->("$c/backup.conf~", "no-hosts\n");
        $write->("$c/#edit.conf#", "no-hosts\n");
        is($listed->(), '', "$label: README, comments, own, hidden and backup files do not count");
        $write->("$c/weather4lox.conf", "address=/x/192.0.2.9\n");
        is($listed->(), 'weather4lox.conf', "$label: weather4lox.conf");
        is_deeply(main::cmd_stop()->{messages}, ['stopped'], "$label: stop is not blocked by weather4lox.conf");
        unlink "$c/weather4lox.conf";
        $write->("$c/other.conf", "# c\n  no-hosts\n");
        is($listed->(), 'other.conf', "$label: any other .conf is listed");
        is_deeply(main::cmd_stop()->{messages}, ['stopped'], "$label: stop is not blocked by other files");
    }

    # a name without .conf: read by Debian's default, not with a *.conf filter
    unlink glob("$c/*");
    $write->("$c/extra", "no-hosts\n");
    $write->("$c/old.dpkg-old", "no-hosts\n");
    $write->("$d/default", '');
    $write->("$d/dnsmasq.conf", "conf-dir=$c,*.conf\n");
    is($listed->(), 'extra(off) old.dpkg-old(off)', '*.conf only: other names are listed as not read');
    $write->("$d/default", "CONFIG_DIR=\"$c,.dpkg-dist,.dpkg-old,.dpkg-new\"\n");
    is($listed->(), 'extra old.dpkg-old(off)', 'Debian default plus *.conf line: union of both');

    SKIP: {
        skip 'needs Linux', 11 unless $^O eq 'linux';
        unlink glob("$c/*");
        $write->("$d/default", '');
        $write->("$c/secret.conf", "# comment\n");
        chmod 0600, "$c/secret.conf";
        is($listed->(), 'secret.conf', 'not world-readable: counts as active, whoever asks');
        my $f = DNSmasqPlugin::foreign_files($c, main::other_configs());
        SKIP: {
            skip 'this user can read it', 1 if -r "$c/secret.conf";
            ok(!$f->[0]{readable} && $f->[0]{text} eq '', 'unreadable: no content');
        }
        unlink "$c/secret.conf";
        $write->("$d/target", "no-hosts\nSECRET\n");
        symlink("$d/target", "$c/link.conf") or die;
        symlink("$d/target", "$c/dnsmasq_plugin.conf") or die;
        is($listed->(), 'link.conf', 'link counts, the old plugin link does not');
        $f = DNSmasqPlugin::foreign_files($c, main::other_configs());
        ok(!$f->[0]{readable} && $f->[0]{text} eq '', 'link: content is not shown');
        unlink "$c/link.conf", "$c/dnsmasq_plugin.conf";
        $write->("$c/dnsmasq_plugin.conf", "no-hosts\n");
        is($listed->(), 'dnsmasq_plugin.conf', 'a real file with the old link name is foreign');
        unlink "$c/dnsmasq_plugin.conf";
        mkdir "$c/sub.conf" or die;
        system('mkfifo', "$c/pipe.conf") == 0 or die;
        is($listed->(), '', 'directories and pipes are skipped');
        rmdir "$c/sub.conf"; unlink "$c/pipe.conf";

        # the web interface runs the helper itself, without root
        my $json = `perl '$root/sbin/dnsmasq-root' foreign 2>&1`;
        is($? >> 8, 0, 'foreign: no root needed');
        is(ref eval { JSON::PP->new->decode($json)->{files} }, 'ARRAY', 'foreign: JSON list');

        # HTML stays data, the content and number of files are limited
        my $evil = "<img src=x onerror=alert(1)>.conf";
        $write->("$c/$evil", "address=/x/1.2.3.4 <script>\n");
        $f = DNSmasqPlugin::foreign_files($c, main::other_configs());
        is_deeply([ $f->[0]{name}, $f->[0]{text} ], [ $evil, "address=/x/1.2.3.4 <script>\n" ], 'HTML in name and content: passed as data');
        $write->("$c/big.conf", "no-hosts\n" x 5000);
        $write->("$c/f$_.conf", "no-hosts\n") for 10 .. 40;
        $f = DNSmasqPlugin::foreign_files($c, main::other_configs());
        is(scalar @$f, 20, 'at most 20 files are shown');
        my ($big) = grep { $_->{name} eq 'big.conf' } @$f;
        ok($big->{truncated} && length($big->{text}) == 16384, 'long content is cut');
    }
    like(read_file("$root/webfrontend/html/dnsmasq.js"), qr/el\("pre", \{\}, f\.readable/, 'others: written as text, not as HTML');
}

# --- sudoers: exactly one rule, only the helper -----------------------------------------
my @rules = grep { !/^\s*(#|$)/ } split /\n/, read_file("$root/sudoers/sudoers");
is(scalar @rules, 1, 'sudoers: exactly one active rule');
like($rules[0], qr{^%loxberry ALL = NOPASSWD: REPLACELBHOMEDIR/sbin/plugins/dnsmasq/dnsmasq-root$}, 'sudoers: only the helper');

# --- Scripts run as root must not touch loxberry-writable code -------------------------------
my $daemon = read_file("$root/daemon/daemon");
unlike($daemon, qr/REPLACELBPCONFIGDIR|REPLACELBPLOGDIR|REPLACELBPHTMLAUTHDIR|REPLACELBPBINDIR|modify\.me/, 'daemon: no plugin folder access as root');
my $uninstall = read_file("$root/uninstall/uninstall");
unlike($uninstall, qr/REPLACELBPHTMLAUTHDIR|REPLACELBPCONFIGDIR|REPLACELBPBINDIR|kill -9/, 'uninstall: no plugin folder code as root');
my $postroot = read_file("$root/postroot.sh");
unlike($postroot, qr/REPLACELBPBINDIR|REPLACELBPHTMLAUTHDIR/, 'postroot: no plugin folder code as root');
ok(!-e "$root/dpkg/apt", 'installer: no early APT reinstall');
for my $legacy (qw(DNSmasq.cfg DNSmasq_dnsmasq.cfg DNSmasq_hosts.cfg)) {
    ok(!-e "$root/config/$legacy", "installer: no bundled legacy config $legacy");
}
my $cgi = read_file("$root/webfrontend/htmlauth/index.cgi");
unlike($cgi, qr{service dnsmasq|systemctl (?:stop|start|restart)}, 'cgi: root actions only via helper');
like($cgi, qr{HTTP_X_REQUESTED_WITH}, 'cgi: save needs POST and the request header');
like($cgi, qr/\$q->url_param\('action'\)/, 'cgi: routes JSON POSTs by the query string');
unlike($cgi, qr/\$log->LOG(?!START\b|END\b)\w+/, 'cgi: uses LoxBerry logging methods, not procedural LOG helpers');

# --- postroot.sh on upgrade: old control server is stopped, dnsmasq is left running -----------
SKIP: {
    skip 'needs Linux with bash', 7 unless $^O eq 'linux';
    my $t = tempdir(CLEANUP => 1);
    mkdir "$t/$_" for qw(bin home pkg pkg/sbin);
    my $stub = sub { open(my $o, '>', "$t/bin/$_[0]") or die; print $o "#!/bin/sh\n$_[1]\n"; close $o; chmod 0755, "$t/bin/$_[0]"; };
    $stub->('dpkg-query', "printf installed");
    # "install -d" creates nothing below the real system; the helper copy is a logging stub
    $stub->('install', "for a; do last=\$a; done\ncase \"\$*\" in *\" -d \"*|-d\\ *) mkdir -p \"\$last\";; *) printf '#!/bin/sh\\necho helper \$* >> $t/calls\\n' > \"\$last\"; chmod 755 \"\$last\";; esac");
    $stub->($_, "echo $_ \"\$*\" >> $t/calls") for qw(pkill systemctl service apt-get);
    (my $script = read_file("$root/postroot.sh")) =~ s{/usr/bin/pkill}{pkill}g;
    open(my $o, '>', "$t/postroot.sh") or die; print $o $script; close $o;
    open($o, '>', "$t/pkg/sbin/dnsmasq-root") or die; close $o;
    system("PATH='$t/bin':\"\$PATH\" bash '$t/postroot.sh' x dnsmasq dnsmasq 1 '$t/home' '$t/pkg' >/dev/null 2>&1");
    is($? >> 8, 0, 'postroot: runs through');
    my $calls = -f "$t/calls" ? read_file("$t/calls") : '';
    like($calls, qr{^pkill -f dnsmasq/bin/server_control\.pl$}m, 'postroot: old control server is stopped');
    like($calls, qr{^helper legacy$}m, 'postroot: only the legacy cleanup of the helper is run');
    unlike($calls, qr{^(?:systemctl|service|apt-get)|helper (?:apply|boot|restart|stop|deactivate)}m, 'postroot: dnsmasq is not restarted or stopped');

    # what the helper reports decides the installation output; only exit code 2 and above aborts
    for my $case ([ 'not taken over', 1, '"legacy_done"', qr/^<WARNING> .*could not be taken over/m ],
                  [ 'other file broken', 1, '"settings_installed","legacy_done"', qr/^<OK> DNSmasq settings.*^<WARNING> .*another configuration file/ms ],
                  [ 'taken over, line rejected', 0, '"settings_installed","lines_rejected"', qr/^<OK> DNSmasq settings.*^<WARNING> Some advanced/ms ]) {
        my ($label, $exit, $messages, $expect) = @$case;
        $stub->('install', "for a; do last=\$a; done\ncase \"\$*\" in *\" -d \"*|-d\\ *) mkdir -p \"\$last\";; *) cp '$t/helper' \"\$last\"; chmod 755 \"\$last\";; esac");
        open($o, '>', "$t/helper") or die; print $o "#!/bin/sh\necho '{\"messages\":[$messages]}'\nexit $exit\n"; close $o;
        my $out = `PATH='$t/bin':"\$PATH" bash '$t/postroot.sh' x dnsmasq dnsmasq 1 '$t/home' '$t/pkg' 2>&1`;
        ok($? == 0 && $out =~ $expect, "postroot, $label: installation goes on and says so") or diag($out);
    }
}

# --- Templates and language files ------------------------------------------------------------
sub lang_keys {
    my ($f) = @_;
    my (%k, $sec);
    for my $l (split /\n/, read_file($f)) {
        if ($l =~ /^\[(\w+)\]/) { $sec = $1; next; }
        if ($l =~ /^([A-Za-z0-9_]+)=(.*)$/ && defined $sec) { $k{"$sec.$1"} = $2; }
    }
    return \%k;
}
my $en = lang_keys("$root/templates/lang/language_en.ini");
my $de = lang_keys("$root/templates/lang/language_de.ini");
is_deeply([sort keys %$en], [sort keys %$de], 'language: German and English have the same keys');
is_deeply([grep { $en->{$_} eq '' || $de->{$_} eq '' } sort keys %$en], [], 'language: no empty texts');
my $tpl = read_file("$root/templates/settings.html");
my %used = map { $_ => 1 } $tpl =~ /<TMPL_VAR\s+(UI\.[A-Z0-9_]+)>/g;
is_deeply([grep { !exists $en->{$_} } sort keys %used], [], 'template: all UI texts exist in the language files');
my $js = read_file("$root/webfrontend/html/dnsmasq.js");
my %jsused = map { $_ => 1 } grep { !/_$/ } $js =~ /\btr\("([A-Za-z0-9_]+)"/g;   # "ERR_" + reason is built at runtime
is_deeply([grep { !exists $en->{"JS.$_"} } sort keys %jsused], [], 'js: all texts exist in the language files');
# every error reason the helper and the CGI can produce has a text
for my $r (qw(invalid_hostname invalid_ip invalid_time invalid_mac invalid_interface invalid_number config_unreadable
              config_invalid_json empty_configuration mkdir_failed write_failed dnsmasq_test_failed dnsmasq_test_failed_other start_failed
              helper_failed forbidden_characters option_not_allowed forbidden invalid_json save_failed internal_error request_failed
              http_error unexpected_response server_unreachable
              stop_failed legacy_config_present restart_config_invalid)) {
    ok(exists $en->{"JS.ERR_$r"}, "language: text for reason $r");
}
ok(exists $en->{"JS.MSG_$_"}, "language: text for message $_") for qw(other_dhcp_server dhcp_probe_unavailable);
ok(exists $en->{"JS.$_"}, "language: stop warning $_") for qw(CONFIRM_STOP CONFIRM_STOP_DHCP WARN_FOREIGN WARN_WEATHER4LOX);
like($js, qr/\$\("dm_stop"\)\.disabled = busy \|\| !status \|\| !status\.active;/, 'stop button: only off while busy or stopped');
like($js, qr/window\.confirm\(stopQuestion\(\)\)\) \{ run\("stop"/, 'stop: only after confirming');
ok(-e "$root/webfrontend/html/dnsmasq.css", 'css exists');
my %ids = map { $_ => 1 } $tpl =~ /\bid="([A-Za-z0-9_]+)"/g;
my %jsids = map { $_ => 1 } $js =~ /\$\("([A-Za-z0-9_]+)"\)/g;
is_deeply([grep { !exists $ids{$_} } sort keys %jsids], [], 'js: every element id used exists in the template');
my $ifs = () = $tpl =~ /<TMPL_IF /g; my $endifs = () = $tpl =~ /<\/TMPL_IF>/g;
is($ifs, $endifs, 'template: TMPL_IF blocks are balanced');

# --- Shell/Perl syntax ---------------------------------------------------------------------------
for my $f ('daemon/daemon', 'uninstall/uninstall', 'postroot.sh', 'postinstall.sh', 'postupgrade.sh', 'preupgrade.sh') {
    system("bash -n '$root/$f'");
    is($? >> 8, 0, "bash -n $f");
}
for my $f ('sbin/dnsmasq-root', 'bin/lib/DNSmasqPlugin.pm', 'bin/migrate.pl') {
    system("perl -I'$root/bin/lib' -c '$root/$f' >" . ($^O eq 'MSWin32' ? 'NUL' : '/dev/null') . " 2>&1");
    is($? >> 8, 0, "perl -c $f");
}
SKIP: {
    skip 'node not available', 1 unless system('node --version >/dev/null 2>&1') == 0;
    system("cd '$root' && node -e \"new Function(require('fs').readFileSync('webfrontend/html/dnsmasq.js','utf8'))\"");
    is($? >> 8, 0, 'dnsmasq.js: syntax');
}

done_testing();
