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

# LoxBerry reinstalls dpkg/apt packages before postupgrade restores settings.
# Only install dnsmasq if missing, here after the old configuration was restored.
if [ "$(dpkg-query -W -f='${db:Status-Status}' dnsmasq 2>/dev/null)" != installed ]; then
	if ! apt-get update || ! DEBIAN_FRONTEND=noninteractive apt-get -y --no-install-recommends install dnsmasq; then
		echo "<ERROR> Could not install dnsmasq"
		exit 2
	fi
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

# Do not restart an existing DNS service during installation. Apply the saved
# settings on the next boot or when the user explicitly saves them.
"$HELPER_DIR/dnsmasq-root" legacy || exit 2

# The control server of plugin versions before 2026.12.20 ran as root and is not
# used anymore. Stop only that process; dnsmasq itself keeps running.
/usr/bin/pkill -f "dnsmasq/bin/server_control.pl" > /dev/null 2>&1

exit 0
