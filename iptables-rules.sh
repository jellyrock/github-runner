#!/bin/sh
# Configure iptables for runner network
# Allowed out: loopback, DNS, the Roku device, any TCP IPv4:port pairs in
# EXTRA_ALLOWED_DESTINATIONS (optional), and TCP 80/443 to public addresses.
# Private, link-local and CGNAT ranges are dropped before the 80/443 rules.

set -e

# Install iptables if needed
if ! which iptables >/dev/null 2>&1; then
    apk add --no-cache iptables
fi

# Get Roku device IP from environment variable (REQUIRED)
if [ -z "$ROKU_DEVICE_IP" ]; then
    echo "Error: ROKU_DEVICE_IP environment variable is required"
    echo "Please set it in your .env file"
    exit 1
fi
ROKU_IP="$ROKU_DEVICE_IP"

# Validate EXTRA_ALLOWED_DESTINATIONS (optional, space-separated IPv4:port pairs)
# before touching any rule: a bad entry after the flush would leave OUTPUT open.
set -f
for entry in $EXTRA_ALLOWED_DESTINATIONS; do
    port="${entry##*:}"
    addr="${entry%:*}"
    octets_ok=1
    old_ifs="$IFS"
    IFS=.
    for octet in $addr; do
        case "$octet" in
            *[!0-9]*) octets_ok=0 ;;
            *) [ "$octet" -le 255 ] 2>/dev/null || octets_ok=0 ;;
        esac
    done
    IFS="$old_ifs"
    if [ "$octets_ok" -ne 1 ] || ! printf '%s\n' "$entry" | grep -Eq '^([0-9]{1,3}\.){3}[0-9]{1,3}:[0-9]{1,5}$' \
        || [ "$port" -lt 1 ] || [ "$port" -gt 65535 ]; then
        echo "Error: EXTRA_ALLOWED_DESTINATIONS entry '$entry' is not IPv4:port"
        exit 1
    fi
done
set +f

echo "Configuring iptables..."
echo "Roku device IP: $ROKU_IP"

# Clear all existing rules
iptables -F OUTPUT 2>/dev/null || true

# Allow loopback
iptables -A OUTPUT -o lo -j ACCEPT

# Allow DNS
iptables -A OUTPUT -p udp --dport 53 -j ACCEPT
iptables -A OUTPUT -p tcp --dport 53 -j ACCEPT

# Allow Roku device (CI hardware under test) - from environment variable
iptables -A OUTPUT -d "$ROKU_IP" -j ACCEPT

# Allow extra TCP destinations (already validated above)
set -f
for entry in $EXTRA_ALLOWED_DESTINATIONS; do
    iptables -A OUTPUT -p tcp -d "${entry%:*}" --dport "${entry##*:}" -j ACCEPT
    echo "Extra destination allowed: ${entry}/tcp"
done
set +f

# Drop the local network and other non-public ranges, so 80/443 below reaches
# only public addresses (the Roku and extra destinations are allowed above)
for range in 10.0.0.0/8 172.16.0.0/12 192.168.0.0/16 169.254.0.0/16 100.64.0.0/10; do
    iptables -A OUTPUT -d "$range" -j DROP
done

# Allow HTTP/HTTPS to public addresses (required for npm, apt, GitHub, CDNs, etc.)
iptables -A OUTPUT -p tcp --dport 80 -j ACCEPT
iptables -A OUTPUT -p tcp --dport 443 -j ACCEPT

# Drop everything else
iptables -A OUTPUT -j DROP

if [ -n "$EXTRA_ALLOWED_DESTINATIONS" ]; then
    echo "iptables configured: HTTP/HTTPS to public addresses only; private ranges blocked except $ROKU_IP and $EXTRA_ALLOWED_DESTINATIONS"
else
    echo "iptables configured: HTTP/HTTPS to public addresses only; private ranges blocked except $ROKU_IP"
fi
iptables -L OUTPUT -n --line-numbers | tail -10
