#!/usr/bin/perl
# Migrates the old DNSmasq plugin configuration (DNSmasq*.cfg) to pluginconfig.json.
# Called by postupgrade.sh as user loxberry. The old files are not changed.
use strict;
use warnings;
use FindBin;
use lib "$FindBin::Bin/lib";
use DNSmasqPlugin;

my $dir = shift @ARGV or die "Usage: $0 <config dir>\n";
if (-e "$dir/pluginconfig.json") { print "pluginconfig.json exists, nothing to do\n"; exit 0; }
if (DNSmasqPlugin::migrate_legacy($dir)) { print "Old configuration migrated to $dir/pluginconfig.json\n"; }
else { print "No old configuration found, nothing to migrate\n"; }
exit 0;
