# LoxBerry-Plugin-DNSmasq
A LoxBerry Plugin
-
For Details visit http://www.loxwiki.eu/display/LOXBERRY/Plugins#DNSmasq

## How it works (since 2026.12.20)

- The web interface edits `config/plugins/dnsmasq/pluginconfig.json` (settings for DNS, DHCP, fixed addresses, own DNS entries and advanced options). Configuration of older versions (`DNSmasq*.cfg`) is migrated automatically on upgrade.
- dnsmasq runs as root. It therefore never reads files that the user `loxberry` can write. The root-owned helper `sbin/dnsmasq-root` (called through `sudo`, see `sudoers/sudoers`) reads the JSON, checks every field, filters the advanced options against a whitelist, writes `/etc/dnsmasq.d/loxberry-dnsmasq.conf` and restarts dnsmasq. Options that run programs or read files (`dhcp-script`, `conf-file`, ...) are rejected and shown in the web interface.
- Works with Debian 12 (Bookworm) and 13 (Trixie): the plugin no longer patches `/etc/init.d/dnsmasq`.
- Tests: `perl tests/dnsmasq_root.t`
