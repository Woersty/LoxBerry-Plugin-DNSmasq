package DNSmasqPlugin;
# Configuration handling of the LoxBerry DNSmasq plugin (runs as user loxberry).
#
# The configuration lives in config/pluginconfig.json. It is only DATA: the
# root-owned helper (sbin/dnsmasq-root) validates every field and generates the
# dnsmasq configuration from it. Nothing in this file is executed as root.
use strict;
use warnings;
use JSON::PP ();
use Fcntl qw(O_RDONLY O_NOFOLLOW O_NONBLOCK);

our $VERSION = '2026.12.20';

sub defaults {
    return {
        MAIN => { enabled => JSON::PP::false, sort_by_ip => JSON::PP::true },
        DNS  => {
            domain => '', local_domain => JSON::PP::true, upstream => [],
            interfaces => [], cache_size => '',
            no_hosts => JSON::PP::true, no_resolv => JSON::PP::true, no_poll => JSON::PP::true,
            bogus_priv => JSON::PP::true, domain_needed => JSON::PP::true, expand_hosts => JSON::PP::true,
            log_queries => JSON::PP::false,
        },
        DHCP => {
            enabled => JSON::PP::false, range_start => '', range_end => '', lease_time => '12h',
            router => '', dns_servers => [], ntp_servers => [], authoritative => JSON::PP::true,
            log => JSON::PP::false, static => [],
        },
        HOSTS => [],
        EXTRA => '',
    };
}

sub _read { my ($f) = @_; open(my $fh, '<', $f) or return undef; local $/; my $d = <$fh>; close $fh; $d =~ s/\r//g if defined $d; return $d; }

# Adds missing keys of $def to $cfg (one level of sections deep).
sub merge_defaults {
    my ($cfg, $def) = @_;
    $cfg = {} unless ref $cfg eq 'HASH';
    for my $k (keys %$def) {
        if (!exists $cfg->{$k}) { $cfg->{$k} = $def->{$k}; }
        elsif (ref $def->{$k} eq 'HASH' && ref $cfg->{$k} eq 'HASH') {
            for my $kk (keys %{ $def->{$k} }) { $cfg->{$k}{$kk} = $def->{$k}{$kk} unless exists $cfg->{$k}{$kk}; }
        }
    }
    return $cfg;
}

# Loads pluginconfig.json; migrates the old cfg files if there is no JSON yet.
sub load {
    my ($dir) = @_;
    my $file = "$dir/pluginconfig.json";
    my $raw = _read($file);
    if (defined $raw) {
        my $c = eval { JSON::PP->new->decode($raw) };
        return merge_defaults($c, defaults()) if ref $c eq 'HASH';
    }
    my $m = migrate_legacy($dir);
    return merge_defaults($m, defaults()) if $m;
    return defaults();
}

sub save {
    my ($dir, $cfg) = @_;
    my $file = "$dir/pluginconfig.json";
    my $tmp  = "$dir/.pluginconfig.json.$$";
    open(my $o, '>', $tmp) or return 0;
    print $o JSON::PP->new->canonical->pretty->encode($cfg);
    close($o) or return 0;
    chmod 0644, $tmp;
    return rename($tmp, $file);
}

# --- Files of others in /etc/dnsmasq.d (read only) -----------------------------
# The root helper decides which files these are ("dnsmasq-root foreign"); this
# only adds their text for display. Names and texts stay bytes, like the JSON.
sub foreign_files {
    my ($confdir, $list) = @_;
    my @sorted = ((grep { $_->{active} } @$list), (grep { !$_->{active} } @$list));
    splice(@sorted, 20) if @sorted > 20;
    my @files;
    for my $f (@sorted) {
        my $path = "$confdir/$f->{name}";
        utf8::downgrade($path, 1);
        my ($text, $readable) = ('', 0);
        if (!-l $path && -f $path && sysopen(my $fh, $path, O_RDONLY | O_NOFOLLOW | O_NONBLOCK)) {
            $readable = defined read($fh, $text, 16385);
            close $fh;
        }
        my $truncated = length($text) > 16384;
        $text = substr($text, 0, 16384) if $truncated;
        push @files, { name => $f->{name}, active => _bool($f->{active}), text => $text,
                       readable => _bool($readable), truncated => _bool($truncated) };
    }
    return \@files;
}

# --- Migration of the old plugin configuration (DNSmasq.cfg, DNSmasq_dnsmasq.cfg, DNSmasq_hosts.cfg)

sub _bool { return $_[0] ? JSON::PP::true : JSON::PP::false; }

# Parses the old free-text dnsmasq configuration into structured settings.
# Lines without a structured field stay in EXTRA (the helper filters them).
sub parse_legacy_dnsmasq {
    my ($text, $cfg) = @_;
    my %flagmap = (
        'no-hosts' => 'no_hosts', 'no-resolv' => 'no_resolv', 'no-poll' => 'no_poll',
        'bogus-priv' => 'bogus_priv', 'domain-needed' => 'domain_needed',
        'expand-hosts' => 'expand_hosts', 'log-queries' => 'log_queries',
    );
    my $dns = $cfg->{DNS}; my $dhcp = $cfg->{DHCP};
    $dns->{$_} = JSON::PP::false for values %flagmap;
    my @extra;
    for my $raw (split /\n/, $text) {
        my $line = $raw;
        $line =~ s/\t/ /g; $line =~ s/^\s+//; $line =~ s/\s+$//;
        next if $line eq '' || $line =~ /^#/;
        $line =~ s/\s+#.*$//;
        if ($line !~ /=/) {
            if ($flagmap{$line}) { $dns->{ $flagmap{$line} } = JSON::PP::true; }
            elsif ($line eq 'dhcp-authoritative') { $dhcp->{authoritative} = JSON::PP::true; }
            else { push @extra, $line; }
            next;
        }
        my ($k, $v) = split /\s*=\s*/, $line, 2;
        # Lines the old plugin imported from the system's /etc/dnsmasq.conf: not plugin settings
        next if $k =~ /^(?:conf-dir|conf-file|user|group|pid-file|dhcp-leasefile|log-facility|addn-hosts|resolv-file)$/;
        if    ($k eq 'domain' && $v =~ /^[A-Za-z0-9.-]+$/) { $dns->{domain} = $v; }
        elsif ($k eq 'local' && $v =~ m{^/([A-Za-z0-9.-]+)/$}) { $dns->{local_domain} = JSON::PP::true; $dns->{domain} = $1 if $dns->{domain} eq ''; }
        elsif ($k eq 'server' && $v =~ /^[0-9A-Fa-f.:]+$/) { push @{ $dns->{upstream} }, $v; }
        elsif ($k eq 'interface' && $v =~ /^[A-Za-z0-9._-]+$/) { push @{ $dns->{interfaces} }, $v; }
        elsif ($k eq 'cache-size' && $v =~ /^\d+$/) { $dns->{cache_size} = $v; }
        elsif ($k eq 'dhcp-range' && $v =~ /^([0-9.]+),([0-9.]+)(?:,([0-9]+[smhd]?|infinite))?$/ && !$dhcp->{range_start}) {
            @$dhcp{qw(enabled range_start range_end)} = (JSON::PP::true, $1, $2);
            $dhcp->{lease_time} = $3 if defined $3;
        }
        elsif ($k eq 'dhcp-option' && $v =~ /^(?:option:router|3),([0-9.]+)$/) { $dhcp->{router} = $1; }
        elsif ($k eq 'dhcp-option' && $v =~ /^(?:option:dns-server|6),([0-9.,]+)$/) { push @{ $dhcp->{dns_servers} }, split /,/, $1; }
        elsif ($k eq 'dhcp-option' && $v =~ /^(?:option:ntp-server|42),([0-9.,]+)$/) { push @{ $dhcp->{ntp_servers} }, split /,/, $1; }
        elsif ($k eq 'dhcp-host') {
            my %h; my $ok = 1;
            for my $f (split /,/, $v) {
                if    ($f =~ /^[0-9A-Fa-f]{2}(?::[0-9A-Fa-f]{2}){5}$/ && !$h{mac}) { $h{mac} = $f; }
                elsif ($f =~ /^[0-9]{1,3}(?:\.[0-9]{1,3}){3}$/ && !$h{ip}) { $h{ip} = $f; }
                elsif ($f =~ /^(?:[0-9]{1,6}[smhd]?|infinite)$/ && !$h{lease_time}) { $h{lease_time} = $f; }
                elsif ($f =~ /^[A-Za-z0-9](?:[A-Za-z0-9-]*[A-Za-z0-9])?$/ && !$h{name}) { $h{name} = $f; }
                else { $ok = 0; }
            }
            if ($ok && $h{mac}) { push @{ $dhcp->{static} }, { map { $_ => ($h{$_} // '') } qw(mac ip name lease_time) }; }
            else { push @extra, $line; }
        }
        else { push @extra, $line; }
    }
    $cfg->{EXTRA} = join("\n", @extra);
    return $cfg;
}

# Returns the migrated configuration (and saves it) or undef if there is no old config.
sub migrate_legacy {
    my ($dir) = @_;
    my $main = _read("$dir/DNSmasq.cfg");
    my $dm   = _read("$dir/DNSmasq_dnsmasq.cfg");
    my $hosts = _read("$dir/DNSmasq_hosts.cfg");
    return undef unless defined $main || defined $dm || defined $hosts;
    my $cfg = defaults();
    if (defined $main) {
        $cfg->{MAIN}{enabled}    = _bool($1 =~ /^on$/i) if $main =~ /^\s*DNSMASQ_USE\s*=\s*"?([A-Za-z]+)"?/m;
        $cfg->{MAIN}{sort_by_ip} = _bool($1 =~ /^on$/i) if $main =~ /^\s*SORT_BY_IP\s*=\s*"?([A-Za-z]+)"?/m;
    }
    parse_legacy_dnsmasq($dm, $cfg) if defined $dm;
    if (defined $hosts) {
        for my $line (split /\n/, $hosts) {
            $line =~ s/\s*#.*$//; $line =~ s/^\s+//; $line =~ s/\s+$//;
            next if $line eq '';
            my ($ip, @names) = split /\s+/, $line;
            push @{ $cfg->{HOSTS} }, { ip => $ip, names => join(' ', @names) };
        }
    }
    $cfg->{MAIN}{migrated_from} = '2023.08.10';
    save($dir, $cfg);      # the old files stay untouched
    return $cfg;
}

1;
