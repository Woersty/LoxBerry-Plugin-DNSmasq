#!/bin/sh

echo "<INFO> Copy back existing config files"
cp -v -r /tmp/REPLACELBPPLUGINDIR/* REPLACELBPCONFIGDIR/

echo "<INFO> Migrate the old configuration (DNSmasq*.cfg) to pluginconfig.json, if present"
/usr/bin/perl REPLACELBPBINDIR/migrate.pl REPLACELBPCONFIGDIR

echo "<INFO> Remove temporary folders"
rm -rf /tmp/REPLACELBPPLUGINDIR

exit 0
