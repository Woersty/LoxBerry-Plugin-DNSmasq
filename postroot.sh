#!/bin/bash

# Runs as root at the end of installation and upgrade.
# Arguments: $1 temp folder, $2 plugin short name, $3 plugin folder, $4 version,
#            $5 LoxBerry home, $6 full temp path of the installation

PTEMPPATH=$6
LBHOME=${5:-$LBHOMEDIR}
HELPER_SRC="${PTEMPPATH:-$PWD}/sbin/dnsmasq-root"
HELPER_DIR="$LBHOME/sbin/plugins/dnsmasq"

# The root helper must live in a root-owned location, NOT in the
# loxberry-writable plugin folders, otherwise sudo access would be root access.
if [ ! -f "$HELPER_SRC" ]; then
	echo "<ERROR> Root helper not found in installation package: $HELPER_SRC"
	exit 2
fi
install -d -o root -g root -m 0755 "$LBHOME/sbin/plugins" "$HELPER_DIR" || exit 2
install -o root -g root -m 0755 "$HELPER_SRC" "$HELPER_DIR/dnsmasq-root" || exit 2
echo "<OK> Root helper installed"

# Earlier versions ran as root and left root-owned files in the plugin folders
# (leases file, logfile). Hand them over; -P/-h never follow symlinks, only
# regular single-link files are changed.
for d in "$LBHOME/config/plugins/dnsmasq" "$LBHOME/log/plugins/dnsmasq"; do
	if [ -d "$d" ] && [ ! -L "$d" ]; then
		find -P "$d" -maxdepth 1 -type f -links 1 ! -user loxberry -exec chown -h loxberry:loxberry {} +
	fi
done

# Remove the old /etc/init.d/dnsmasq modification of earlier plugin versions and
# take over the configuration with the new, checked mechanism (also on Debian 13).
"$HELPER_DIR/dnsmasq-root" legacy
echo "<INFO> Applying DNSmasq plugin configuration (if the plugin is enabled)"
"$HELPER_DIR/dnsmasq-root" boot

# Stop a control daemon of an earlier version (it ran as root), then start the new
# one (as user loxberry, see daemon/daemon)
/usr/bin/pkill -f "dnsmasq/bin/server_control.pl" > /dev/null 2>&1
sleep 1
if [ -x "$LBHOME/system/daemons/plugins/DNSmasq" ]; then
	"$LBHOME/system/daemons/plugins/DNSmasq" > /dev/null 2>&1
fi

exit 0
