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

# Do not restart an existing DNS service during installation. "legacy" removes the
# init script modification of older plugin versions; where the service still used
# it (Debian 11) it installs the saved settings first. Elsewhere they are applied
# on the next boot or when the user saves them.
REPORT=$("$HELPER_DIR/dnsmasq-root" legacy)
RC=$?
echo "$REPORT"
# 1: settings not (fully) taken over, the installation goes on
[ $RC -le 1 ] || exit 2
case "$REPORT" in
	*'"settings_installed"'*)
		echo "<OK> DNSmasq settings taken over, they are used from the next start of dnsmasq"
		if [ $RC -ne 0 ]; then
			echo "<WARNING> dnsmasq --test reports an error in another configuration file (e.g. in /etc/dnsmasq.d). Correct it before dnsmasq is restarted."
		fi
		;;
	*)
		if [ $RC -ne 0 ]; then
			echo "<WARNING> The DNSmasq settings could not be taken over (details in the line above). The running dnsmasq was not changed."
			echo "<WARNING> Open the DNSmasq plugin page, check the settings and use 'Save and apply' before dnsmasq is restarted."
		fi
		;;
esac
case "$REPORT" in
	*'"lines_rejected"'*)
		echo "<WARNING> Some advanced options are not allowed and were left out, see the line above." ;;
esac

# The control server of plugin versions before 2026.12.20 ran as root and is not
# used anymore. Stop only that process; dnsmasq itself keeps running.
/usr/bin/pkill -f "dnsmasq/bin/server_control.pl" > /dev/null 2>&1

exit 0
