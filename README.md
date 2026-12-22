# LoxBerry-Plugin-DNSmasq
A LoxBerry Plugin
-
For Details visit http://www.loxwiki.eu/display/LOXBERRY/Plugins#DNSmasq

## How it works (since 2026.12.20)

- The web interface edits `config/plugins/dnsmasq/pluginconfig.json` (settings for DNS, DHCP, fixed addresses, own DNS entries and advanced options). Configuration of older versions (`DNSmasq*.cfg`) is migrated automatically on upgrade.
- Updates do not reinstall an existing `dnsmasq` Debian package or ship legacy sample settings. If dnsmasq is missing, it is installed only after the upgrade has restored the saved settings. The check for other DHCP servers uses `nmap` if it is installed; without it the web interface says that no check was possible.
- For DNS-only operation, leave DHCP disabled and do not add DHCP ranges under advanced options. On phones, editable DNS host and DHCP reservation rows are shown as stacked fields; the service status and enable checkbox stay beside their labels. Internal request errors are logged in the web server error log.
- **Save and apply** installs the DNS and optional DHCP settings only if the plugin is enabled. Disabling it withdraws the generated configuration, not the saved settings or the systemd autostart. Service start/restart/stop does not save or change settings. Files of other plugins in `/etc/dnsmasq.d` (for example Weather4Lox) are shown read-only at the bottom of the page. "Stop service" always asks first and warns that devices using this LoxBerry lose name resolution (and DHCP, if enabled). If dnsmasq reads files of others, the page and the question say so; for Weather4Lox, turn off its emulator first. **Reset settings** replaces all custom settings with defaults (plugin and DHCP disabled).
- Applying or deactivating replaces the obsolete `dnsmasq_plugin.conf` symlink without deleting its target. Check your migrated DNS settings and enable the plugin before saving if those DNS entries should stay available.
- dnsmasq runs as root. It therefore never reads files that the user `loxberry` can write. The root-owned helper `sbin/dnsmasq-root` (called through `sudo`, see `sudoers/sudoers`) reads the JSON, checks every field, filters the advanced options against a whitelist, writes `/etc/dnsmasq.d/loxberry-dnsmasq.conf` and restarts dnsmasq. Options that run programs or read files (`dhcp-script`, `conf-file`, ...) are rejected and shown in the web interface.
- Works with Debian 12 (Bookworm) and 13 (Trixie): the plugin no longer patches `/etc/init.d/dnsmasq`.
- Tests: `perl tests/dnsmasq_root.t`
