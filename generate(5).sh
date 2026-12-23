#!/usr/bin/env bash
# ALT Linux + EcoRouter lab. Bash 4.3+. Run with bash generate.sh.
# Change the addresses below. First address = gateway (HQ endpoint for GRE).
set -euo pipefail
export LC_ALL=C
umask 077
declare -A gateway host prefix network first last low high
fail() { echo "Error: $*" >&2; exit 1; }
as_number() {
    local a b c d part
    [[ $1 =~ ^[0-9]{1,3}(\.[0-9]{1,3}){3}$ ]] || fail "Invalid IPv4: $1"
    IFS=. read -r a b c d <<< "$1"
    for part in "$a" "$b" "$c" "$d"; do
        [[ $part == 0 || $part != 0* ]] && (( part <= 255 )) || fail "Invalid octet in $1"
    done
    echo $(( (a<<24) + (b<<16) + (c<<8) + d ))
}
as_ip() {
    printf '%d.%d.%d.%d' "$(($1>>24))" "$((($1>>16)&255))" "$((($1>>8)&255))" "$(($1&255))"
}
segment() {
    local key=$1 ip=${2%/*} mask=${2#*/} value size start end other peer
    [[ $mask =~ ^([89]|[12][0-9]|30)$ ]] || fail "Bad prefix: $2"
    value=$(as_number "$ip")
    size=$((1<<(32-mask)))
    start=$((value/size*size))
    end=$((start+size-1))
    (( (start>=0x0a000000 && end<=0x0affffff) ||
       (start>=0xac100000 && end<=0xac1fffff) ||
       (start>=0xc0a80000 && end<=0xc0a8ffff) )) || fail "$key needs RFC1918 addresses"
    (( start<value && value<end )) || fail "$key: gateway is network or broadcast"
    for other in "${!low[@]}"; do
        (( end < low[$other] || start > high[$other] )) || fail "$key overlaps $other"
    done
    if [[ -n ${3:-} ]]; then
        peer=$(as_number "$3")
        (( start<peer && peer<end && peer!=value )) || fail "$key: invalid second IP"
        host[$key]=$3
    fi
    low[$key]=$start
    high[$key]=$end
    prefix[$key]=$mask
    gateway[$key]=$ip
    network[$key]="$(as_ip "$start")/$mask"
    first[$key]=$(as_ip $((start+1)))
    last[$key]=$(as_ip $((end-1)))
}

edit=0
# Training defaults only. Enter accepts the value in brackets.
# --auto is equivalent to pressing Enter throughout. --defaults keeps the legacy /24.
auto=0
defaults=0
sample=0
clients=0
domain=""
while [[ ${1:-} == --* ]]; do
    case "$1" in
        --domain)
            [[ $# -ge 2 && -n $2 ]] || fail "Missing domain"
            domain=$2
            shift ;;
        --auto) auto=1 ;;
        --edit) edit=1 ;;
        --defaults) defaults=1 ;;
        --sample) sample=1 ;;
        --clients) clients=1 ;;
        *) fail "Usage: bash generate.sh [--auto] [--domain NAME] [--edit] [--clients] [32 16 8 [16]]" ;;
    esac
    shift
done
# Maximum: largest power of two within the limit. Minimum: round up.
make_lan() {
    local name=$1 limit=$2 kind=$3 gw=$4 size=4 bits=30 peer='' input base
    [[ $limit =~ ^[1-9][0-9]{0,3}$ ]] && (( limit <= 1024 )) || fail "Invalid limit for $name (1-1024)"
    if [[ $kind == max ]]; then
        (( limit >= 4 )) || fail "$name needs at least four addresses"
        while (( size*2 <= limit )); do
            size=$((size*2))
            bits=$((bits-1))
        done
    else
        if (( clients )); then limit=$((limit+3)); fi
        (( limit<=1024 )) || fail "Maximum client count is 1021"
        while (( size < limit )); do
            size=$((size*2))
            bits=$((bits-1))
        done
    fi
    if (( edit )); then
        read -r -p "$name gateway without prefix [$gw]: " input || fail "Missing IP"
        gw=${input:-$gw}
    fi
    base=$(as_number "$gw")
    if (( !edit )); then
        base=$((base/size*size+1))
        gw=$(as_ip "$base")
    fi
    if [[ $name != mgmt ]]; then
        peer=$(as_ip $((base/size*size+2)))
        if [[ $peer == "$gw" ]]; then peer=$(as_ip $((base-1))); fi
        if (( edit )); then
            read -r -p "$name host IP [$peer]: " input || fail "Missing IP"
            peer=${input:-$peer}
        fi
    fi
    segment "$name" "$gw/$bits" "$peer"
    printf '%-12s %-19s mask %-15s total %d, usable %d, after gateway %d\n' "$name" "${network[$name]}" "$(as_ip $((4294967296-size)))" "$size" "$((size-2))" "$((size-3))"
}
if (( auto && edit )); then fail "Choose --auto or --edit"; fi
if (( auto && !defaults && $# == 0 )); then set -- 32 16 8 16; fi
if (( defaults )); then
    (( $# == 0 )) || fail "Use --defaults alone"
    set -- 32 256 8 16
elif (( $# == 0 )); then
    echo "VLAN100 max | VLAN200 min | VLAN999 max | BR max (optional)"
    read -r -p "Limits [32 16 8 16]: " -a values || fail "Missing limits"
    if (( ${#values[@]} )); then set -- "${values[@]}"; else set -- 32 16 8; fi
fi
(( $# == 3 || $# == 4 )) || fail "Enter three or four integers, e.g. 32 16 8"
make_lan srv "$1" max 192.168.100.1
make_lan cli "$2" min 192.168.200.1
make_lan mgmt "$3" max 192.168.99.1
make_lan br "${4:-16}" max 192.168.0.1
# Fixed transit networks from the lab manual.
segment hqwan 172.16.1.1/28 172.16.1.2
segment brwan 172.16.2.1/28 172.16.2.2
segment gre 10.10.10.1/30 10.10.10.2
isp_wan=ens18
isp_hq=ens19
isp_br=ens20
hq_wan=te0
hq_lan=te1
br_wan=te0
br_lan=te1
hq_server=ens18
br_server=ens18
hq_client=ens18
# END OF SETTINGS

for dev in "$isp_wan" "$isp_hq" "$isp_br" "$hq_wan" "$hq_lan" "$br_wan" "$br_lan" "$hq_server" "$br_server" "$hq_client"; do
    [[ $dev =~ ^[a-zA-Z][a-zA-Z0-9_-]{0,14}$ ]] || fail "Invalid adapter: $dev"
done
[[ $isp_wan != "$isp_hq" && $isp_hq != "$isp_br" && $isp_wan != "$isp_br" && $hq_wan != "$hq_lan" && $br_wan != "$br_lan" ]] || fail "Duplicate adapter"
dhcp_min=${first[cli]}
dhcp_max=${last[cli]}
g=$(as_number "${gateway[cli]}")
if (( $(as_number "${host[cli]}") > g )); then
    dhcp_min=$(as_ip $((g+1)))
else
    dhcp_max=$(as_ip $((g-1)))
fi
if (( clients )); then
    (( $(as_number "$dhcp_max") - $(as_number "$dhcp_min") + 1 >= $2 )) || fail "Use the first usable address for the client gateway"
fi
# Keep ISP independent of the office DNS domain.
if [[ -z $domain ]] && (( !sample && !auto )); then
    read -r -p 'Office domain [au-team.irpo]: ' domain || fail "Missing domain input"
fi
domain=${domain:-au-team.irpo}
domain=${domain%.}
domain=${domain,,}
# Linux hostnames such as hq-srv.NAME must fit in 64 bytes.
[[ ${#domain} -le 57 && $domain =~ ^[a-z0-9-]+([.][a-z0-9-]+)+$ && ${domain##*.} =~ [a-z] ]] ||
    fail "Use a DNS domain such as lab.example (up to 57 characters)"
IFS=. read -r -a labels <<< "$domain"
for label in "${labels[@]}"; do
    [[ $label != -* && $label != *- ]] || fail "Invalid hyphen in domain"
done
[[ $domain != *.in-addr.arpa && $domain != in-addr.arpa ]] || fail "Use a forward DNS domain"
declare -A ptr=()
reverse_record() {
    local a b c d zone
    IFS=. read -r a b c d <<< "$1"
    zone=$c.$b.$a.in-addr.arpa
    ptr[$zone]+="$d IN PTR $2.${domain}."$'\n'
}
reverse_record "${host[srv]}" hq-srv
reverse_record "${gateway[srv]}" hq-rtr
reverse_record "${host[cli]}" hq-cli
if (( sample )); then
    password='<PASSWORD>'
    key='<KEY>'
    out=sample.txt
else
    password=''
    key=''
    if (( !auto )); then
        read -rsp 'Lab account password [P@ssw0rd]: ' password || fail "Missing input"
        echo
        read -rsp 'OSPF key [P@ssw0rd]: ' key || fail "Missing input"
        echo
    fi
    password=${password:-P@ssw0rd}
    key=${key:-P@ssw0rd}
    for secret in "$password" "$key"; do
        [[ $secret =~ ^[a-zA-Z0-9@._-]{8,16}$ ]] || fail 'Use 8-16 characters: letters, digits, @._-'
    done
    out=module1.txt
fi
tmp=$(mktemp ./.module1.XXXXXXXX)
trap 'rm -f -- "$tmp"' EXIT
{
printf '\n===== 01 | BR-RTR =====\n'
cat <<LABEND
configure terminal
hostname br-rtr
ip domain-name ${domain}
interface int1
ip address ${gateway[br]}/${prefix[br]}
exit
port $br_lan
service-instance $br_lan/int1
encapsulation untagged
connect ip interface int1
exit
exit
write memory
exit
LABEND


printf '\n===== 01 | BR-SRV =====\n'
cat <<LABEND
hostnamectl set-hostname br-srv.${domain}
ip link show $br_server >/dev/null
mkdir -p /etc/net/ifaces/$br_server
touch /etc/net/ifaces/$br_server/options
sed -i -E '/^(TYPE|BOOTPROTO|ONBOOT)=/d' /etc/net/ifaces/$br_server/options
echo TYPE=eth >> /etc/net/ifaces/$br_server/options
echo BOOTPROTO=static >> /etc/net/ifaces/$br_server/options
echo ONBOOT=yes >> /etc/net/ifaces/$br_server/options
echo ${host[br]}/${prefix[br]} > /etc/net/ifaces/$br_server/ipv4address
echo default via ${gateway[br]} > /etc/net/ifaces/$br_server/ipv4route
systemctl restart network
ip -br addr
ip route
LABEND


printf '\n===== 01 | HQ-CLI =====\n'
cat <<LABEND
hostnamectl set-hostname hq-cli.${domain}
ip link show $hq_client >/dev/null
mkdir -p /etc/net/ifaces/$hq_client
touch /etc/net/ifaces/$hq_client/options
sed -i -E '/^(TYPE|BOOTPROTO|ONBOOT)=/d' /etc/net/ifaces/$hq_client/options
echo TYPE=eth >> /etc/net/ifaces/$hq_client/options
echo BOOTPROTO=static >> /etc/net/ifaces/$hq_client/options
echo ONBOOT=yes >> /etc/net/ifaces/$hq_client/options
echo ${host[cli]}/${prefix[cli]} > /etc/net/ifaces/$hq_client/ipv4address
echo default via ${gateway[cli]} > /etc/net/ifaces/$hq_client/ipv4route
systemctl restart network
ip -br addr
ip route
LABEND


printf '\n===== 01 | HQ-RTR =====\n'
cat <<LABEND
configure terminal
hostname hq-rtr
ip domain-name ${domain}
interface vl100
ip address ${gateway[srv]}/${prefix[srv]}
exit
interface vl200
ip address ${gateway[cli]}/${prefix[cli]}
exit
interface vl999
ip address ${gateway[mgmt]}/${prefix[mgmt]}
exit
write memory
exit
LABEND


printf '\n===== 01 | HQ-SRV =====\n'
cat <<LABEND
hostnamectl set-hostname hq-srv.${domain}
ip link show $hq_server >/dev/null
mkdir -p /etc/net/ifaces/$hq_server
touch /etc/net/ifaces/$hq_server/options
sed -i -E '/^(TYPE|BOOTPROTO|ONBOOT)=/d' /etc/net/ifaces/$hq_server/options
echo TYPE=eth >> /etc/net/ifaces/$hq_server/options
echo BOOTPROTO=static >> /etc/net/ifaces/$hq_server/options
echo ONBOOT=yes >> /etc/net/ifaces/$hq_server/options
echo ${host[srv]}/${prefix[srv]} > /etc/net/ifaces/$hq_server/ipv4address
echo default via ${gateway[srv]} > /etc/net/ifaces/$hq_server/ipv4route
systemctl restart network
ip -br addr
ip route
LABEND


printf '\n===== 01 | ISP =====\n'
cat <<LABEND
hostnamectl set-hostname isp
ip -br addr
ip route
LABEND


printf '\n===== 02 | BR-RTR =====\n'
cat <<LABEND
configure terminal
interface isp
ip address ${host[brwan]}/${prefix[brwan]}
exit
ip route 0.0.0.0/0 ${gateway[brwan]}
port $br_wan
service-instance $br_wan/isp
encapsulation untagged
connect ip interface isp
exit
exit
write memory
exit
LABEND


printf '\n===== 02 | HQ-RTR =====\n'
cat <<LABEND
configure terminal
interface isp
ip address ${host[hqwan]}/${prefix[hqwan]}
exit
ip route 0.0.0.0/0 ${gateway[hqwan]}
port $hq_wan
service-instance $hq_wan/isp
encapsulation untagged
connect ip interface isp
exit
exit
write memory
exit
LABEND


printf '\n===== 02 | ISP =====\n'
cat <<LABEND
ip route get 1.1.1.1 | grep -F 'dev $isp_wan '
ip link show $isp_hq >/dev/null
mkdir -p /etc/net/ifaces/$isp_hq
touch /etc/net/ifaces/$isp_hq/options
sed -i -E '/^(TYPE|BOOTPROTO|ONBOOT)=/d' /etc/net/ifaces/$isp_hq/options
echo TYPE=eth >> /etc/net/ifaces/$isp_hq/options
echo BOOTPROTO=static >> /etc/net/ifaces/$isp_hq/options
echo ONBOOT=yes >> /etc/net/ifaces/$isp_hq/options
echo ${gateway[hqwan]}/${prefix[hqwan]} > /etc/net/ifaces/$isp_hq/ipv4address
ip link show $isp_br >/dev/null
mkdir -p /etc/net/ifaces/$isp_br
touch /etc/net/ifaces/$isp_br/options
sed -i -E '/^(TYPE|BOOTPROTO|ONBOOT)=/d' /etc/net/ifaces/$isp_br/options
echo TYPE=eth >> /etc/net/ifaces/$isp_br/options
echo BOOTPROTO=static >> /etc/net/ifaces/$isp_br/options
echo ONBOOT=yes >> /etc/net/ifaces/$isp_br/options
echo ${gateway[brwan]}/${prefix[brwan]} > /etc/net/ifaces/$isp_br/ipv4address
touch /etc/net/sysctl.conf
sed -i '/^[[:space:]]*net[.]ipv4[.]ip_forward[[:space:]]*=/d' /etc/net/sysctl.conf
echo 'net.ipv4.ip_forward = 1' >> /etc/net/sysctl.conf
systemctl restart network
sysctl -w net.ipv4.ip_forward=1
if ! command -v iptables >/dev/null; then apt-get update && apt-get install -y iptables; fi
if ! iptables -t nat -C POSTROUTING -s ${network[hqwan]} -o $isp_wan -j MASQUERADE 2>/dev/null; then iptables -t nat -A POSTROUTING -s ${network[hqwan]} -o $isp_wan -j MASQUERADE; fi
if ! iptables -t nat -C POSTROUTING -s ${network[brwan]} -o $isp_wan -j MASQUERADE 2>/dev/null; then iptables -t nat -A POSTROUTING -s ${network[brwan]} -o $isp_wan -j MASQUERADE; fi
iptables-save > /etc/sysconfig/iptables
systemctl enable --now iptables
iptables -t nat -S POSTROUTING
LABEND


printf '\n===== 03 | BR-RTR =====\n'
cat <<LABEND
configure terminal
username net_admin
password ${password}
role admin
exit
write memory
exit
LABEND


printf '\n===== 03 | BR-SRV =====\n'
cat <<LABEND
if ! id sshuser >/dev/null 2>&1; then useradd -m -u 2026 sshuser; fi
test "\$(id -u sshuser)" = 2026 && echo 'sshuser:${password}' | chpasswd
test "\$(id -u sshuser)" = 2026 && usermod -aG wheel sshuser
id sshuser
visudo -c
LABEND


printf '\n===== 03 | HQ-RTR =====\n'
cat <<LABEND
configure terminal
username net_admin
password ${password}
role admin
exit
write memory
exit
LABEND


printf '\n===== 03 | HQ-SRV =====\n'
cat <<LABEND
if ! id sshuser >/dev/null 2>&1; then useradd -m -u 2026 sshuser; fi
test "\$(id -u sshuser)" = 2026 && echo 'sshuser:${password}' | chpasswd
test "\$(id -u sshuser)" = 2026 && usermod -aG wheel sshuser
id sshuser
visudo -c
LABEND


printf '\n===== 04 | HQ-RTR =====\n'
cat <<LABEND
configure terminal
port $hq_lan
service-instance $hq_lan/vl100
encapsulation dot1q 100 exact
rewrite pop 1
connect ip interface vl100
exit
exit
port $hq_lan
service-instance $hq_lan/vl200
encapsulation dot1q 200 exact
rewrite pop 1
connect ip interface vl200
exit
exit
port $hq_lan
service-instance $hq_lan/vl999
encapsulation dot1q 999 exact
rewrite pop 1
connect ip interface vl999
exit
exit
write memory
exit
LABEND


printf '\n===== 05 | BR-SRV =====\n'
cat <<LABEND
echo 'Authorized access only' > /etc/openssh/ssh-banner
eco_ssh_tmp=\$(mktemp)
echo 'Port 2026' > "\$eco_ssh_tmp"
echo 'AllowUsers sshuser' >> "\$eco_ssh_tmp"
echo 'MaxAuthTries 2' >> "\$eco_ssh_tmp"
echo 'Banner /etc/openssh/ssh-banner' >> "\$eco_ssh_tmp"
sed -E '1,/^[[:space:]]*Match[[:space:]]/I { /^[[:space:]]*(Port|AllowUsers|MaxAuthTries|Banner)[[:space:]]/Id; }' /etc/openssh/sshd_config >> "\$eco_ssh_tmp"
cp -n /etc/openssh/sshd_config /etc/openssh/sshd_config.before-lab
sshd -t -f "\$eco_ssh_tmp" && install -m 0600 "\$eco_ssh_tmp" /etc/openssh/sshd_config
rm -f -- "\$eco_ssh_tmp"
unset eco_ssh_tmp
sshd -t && systemctl restart sshd
sshd -T | grep -E '^(port|allowusers|maxauthtries|banner) '
LABEND


printf '\n===== 05 | HQ-SRV =====\n'
cat <<LABEND
echo 'Authorized access only' > /etc/openssh/ssh-banner
eco_ssh_tmp=\$(mktemp)
echo 'Port 2026' > "\$eco_ssh_tmp"
echo 'AllowUsers sshuser' >> "\$eco_ssh_tmp"
echo 'MaxAuthTries 2' >> "\$eco_ssh_tmp"
echo 'Banner /etc/openssh/ssh-banner' >> "\$eco_ssh_tmp"
sed -E '1,/^[[:space:]]*Match[[:space:]]/I { /^[[:space:]]*(Port|AllowUsers|MaxAuthTries|Banner)[[:space:]]/Id; }' /etc/openssh/sshd_config >> "\$eco_ssh_tmp"
cp -n /etc/openssh/sshd_config /etc/openssh/sshd_config.before-lab
sshd -t -f "\$eco_ssh_tmp" && install -m 0600 "\$eco_ssh_tmp" /etc/openssh/sshd_config
rm -f -- "\$eco_ssh_tmp"
unset eco_ssh_tmp
sshd -t && systemctl restart sshd
sshd -T | grep -E '^(port|allowusers|maxauthtries|banner) '
LABEND


printf '\n===== 06 | BR-RTR =====\n'
cat <<LABEND
configure terminal
interface tunnel.0
ip address ${host[gre]}/${prefix[gre]}
ip tunnel ${host[brwan]} ${host[hqwan]} mode gre
exit
write memory
exit
LABEND


printf '\n===== 06 | HQ-RTR =====\n'
cat <<LABEND
configure terminal
interface tunnel.0
ip address ${gateway[gre]}/${prefix[gre]}
ip tunnel ${host[hqwan]} ${host[brwan]} mode gre
exit
write memory
exit
LABEND


printf '\n===== 07 | BR-RTR =====\n'
cat <<LABEND
configure terminal
router ospf 1
ospf router-id ${host[gre]}
passive-interface default
no passive-interface tunnel.0
network ${network[gre]} area 0
network ${network[br]} area 0
exit
interface tunnel.0
ip ospf authentication message-digest
ip ospf message-digest-key 1 md5 ${key}
exit
write memory
exit
LABEND


printf '\n===== 07 | HQ-RTR =====\n'
cat <<LABEND
configure terminal
router ospf 1
ospf router-id ${gateway[gre]}
passive-interface default
no passive-interface tunnel.0
network ${network[gre]} area 0
network ${network[srv]} area 0
network ${network[cli]} area 0
network ${network[mgmt]} area 0
exit
interface tunnel.0
ip ospf authentication message-digest
ip ospf message-digest-key 1 md5 ${key}
exit
write memory
exit
LABEND


printf '\n===== 08 | BR-RTR =====\n'
cat <<LABEND
configure terminal
interface isp
ip nat outside
exit
interface int1
ip nat inside
exit
ip nat pool BR-Net ${first[br]}-${last[br]}
ip nat source dynamic inside-to-outside pool BR-Net overload interface isp
write memory
exit
LABEND


printf '\n===== 08 | HQ-RTR =====\n'
cat <<LABEND
configure terminal
interface isp
ip nat outside
exit
interface vl100
ip nat inside
exit
ip nat pool VLAN100 ${first[srv]}-${last[srv]}
ip nat source dynamic inside-to-outside pool VLAN100 overload interface isp
interface vl200
ip nat inside
exit
ip nat pool VLAN200 ${first[cli]}-${last[cli]}
ip nat source dynamic inside-to-outside pool VLAN200 overload interface isp
interface vl999
ip nat inside
exit
ip nat pool VLAN999 ${first[mgmt]}-${last[mgmt]}
ip nat source dynamic inside-to-outside pool VLAN999 overload interface isp
write memory
exit
LABEND


printf '\n===== 09 | HQ-CLI =====\n'
cat <<LABEND
sed -i 's/^BOOTPROTO=.*/BOOTPROTO=dhcp/' /etc/net/ifaces/$hq_client/options
for f in /etc/net/ifaces/$hq_client/ipv4address /etc/net/ifaces/$hq_client/ipv4route; do if test -f "\$f"; then mv "\$f" "\$f.static"; fi; done
systemctl restart network
ip -br addr
ip route
cat /etc/resolv.conf
LABEND


printf '\n===== 09 | HQ-RTR =====\n'
cat <<LABEND
configure terminal
ip pool VLAN200 $dhcp_min-$dhcp_max
dhcp-server 1
pool VLAN200 1
mask ${prefix[cli]}
gateway ${gateway[cli]}
dns ${host[srv]}
domain-name ${domain}
exit
exit
interface vl200
dhcp-server 1
exit
write memory
exit
LABEND


printf '\n===== 10 | HQ-SRV =====\n'
cat <<LABEND
apt-get update
apt-get install -y bind bind-utils
cp -n /var/lib/bind/etc/options.conf /var/lib/bind/etc/options.conf.before-lab
cp -n /var/lib/bind/etc/rfc1912.conf /var/lib/bind/etc/rfc1912.conf.before-lab
echo 'options {' > /var/lib/bind/etc/options.conf
echo '    directory "/etc/zone";' >> /var/lib/bind/etc/options.conf
echo '    listen-on { 127.0.0.1; ${host[srv]}; };' >> /var/lib/bind/etc/options.conf
echo '    allow-query { localhost; ${network[srv]}; ${network[cli]}; ${network[mgmt]}; ${network[br]}; };' >> /var/lib/bind/etc/options.conf
echo '    recursion yes;' >> /var/lib/bind/etc/options.conf
echo '    forwarders { 77.88.8.7; };' >> /var/lib/bind/etc/options.conf
echo '};' >> /var/lib/bind/etc/options.conf
mkdir -p /var/lib/bind/etc/zone
sed -i '/^include \\"\\/etc\\/lab-zones.conf\\";\$/d' /var/lib/bind/etc/rfc1912.conf
echo 'include "/etc/lab-zones.conf";' >> /var/lib/bind/etc/rfc1912.conf
echo 'zone "${domain}" { type master; file "${domain}"; };' > /var/lib/bind/etc/lab-zones.conf
LABEND
for zone in "${!ptr[@]}"; do
    echo "echo 'zone \"$zone\" { type master; file \"$zone\"; };' >> /var/lib/bind/etc/lab-zones.conf"
done
cat <<LABEND
eco_serial=\$(date +%s)
echo '\$TTL 3600' > /var/lib/bind/etc/zone/${domain}
echo '@ IN SOA hq-srv.${domain}. hostmaster.${domain}. ( '"\$eco_serial"' 3600 900 604800 3600 )' >> /var/lib/bind/etc/zone/${domain}
echo '@ IN NS hq-srv.${domain}.' >> /var/lib/bind/etc/zone/${domain}
echo 'hq-srv IN A ${host[srv]}' >> /var/lib/bind/etc/zone/${domain}
echo 'hq-rtr IN A ${gateway[srv]}' >> /var/lib/bind/etc/zone/${domain}
echo 'hq-cli IN A ${host[cli]}' >> /var/lib/bind/etc/zone/${domain}
echo 'br-srv IN A ${host[br]}' >> /var/lib/bind/etc/zone/${domain}
echo 'br-rtr IN A ${gateway[br]}' >> /var/lib/bind/etc/zone/${domain}
echo 'web IN A ${gateway[brwan]}' >> /var/lib/bind/etc/zone/${domain}
echo 'docker IN A ${gateway[hqwan]}' >> /var/lib/bind/etc/zone/${domain}
chgrp named /var/lib/bind/etc/zone/${domain}
chmod 640 /var/lib/bind/etc/zone/${domain}
named-checkzone ${domain} /var/lib/bind/etc/zone/${domain}
LABEND
for zone in "${!ptr[@]}"; do
    cat <<LABEND
echo '\$TTL 3600' > /var/lib/bind/etc/zone/$zone
echo '@ IN SOA hq-srv.${domain}. hostmaster.${domain}. ( '"\$eco_serial"' 3600 900 604800 3600 )' >> /var/lib/bind/etc/zone/$zone
echo '@ IN NS hq-srv.${domain}.' >> /var/lib/bind/etc/zone/$zone
LABEND
    while IFS= read -r record; do
        printf "echo '%s' >> /var/lib/bind/etc/zone/%s\n" "$record" "$zone"
    done <<< "${ptr[$zone]%$'\n'}"
    cat <<LABEND
chgrp named /var/lib/bind/etc/zone/$zone
chmod 640 /var/lib/bind/etc/zone/$zone
named-checkzone $zone /var/lib/bind/etc/zone/$zone
LABEND
done
cat <<LABEND
chgrp named /var/lib/bind/etc/lab-zones.conf /var/lib/bind/etc/options.conf /var/lib/bind/etc/rfc1912.conf
named-checkconf -t /var/lib/bind -z /etc/named.conf
systemctl enable bind
named-checkconf -t /var/lib/bind -z /etc/named.conf && systemctl restart bind
host hq-srv.${domain} ${host[srv]}
host ${host[cli]} ${host[srv]}
unset eco_serial
LABEND


printf '\n===== 11 | BR-RTR =====\n'
cat <<LABEND
configure terminal
ntp timezone utc+3
write memory
exit
LABEND


printf '\n===== 11 | BR-SRV =====\n'
cat <<LABEND
timedatectl set-timezone Europe/Moscow
timedatectl
LABEND


printf '\n===== 11 | HQ-CLI =====\n'
cat <<LABEND
timedatectl set-timezone Europe/Moscow
timedatectl
LABEND


printf '\n===== 11 | HQ-RTR =====\n'
cat <<LABEND
configure terminal
ntp timezone utc+3
write memory
exit
LABEND


printf '\n===== 11 | HQ-SRV =====\n'
cat <<LABEND
timedatectl set-timezone Europe/Moscow
timedatectl
LABEND


printf '\n===== 11 | ISP =====\n'
cat <<LABEND
timedatectl set-timezone Europe/Moscow
timedatectl
LABEND


} > "$tmp"
# Build the device view from the same rendered commands.
grouped=all-in-one.txt
if (( sample )); then grouped=sample-all-in-one.txt; fi
bydev=$(mktemp ./.all-in-one.XXXXXXXX)
trap 'rm -f -- "$tmp" "$bydev"' EXIT
declare -A blocks=() numbers=()
device=''
while IFS= read -r line; do
    if [[ $line =~ ^=====[[:space:]]([0-9][0-9])[[:space:]]\|[[:space:]]([A-Z-]+)[[:space:]]=====$ ]]; then
        device=${BASH_REMATCH[2]}
        numbers[$device]+=" ${BASH_REMATCH[1]}"
    elif [[ -n $device ]]; then
        blocks[$device]+="$line"$'\n'
    fi
done < "$tmp"
for device in ISP HQ-RTR BR-RTR HQ-SRV BR-SRV HQ-CLI; do
    [[ -n ${blocks[$device]:-} ]] || fail "No commands for $device"
    printf '===== %s | Tasks%s =====\n' "$device" "${numbers[$device]}"
    if [[ $device == *-RTR ]]; then
        # Enter config once from privileged mode. Keep all nested exits.
        echo 'configure terminal'
        while IFS= read -r line; do
            case "$line" in
                ''|'configure terminal') continue ;;
                'write memory')
                    IFS= read -r line && [[ $line == exit ]] || fail "Unexpected router block ending"
                    continue ;;
            esac
            printf '%s\n' "$line"
        done <<< "${blocks[$device]}"
        echo 'write memory'
        echo 'exit'
    else
        printf '%s' "${blocks[$device]}"
    fi
    echo
done > "$bydev"
for dest in "$out" "$grouped"; do
    [[ ! -d $dest ]] || fail "$dest is a directory"
done
mv -T "$tmp" "$out"
mv -T "$bydev" "$grouped"
trap - EXIT
echo "Saved $out and $grouped"
echo 'Both files contain credentials. Keep them private.'
