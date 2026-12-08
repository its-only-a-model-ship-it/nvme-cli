#!/bin/bash
# The publisher in its own network namespace, with its own avahi-daemon
# on a private D-Bus.
set -x
rpm -q systemd avahi dbus-daemon
NS=wringer-mdns
ip netns add $NS
ip link add wmd0 type veth peer name wmd1
ip link set wmd1 netns $NS
ip addr add 192.0.2.1/24 dev wmd0
ip link set wmd0 up
ip -n $NS addr add 192.0.2.2/24 dev wmd1
ip -n $NS link set wmd1 up
ip -n $NS link set lo up
mkdir -p /etc/systemd/resolved.conf.d /etc/systemd/system/systemd-resolved.service.d
printf '[Resolve]\nMulticastDNS=yes\n' > /etc/systemd/resolved.conf.d/mdns.conf
printf '[Service]\nEnvironment=SYSTEMD_LOG_LEVEL=debug\n' \
	> /etc/systemd/system/systemd-resolved.service.d/debug.conf
systemctl daemon-reload
systemctl restart systemd-resolved
sleep 2
resolvectl mdns wmd0 yes

D=$(mktemp -d /run/wringer-avahi.XXXXXX)
mkdir -p $D/run
cat > $D/bus.conf <<EOC
<!DOCTYPE busconfig PUBLIC "-//freedesktop//DTD D-Bus Bus Configuration 1.0//EN"
 "http://www.freedesktop.org/standards/dbus/1.0/busconfig.dtd">
<busconfig>
  <type>system</type>
  <listen>unix:path=$D/bus</listen>
  <auth>EXTERNAL</auth>
  <policy context="default">
    <allow user="*"/>
    <allow own="*"/>
    <allow send_type="method_call"/>
    <allow send_type="signal"/>
    <allow send_type="method_return"/>
    <allow send_type="error"/>
    <allow receive_type="method_call"/>
    <allow receive_type="signal"/>
    <allow receive_type="method_return"/>
    <allow receive_type="error"/>
  </policy>
</busconfig>
EOC
cat > $D/avahi.conf <<EOC
[server]
use-ipv4=yes
use-ipv6=no
allow-interfaces=wmd1
enable-dbus=yes
[publish]
publish-workstation=no
EOC
export DBUS_SYSTEM_BUS_ADDRESS=unix:path=$D/bus
ip netns exec $NS dbus-daemon --config-file=$D/bus.conf --fork --nopidfile
sleep 1
ip netns exec $NS unshare -m sh -c "mount --bind $D/run /run/avahi-daemon &&
	exec avahi-daemon -f $D/avahi.conf --no-drop-root --no-chroot --no-rlimits" \
	> $D/avahi.log 2>&1 &
sleep 3
cat $D/avahi.log

cursor=$(journalctl -n 0 --show-cursor | sed -n 's/^-- cursor: //p')
ifindex=$(cat /sys/class/net/wmd0/ifindex)
timeout 30 varlinkctl call --more --timeout=infinity \
	/run/systemd/resolve/io.systemd.Resolve \
	io.systemd.Resolve.BrowseServices \
	"{\"type\":\"_nvme-disc._tcp\",\"ifindex\":${ifindex}}" > /browse.json 2>&1 &
sleep 3
ip netns exec $NS timeout 25 avahi-publish -s -H wringer-dc.local WRINGER \
	_nvme-disc._tcp 8010 p=tcp &
ip netns exec $NS timeout 25 avahi-publish -a -R wringer-dc.local 192.0.2.1 &
sleep 10
echo "=== BrowseServices output"
cat /browse.json
echo "=== ResolveService"
varlinkctl call /run/systemd/resolve/io.systemd.Resolve \
	io.systemd.Resolve.ResolveService \
	"{\"name\":\"WRINGER\",\"type\":\"_nvme-disc._tcp\",\"domain\":\"local\",\"ifindex\":${ifindex}}"
echo "=== resolved: packets dropped as local"
journalctl --after-cursor "$cursor" -u systemd-resolved | grep -c "from local host, ignoring"
cat $D/avahi.log
