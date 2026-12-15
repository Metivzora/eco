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

# EDIT THIS SECTION: gateway/prefix and second host
segment srv 192.168.100.1/27 192.168.100.2
segment cli 192.168.200.1/24 192.168.200.2
segment mgmt 192.168.99.1/29
segment br 192.168.0.1/28 192.168.0.2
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

(( prefix[srv]>=27 && prefix[cli]<=27 && prefix[mgmt]>=29 && prefix[br]>=28 && prefix[gre]==30 )) || fail "Check lab subnet sizes"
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
declare -A ptr=()
reverse_record() {
    local a b c d zone
    IFS=. read -r a b c d <<< "$1"
    zone=$c.$b.$a.in-addr.arpa
    ptr[$zone]+="$d IN PTR $2.au-team.irpo."$'\n'
}
reverse_record "${host[srv]}" hq-srv
reverse_record "${gateway[srv]}" hq-rtr
reverse_record "${host[cli]}" hq-cli
if [[ ${1:-} == --sample ]]; then
    password='<PASSWORD>'
    key='<KEY>'
    out=tasks
else
    read -rsp 'Lab account password: ' password
    echo
    read -rsp 'Shared OSPF key: ' key
    echo
    for secret in "$password" "$key"; do
        [[ $secret =~ ^[a-zA-Z0-9@._-]{8,16}$ ]] || fail 'Use 8-16 characters: letters, digits, @._-'
    done
    out=local
fi
stage=$(mktemp -d ./.lab.XXXXXXXX)
trap 'rm -rf -- "$stage"' EXIT
mkdir -p "$stage"/{01..11}

# 01 BR-RTR
{
cat <<LABEND
configure terminal
hostname br-rtr
ip domain-name au-team.irpo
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
} > "$stage/01/BR-RTR.txt"

# 01 BR-SRV
{
cat <<LABEND
(
set -eu
hostnamectl set-hostname br-srv.au-team.irpo
ip link show $br_server >/dev/null
mkdir -p /etc/net/ifaces/$br_server
cd /etc/net/ifaces/$br_server
touch options
sed -i -E '/^(TYPE|BOOTPROTO|ONBOOT)=/d' options
printf '%s\\n' TYPE=eth BOOTPROTO=static ONBOOT=yes >> options
echo ${host[br]}/${prefix[br]} > ipv4address
echo default via ${gateway[br]} > ipv4route
systemctl restart network
ip -br addr
ip route
)
LABEND
} > "$stage/01/BR-SRV.txt"

# 01 HQ-CLI
{
cat <<LABEND
(
set -eu
hostnamectl set-hostname hq-cli.au-team.irpo
ip link show $hq_client >/dev/null
mkdir -p /etc/net/ifaces/$hq_client
cd /etc/net/ifaces/$hq_client
touch options
sed -i -E '/^(TYPE|BOOTPROTO|ONBOOT)=/d' options
printf '%s\\n' TYPE=eth BOOTPROTO=static ONBOOT=yes >> options
echo ${host[cli]}/${prefix[cli]} > ipv4address
echo default via ${gateway[cli]} > ipv4route
systemctl restart network
ip -br addr
ip route
)
LABEND
} > "$stage/01/HQ-CLI.txt"

# 01 HQ-RTR
{
cat <<LABEND
configure terminal
hostname hq-rtr
ip domain-name au-team.irpo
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
} > "$stage/01/HQ-RTR.txt"

# 01 HQ-SRV
{
cat <<LABEND
(
set -eu
hostnamectl set-hostname hq-srv.au-team.irpo
ip link show $hq_server >/dev/null
mkdir -p /etc/net/ifaces/$hq_server
cd /etc/net/ifaces/$hq_server
touch options
sed -i -E '/^(TYPE|BOOTPROTO|ONBOOT)=/d' options
printf '%s\\n' TYPE=eth BOOTPROTO=static ONBOOT=yes >> options
echo ${host[srv]}/${prefix[srv]} > ipv4address
echo default via ${gateway[srv]} > ipv4route
systemctl restart network
ip -br addr
ip route
)
LABEND
} > "$stage/01/HQ-SRV.txt"

# 01 ISP
{
cat <<LABEND
(
set -eu
hostnamectl set-hostname isp
ip -br addr
ip route
)
LABEND
} > "$stage/01/ISP.txt"

# 02 BR-RTR
{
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
} > "$stage/02/BR-RTR.txt"

# 02 HQ-RTR
{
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
} > "$stage/02/HQ-RTR.txt"

# 02 ISP
{
cat <<LABEND
(
set -eu
ip route get 1.1.1.1 | grep -F 'dev $isp_wan '
ip link show $isp_hq >/dev/null
mkdir -p /etc/net/ifaces/$isp_hq
cd /etc/net/ifaces/$isp_hq
touch options
sed -i -E '/^(TYPE|BOOTPROTO|ONBOOT)=/d' options
printf '%s\\n' TYPE=eth BOOTPROTO=static ONBOOT=yes >> options
echo ${gateway[hqwan]}/${prefix[hqwan]} > ipv4address
ip link show $isp_br >/dev/null
mkdir -p /etc/net/ifaces/$isp_br
cd /etc/net/ifaces/$isp_br
touch options
sed -i -E '/^(TYPE|BOOTPROTO|ONBOOT)=/d' options
printf '%s\\n' TYPE=eth BOOTPROTO=static ONBOOT=yes >> options
echo ${gateway[brwan]}/${prefix[brwan]} > ipv4address
touch /etc/net/sysctl.conf
sed -i '/^[[:space:]]*net[.]ipv4[.]ip_forward[[:space:]]*=/d' /etc/net/sysctl.conf
echo 'net.ipv4.ip_forward = 1' >> /etc/net/sysctl.conf
systemctl restart network
sysctl -w net.ipv4.ip_forward=1
if ! command -v iptables >/dev/null; then apt-get update && apt-get install -y iptables; fi
iptables -t nat -C POSTROUTING -s ${network[hqwan]} -o $isp_wan -j MASQUERADE 2>/dev/null || iptables -t nat -A POSTROUTING -s ${network[hqwan]} -o $isp_wan -j MASQUERADE
iptables -t nat -C POSTROUTING -s ${network[brwan]} -o $isp_wan -j MASQUERADE 2>/dev/null || iptables -t nat -A POSTROUTING -s ${network[brwan]} -o $isp_wan -j MASQUERADE
iptables-save > /etc/sysconfig/iptables
systemctl enable --now iptables
iptables -t nat -S POSTROUTING
)
LABEND
} > "$stage/02/ISP.txt"

# 03 BR-RTR
{
cat <<LABEND
configure terminal
username net_admin
password ${password}
role admin
exit
write memory
exit
LABEND
} > "$stage/03/BR-RTR.txt"

# 03 BR-SRV
{
cat <<LABEND
(
set -eu
id sshuser >/dev/null 2>&1 || useradd -m -u 2026 sshuser
test "\$(id -u sshuser)" = 2026
echo 'sshuser:${password}' | chpasswd
usermod -aG wheel sshuser
tmp=\$(mktemp)
trap 'rm -f "\$tmp"' EXIT
cat /etc/sudoers > "\$tmp"
rule='sshuser ALL=(ALL:ALL) NOPASSWD: ALL'
grep -Fxq "\$rule" "\$tmp" || printf "\\n%s\\n" "\$rule" >> "\$tmp"
visudo -cf "\$tmp"
install -m 0440 "\$tmp" /etc/sudoers
su - sshuser -c 'sudo -n whoami'
)
LABEND
} > "$stage/03/BR-SRV.txt"

# 03 HQ-RTR
{
cat <<LABEND
configure terminal
username net_admin
password ${password}
role admin
exit
write memory
exit
LABEND
} > "$stage/03/HQ-RTR.txt"

# 03 HQ-SRV
{
cat <<LABEND
(
set -eu
id sshuser >/dev/null 2>&1 || useradd -m -u 2026 sshuser
test "\$(id -u sshuser)" = 2026
echo 'sshuser:${password}' | chpasswd
usermod -aG wheel sshuser
tmp=\$(mktemp)
trap 'rm -f "\$tmp"' EXIT
cat /etc/sudoers > "\$tmp"
rule='sshuser ALL=(ALL:ALL) NOPASSWD: ALL'
grep -Fxq "\$rule" "\$tmp" || printf "\\n%s\\n" "\$rule" >> "\$tmp"
visudo -cf "\$tmp"
install -m 0440 "\$tmp" /etc/sudoers
su - sshuser -c 'sudo -n whoami'
)
LABEND
} > "$stage/03/HQ-SRV.txt"

# 04 HQ-RTR
{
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
} > "$stage/04/HQ-RTR.txt"

# 05 BR-SRV
{
cat <<LABEND
(
set -eu
cd /etc/openssh
echo 'Authorized access only' > ssh-banner
tmp=\$(mktemp)
trap 'rm -f "\$tmp"' EXIT
printf '%s\\n' 'Port 2026' 'AllowUsers sshuser' 'MaxAuthTries 2' 'Banner /etc/openssh/ssh-banner' > "\$tmp" 
sed -E '1,/^[[:space:]]*Match[[:space:]]/I { /^[[:space:]]*(Port|AllowUsers|MaxAuthTries|Banner)[[:space:]]/Id; }' sshd_config >> "\$tmp" 
sshd -t -f "\$tmp"
cp -n sshd_config sshd_config.before-lab
install -m 0600 "\$tmp" sshd_config
systemctl restart sshd
sshd -T | grep -E '^(port|allowusers|maxauthtries|banner) '
)
LABEND
} > "$stage/05/BR-SRV.txt"

# 05 HQ-SRV
{
cat <<LABEND
(
set -eu
cd /etc/openssh
echo 'Authorized access only' > ssh-banner
tmp=\$(mktemp)
trap 'rm -f "\$tmp"' EXIT
printf '%s\\n' 'Port 2026' 'AllowUsers sshuser' 'MaxAuthTries 2' 'Banner /etc/openssh/ssh-banner' > "\$tmp" 
sed -E '1,/^[[:space:]]*Match[[:space:]]/I { /^[[:space:]]*(Port|AllowUsers|MaxAuthTries|Banner)[[:space:]]/Id; }' sshd_config >> "\$tmp" 
sshd -t -f "\$tmp"
cp -n sshd_config sshd_config.before-lab
install -m 0600 "\$tmp" sshd_config
systemctl restart sshd
sshd -T | grep -E '^(port|allowusers|maxauthtries|banner) '
)
LABEND
} > "$stage/05/HQ-SRV.txt"

# 06 BR-RTR
{
cat <<LABEND
configure terminal
interface tunnel.0
ip address ${host[gre]}/${prefix[gre]}
ip tunnel ${host[brwan]} ${host[hqwan]} mode gre
exit
write memory
exit
LABEND
} > "$stage/06/BR-RTR.txt"

# 06 HQ-RTR
{
cat <<LABEND
configure terminal
interface tunnel.0
ip address ${gateway[gre]}/${prefix[gre]}
ip tunnel ${host[hqwan]} ${host[brwan]} mode gre
exit
write memory
exit
LABEND
} > "$stage/06/HQ-RTR.txt"

# 07 BR-RTR
{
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
} > "$stage/07/BR-RTR.txt"

# 07 HQ-RTR
{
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
} > "$stage/07/HQ-RTR.txt"

# 08 BR-RTR
{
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
} > "$stage/08/BR-RTR.txt"

# 08 HQ-RTR
{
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
} > "$stage/08/HQ-RTR.txt"

# 09 HQ-CLI
{
cat <<LABEND
(
set -eu
cd /etc/net/ifaces/$hq_client
sed -i 's/^BOOTPROTO=.*/BOOTPROTO=dhcp/' options
for f in ipv4address ipv4route; do if test -f "\$f"; then mv "\$f" "\$f.static"; fi; done
systemctl restart network
ip -br addr
ip route
cat /etc/resolv.conf
)
LABEND
} > "$stage/09/HQ-CLI.txt"

# 09 HQ-RTR
{
cat <<LABEND
configure terminal
ip pool VLAN200 $dhcp_min-$dhcp_max
dhcp-server 1
pool VLAN200 1
mask ${prefix[cli]}
gateway ${gateway[cli]}
dns ${host[srv]}
domain-name au-team.irpo
exit
exit
interface vl200
dhcp-server 1
exit
write memory
exit
LABEND
} > "$stage/09/HQ-RTR.txt"

# 10 HQ-SRV
{
cat <<LABEND
(
set -eu
apt-get update
apt-get install -y bind bind-utils
cd /var/lib/bind/etc
cp -n options.conf options.conf.before-lab
cp -n rfc1912.conf rfc1912.conf.before-lab
cat > options.conf <<'LABOPT'
options {
    directory "/etc/zone";
    listen-on { 127.0.0.1; ${host[srv]}; };
    allow-query { localhost; ${network[srv]}; ${network[cli]}; ${network[mgmt]}; ${network[br]}; };
    recursion yes;
    forwarders { 77.88.8.7; };
};
LABOPT
mkdir -p zone
sed -i '/^include \\"\\/etc\\/lab-zones.conf\\";\$/d' rfc1912.conf
echo 'include "/etc/lab-zones.conf";' >> rfc1912.conf
cat > lab-zones.conf <<'LABZONES'
zone "au-team.irpo" { type master; file "au-team.irpo"; };
LABEND
for zone in "${!ptr[@]}"; do
    echo "zone \"$zone\" { type master; file \"$zone\"; };"
done
cat <<LABEND
LABZONES
serial=\$(date +%s)
cat > zone/au-team.irpo <<LABRR
\\\$TTL 3600
@ IN SOA hq-srv.au-team.irpo. hostmaster.au-team.irpo. ( \$serial 3600 900 604800 3600 )
@ IN NS hq-srv.au-team.irpo.
hq-srv IN A ${host[srv]}
hq-rtr IN A ${gateway[srv]}
hq-cli IN A ${host[cli]}
br-srv IN A ${host[br]}
br-rtr IN A ${gateway[br]}
web IN A ${gateway[brwan]}
docker IN A ${gateway[hqwan]}
LABRR
chgrp named zone/au-team.irpo
chmod 640 zone/au-team.irpo
named-checkzone au-team.irpo zone/au-team.irpo
LABEND
for zone in "${!ptr[@]}"; do
    cat <<LABEND
cat > zone/$zone <<LABRR
\\\$TTL 3600
@ IN SOA hq-srv.au-team.irpo. hostmaster.au-team.irpo. ( \$serial 3600 900 604800 3600 )
@ IN NS hq-srv.au-team.irpo.
${ptr[$zone]%$'\n'}
LABRR
chgrp named zone/$zone
chmod 640 zone/$zone
named-checkzone $zone zone/$zone
LABEND
done
cat <<LABEND
chgrp named lab-zones.conf options.conf rfc1912.conf
named-checkconf -t /var/lib/bind -z /etc/named.conf
systemctl enable bind
systemctl restart bind
host hq-srv.au-team.irpo ${host[srv]}
host ${host[cli]} ${host[srv]}
)
LABEND
} > "$stage/10/HQ-SRV.txt"

# 11 BR-RTR
{
cat <<LABEND
configure terminal
ntp timezone utc+3
write memory
exit
LABEND
} > "$stage/11/BR-RTR.txt"

# 11 BR-SRV
{
cat <<LABEND
(
set -eu
timedatectl set-timezone Europe/Moscow
timedatectl
)
LABEND
} > "$stage/11/BR-SRV.txt"

# 11 HQ-CLI
{
cat <<LABEND
(
set -eu
timedatectl set-timezone Europe/Moscow
timedatectl
)
LABEND
} > "$stage/11/HQ-CLI.txt"

# 11 HQ-RTR
{
cat <<LABEND
configure terminal
ntp timezone utc+3
write memory
exit
LABEND
} > "$stage/11/HQ-RTR.txt"

# 11 HQ-SRV
{
cat <<LABEND
(
set -eu
timedatectl set-timezone Europe/Moscow
timedatectl
)
LABEND
} > "$stage/11/HQ-SRV.txt"

# 11 ISP
{
cat <<LABEND
(
set -eu
timedatectl set-timezone Europe/Moscow
timedatectl
)
LABEND
} > "$stage/11/ISP.txt"

for file in "$stage"/*/*.txt; do
    [[ $file == *-RTR.txt ]] || bash -n "$file"
done
if [[ -e "$out" || -L "$out" ]]; then
    out=$(mktemp -d "./$out.XXXXXXXX")
    rmdir "$out"
fi
mv -T "$stage" "$out"
trap - EXIT
echo "31 files in $out/"
echo "Example: cat $out/01/HQ-RTR.txt"
