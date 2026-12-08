#!/bin/bash
# Runs inside a Fedora container booted with systemd.
set -x
rpm -q systemd systemd-resolved avahi
ip link add wmd0 type veth peer name wmd1
ip addr add 192.0.2.1/24 dev wmd0
ip link set wmd1 up
ip link set wmd0 up
mkdir -p /etc/systemd/resolved.conf.d /etc/systemd/system/systemd-resolved.service.d
printf '[Resolve]\nMulticastDNS=yes\n' > /etc/systemd/resolved.conf.d/mdns.conf
printf '[Service]\nEnvironment=SYSTEMD_LOG_LEVEL=debug\n' \
	> /etc/systemd/system/systemd-resolved.service.d/debug.conf
systemctl daemon-reload
systemctl start avahi-daemon
systemctl restart systemd-resolved
sleep 2
resolvectl mdns wmd0 yes
resolvectl status wmd0
cursor=$(journalctl -n 0 --show-cursor | sed -n 's/^-- cursor: //p')
ifindex=$(cat /sys/class/net/wmd0/ifindex)
timeout 25 varlinkctl call --more --timeout=infinity \
	/run/systemd/resolve/io.systemd.Resolve \
	io.systemd.Resolve.BrowseServices \
	"{\"type\":\"_nvme-disc._tcp\",\"ifindex\":${ifindex}}" > /browse.json 2>&1 &
sleep 3
timeout 20 avahi-publish -s WRINGER _nvme-disc._tcp 8010 p=tcp &
sleep 22
echo "=== BrowseServices output"
cat /browse.json
echo "=== avahi-browse"
avahi-browse -rpt _nvme-disc._tcp
echo "=== resolved: packets from local host dropped"
journalctl --after-cursor "$cursor" -u systemd-resolved | grep -c "from local host, ignoring"
echo "=== resolved: packets accepted (not followed by a local-host drop)"
journalctl --after-cursor "$cursor" -u systemd-resolved -o cat |
	awk '/Received mdns UDP packet/{l=$0; getline n; if (n !~ /local host/) print l}' | head -20
echo "=== resolved: mdns/browse lines"
journalctl --after-cursor "$cursor" -u systemd-resolved -o cat |
	grep -iE "nvme-disc|WRINGER|browse|another mDNS" | sort | uniq -c | sort -rn | head -30
echo "=== avahi journal"
journalctl -u avahi-daemon -o cat | tail -30
