#!/bin/sh
# Allow public HTTPS (443) only from the manager. Docker publishes kasm_proxy's
# port through DNAT, so the packets go through FORWARD and never reach INPUT:
# the rule belongs in DOCKER-USER, which Docker keeps across its restarts.
# Only traffic entering on the public interface is filtered.
set -eu
iface=${1:?public network interface required}
manager=${2:?manager IPv4 address required}
iptables -w -nL DOCKER-USER >/dev/null
if ! iptables -w -C DOCKER-USER -i "$iface" -p tcp --dport 443 ! -s "$manager" -j DROP 2>/dev/null; then
    iptables -w -I DOCKER-USER 1 -i "$iface" -p tcp --dport 443 ! -s "$manager" -j DROP
    printf 'CHANGED DOCKER-USER\n'
fi
