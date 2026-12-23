#!/usr/bin/env bash
# ALT Linux + EcoRouter lab. Bash 4.3+. Run with bash generate2.sh.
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
        *) fail "Usage: bash generate2.sh [--auto] [--domain NAME] [--edit] [--clients] [32 16 8 [16]]" ;;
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
# Module 2. Run on a lab workstation. Only the two output files are written.
realm=${domain^^}
short=${realm%%.*}
(( ${#short} <= 15 )) || fail "AD NetBIOS name must fit in 15 characters"
out=module2.txt
grouped=all-in-one2.txt
if (( sample )); then
    out=sample2.txt
    grouped=sample-all-in-one2.txt
    admin=CHANGE_ADMIN
    users=CHANGE_USERS
    web=CHANGE_APP
else
    for field in admin users web; do
        case $field in
            admin) prompt="New Samba Administrator password" ;;
            users) prompt="Initial hquser1-5 password" ;;
            web) prompt="Task sheet password for testdb, webdb and WEB" ;;
        esac
        fallback='P@ssw0rd'
        if [[ $field == admin ]]; then fallback='Admin@2026'; fi
        value=''
        if (( !auto )); then
            read -rsp "$prompt [$fallback]: " value || fail "Missing input"
            echo
        fi
        value=${value:-$fallback}
        [[ $value =~ ^[A-Za-z0-9@._-]{8,48}$ ]] || fail "Use 8-48 characters from A-Z a-z 0-9 @ . _ -"
        if [[ $field != web ]]; then
            [[ $value =~ [a-z] && $value =~ [A-Z] && $value =~ [0-9] ]] || fail "AD needs upper and lower case and a digit"
        fi
        printf -v "$field" '%s' "$value"
    done
    [[ $admin != "$users" && $admin != "$web" ]] || fail "Use a separate AD administrator password"
fi
declare -A vars=([DOM]="$domain" [REALM]="$realm" [NET]="$short" [ADMIN]="$admin" [USERS]="$users" [WEB]="$web"
 [HQ]="${host[srv]}" [BR]="${host[br]}" [CLI]="${host[cli]}" [LAN]="${network[cli]}"
 [HQR]="${gateway[srv]}" [BRR]="${gateway[br]}" [HW]="${host[hqwan]}" [BW]="${host[brwan]}"
 [IH]="${gateway[hqwan]}" [IB]="${gateway[brwan]}")
declare -A sections=() ids=()
tmp=$(mktemp ./.m2.XXXXXXXX)
trap 'rm -f -- "$tmp"' EXIT
other=$(mktemp ./.bydev.XXXXXXXX)
trap 'rm -f -- "$tmp" "$other"' EXIT
block() {
    local num=$1 dev=$2 key body line text=''
    body=$(cat)
    for key in "${!vars[@]}"; do body=${body//%$key%/${vars[$key]}}; done
    [[ ! $body =~ %[A-Z]+% ]] || fail "Unresolved variable in $num $dev"
    if [[ $dev == *-RTR ]]; then
        text=$'configure terminal\n'"$body"$'\nwrite memory\nexit'
    else
        text=$body
    fi
    printf '===== %s | %s =====\n%s\n\n' "$num" "$dev" "$text" >> "$tmp"
    if [[ ${ids[$dev]:-} != *" $num" ]]; then ids[$dev]+=" $num"; fi
    if [[ $dev == *-RTR ]]; then
        sections[$dev]+="$body"$'\n'
    else
        sections[$dev]+="# Task $num"$'\n'"$text"$'\n\n'
    fi
}
block 01 BR-SRV <<'CMD'
apt-get update
apt-get install -y task-samba-dc bind-utils
ok=yes
if test -e /var/lib/samba/private/sam.ldb || test -e /var/lib/samba/private/sam.ldb.d || test -e /var/lib/samba/private/secrets.tdb; then ok=no; echo "Existing Samba domain"; fi
test "$ok" = yes && for svc in smb nmb krb5kdc slapd bind; do if systemctl is-active --quiet "$svc"; then systemctl disable --now "$svc" || { ok=no; break; }; fi; done
test "$ok" = yes
if test "$ok" = yes && test -f /etc/samba/smb.conf; then test ! -e /etc/samba/smb.conf.pre-m2 && mv /etc/samba/smb.conf /etc/samba/smb.conf.pre-m2; fi
test "$ok" = yes && samba-tool domain provision --server-role=dc --realm=%REALM% --domain=%NET% --dns-backend=SAMBA_INTERNAL --host-ip=%BR% --option='dns forwarder = %HQ%' --adminpass='%ADMIN%'
cp /var/lib/samba/private/krb5.conf /etc/krb5.conf
systemctl enable --now samba
printf 'search %DOM%\nnameserver 127.0.0.1\n' > /etc/net/ifaces/ens18/resolv.conf
cat /etc/net/ifaces/ens18/resolv.conf > /etc/resolv.conf
host -t SRV _ldap._tcp.%DOM% 127.0.0.1
samba-tool group add hq
for i in 1 2 3 4 5; do samba-tool user create "hquser$i" '%USERS%' && samba-tool group addmembers hq "hquser$i" || { ok=no; break; }; done
test "$ok" = yes
samba-tool group listmembers hq
printf '%s\n' '%ADMIN%' | kinit Administrator@%REALM%
for rec in hq-srv:%HQ% hq-cli:%CLI% hq-rtr:%HQR% br-rtr:%BRR% web:%IB% docker:%IH%; do samba-tool dns add br-srv.%DOM% %DOM% "${rec%:*}" A "${rec#*:}" --use-kerberos=required || { ok=no; break; }; done
kdestroy
test "$ok" = yes
host web.%DOM% 127.0.0.1
host docker.%DOM% 127.0.0.1
CMD
block 01 HQ-RTR <<'CMD'
dhcp-server 1
pool VLAN200 1
dns %BR%
exit
exit
CMD
block 01 HQ-CLI <<'CMD'
apt-get update
apt-get install -y task-auth-ad-sssd bind-utils openssh-server sudo
printf 'search %DOM%\nnameserver %BR%\n' > /etc/net/ifaces/ens18/resolv.conf
cat /etc/net/ifaces/ens18/resolv.conf > /etc/resolv.conf
host -t SRV _ldap._tcp.%DOM%
system-auth write ad %DOM% hq-cli %NET% administrator '%ADMIN%'
systemctl enable --now sshd
getent passwd hquser1
getent group hq
install -d -m 0750 /etc/sudoers.d
echo "%hq ALL=(root) $(type -P cat), $(type -P grep), $(type -P id)" > /etc/sudoers.d/hq.tmp
chmod 0440 /etc/sudoers.d/hq.tmp
visudo -cf /etc/sudoers.d/hq.tmp && mv /etc/sudoers.d/hq.tmp /etc/sudoers.d/hq
if ! grep -Eq '^(@|#)includedir[[:space:]]+/etc/sudoers.d/?[[:space:]]*$' /etc/sudoers; then echo '#include /etc/sudoers.d/hq' >> /etc/sudoers; fi
visudo -c
sudo -l -U hquser1
CMD
block 02 HQ-SRV raw <<'CMD'
eco_raid=''
eco_raid+='set -eu'$'\n'
eco_raid+='apt-get update'$'\n'
eco_raid+='apt-get install -y mdadm parted e2fsprogs'$'\n'
eco_raid+='lsblk -o NAME,TYPE,SIZE,FSTYPE,MOUNTPOINT'$'\n'
eco_raid+='read -r -p '"'"'Two blank 1 GB disks (full paths) [skip RAID]: '"'"' a b </dev/tty'$'\n'
eco_raid+='if [[ -z $a && -z $b ]]; then echo "RAID skipped"; exit 0; fi'$'\n'
eco_raid+='[[ $a != "$b" && ! -e /dev/md0 ]] || exit 1'$'\n'
eco_raid+='if [[ -d /raid && -n $(ls -A /raid) ]]; then exit 1; fi'$'\n'
eco_raid+='if mountpoint -q /raid || grep -Eq '"'"'[[:space:]]/raid[[:space:]]'"'"' /etc/fstab; then exit 1; fi'$'\n'
eco_raid+='for disk in "$a" "$b"; do'$'\n'
eco_raid+='    [[ $disk =~ ^/dev/(sd|vd|xvd)[a-z]+$ && -b $disk ]] || exit 1'$'\n'
eco_raid+='    [[ $(lsblk -nr -o TYPE "$disk") == disk ]] || exit 1'$'\n'
eco_raid+='    size=$(blockdev --getsize64 "$disk")'$'\n'
eco_raid+='    [[ $size == 1073741824 || $size == 1000000000 ]] || exit 1'$'\n'
eco_raid+='    signatures=$(wipefs -n -o TYPE --noheadings "$disk")'$'\n'
eco_raid+='    [[ -z $signatures ]] || exit 1'$'\n'
eco_raid+=done$'\n'
eco_raid+='read -r -p "Erase $a and $b for RAID0? Type RAID0 [cancel]: " confirm </dev/tty'$'\n'
eco_raid+='[[ $confirm == RAID0 ]] || { echo "RAID cancelled"; exit 0; }'$'\n'
eco_raid+='mdadm --create /dev/md0 --level=0 --raid-devices=2 "$a" "$b"'$'\n'
eco_raid+='udevadm settle'$'\n'
eco_raid+='parted -s /dev/md0 mklabel gpt mkpart primary ext4 1MiB 100%'$'\n'
eco_raid+='udevadm settle'$'\n'
eco_raid+='test -b /dev/md0p1'$'\n'
eco_raid+='mkfs.ext4 /dev/md0p1'$'\n'
eco_raid+='mdadm --detail --brief /dev/md0 >> /etc/mdadm.conf'$'\n'
eco_raid+='mkdir -p /raid'$'\n'
eco_raid+='uuid=$(blkid -s UUID -o value /dev/md0p1)'$'\n'
eco_raid+='echo "UUID=$uuid /raid ext4 defaults 0 2" >> /etc/fstab'$'\n'
eco_raid+='systemctl daemon-reload'$'\n'
eco_raid+='mount /raid'$'\n'
eco_raid+='findmnt /raid'$'\n'
bash -c "$eco_raid"
unset eco_raid
CMD
block 03 HQ-SRV <<'CMD'
mountpoint -q /raid
apt-get install -y nfs-server nfs-utils
mountpoint -q /raid && install -d -m 1777 /raid/nfs
touch /etc/exports
sed -i '\|^/raid/nfs[[:space:]]|d' /etc/exports
mountpoint -q /raid && echo '/raid/nfs %LAN%(rw,sync,root_squash,no_subtree_check)' >> /etc/exports
systemctl enable --now nfs-server
exportfs -rav
CMD
block 03 HQ-CLI <<'CMD'
apt-get install -y nfs-utils nfs-clients
mkdir -p /mnt/nfs
if ! grep -Eq '[[:space:]]/mnt/nfs[[:space:]]' /etc/fstab; then echo '%HQ%:/raid/nfs /mnt/nfs nfs rw,_netdev,nofail,x-systemd.automount 0 0' >> /etc/fstab; fi
systemctl daemon-reload
systemctl start mnt-nfs.automount
ls /mnt/nfs
findmnt /mnt/nfs
CMD
block 04 ISP <<'CMD'
apt-get update
apt-get install -y chrony
cp -n /etc/chrony.conf /etc/chrony.conf.pre-m2
printf 'pool pool.ntp.org iburst minstratum 4\nlocal stratum 5\nallow %HW%/32\nallow %BW%/32\nallow %HQ%/32\nallow %BR%/32\nallow %LAN%\nmakestep 1 3\n' > /etc/chrony.conf
systemctl enable chronyd
systemctl restart chronyd
chronyc tracking
CMD
block 04 HQ-RTR <<'CMD'
ntp server %IH%
CMD
block 04 BR-RTR <<'CMD'
ntp server %IB%
CMD
for dev in HQ-SRV HQ-CLI BR-SRV; do
    vars[TIME]=${vars[IH]}
    if [[ $dev == BR-SRV ]]; then vars[TIME]=${vars[IB]}; fi
    block 04 "$dev" <<'CMD'
apt-get install -y chrony
cp -n /etc/chrony.conf /etc/chrony.conf.pre-m2
printf 'server %TIME% iburst\nmakestep 1 3\n' > /etc/chrony.conf
systemctl enable chronyd
systemctl restart chronyd
chronyc sources -v
CMD
done
block 05 HQ-CLI <<'CMD'
ip -br -4 addr show ens18
systemctl is-active sshd
CMD
block 05 BR-SRV <<'CMD'
apt-get update
apt-get install -y ansible sshpass python3-module-pip
if ! python3 -c "import paramiko" 2>/dev/null; then apt-get install -y python3-module-paramiko; fi
ansible-galaxy collection install ansible.netcommon cisco.ios
install -d -m 0750 /etc/ansible
printf '[defaults]\ninventory = /etc/ansible/hosts\ninterpreter_python = auto_silent\n' > /etc/ansible/ansible.cfg
printf '[linux]\nhq-srv ansible_host=%HQ% ansible_port=2026 ansible_user=sshuser\nhq-cli ansible_host=%CLI% ansible_user=hquser1\n[routers]\nhq-rtr ansible_host=%HQR%\nbr-rtr ansible_host=%BRR%\n[routers:vars]\nansible_user=net_admin\nansible_connection=ansible.netcommon.network_cli\nansible_network_os=cisco.ios.ios\n' > /etc/ansible/hosts
ansible-inventory --graph
CMD
block 05 BR-SRV raw <<'CMD'
# Verify SSH fingerprints and login once per host before using -k.
ssh -p 2026 sshuser@%HQ% true
ssh hquser1@%CLI% true
ssh net_admin@%HQR% 'show port brief'
ssh net_admin@%BRR% 'show port brief'
ansible hq-srv -m ping -k
ansible hq-cli -m ping -k
ansible routers -m ping -k
ansible routers -m ansible.netcommon.cli_command -a 'command="show port brief"' -k
CMD
block 06 BR-SRV <<'CMD'
apt-get install -y docker-engine docker-compose-v2
systemctl enable --now docker
mkdir -p /mnt/additional
if ! mountpoint -q /mnt/additional; then mount -o ro /dev/sr0 /mnt/additional; fi
docker load -i /mnt/additional/docker/site_latest.tar
docker load -i /mnt/additional/docker/mariadb_latest.tar
docker image inspect site:latest mariadb:latest >/dev/null
install -d -m 0700 /opt/testapp
install -m 0600 /dev/null /opt/testapp/compose.yaml.new
dbroot=$(openssl rand -hex 24)
printf '%s\n' 'services:' '  db:' '    image: mariadb:latest' '    container_name: db' '    restart: unless-stopped' '    volumes: ["dbdata:/var/lib/mysql"]' '    environment:' '      MARIADB_DATABASE: testdb' '      MARIADB_USER: testc' '      MARIADB_PASSWORD: "%WEB%"' "      MARIADB_ROOT_PASSWORD: \"$dbroot\"" '  site:' '    image: site:latest' '    container_name: tespapp' '    depends_on: [db]' '    restart: unless-stopped' '    ports: ["8080:8000"]' '    environment:' '      DB_HOST: db' '      DB_PORT: "3306"' '      DB_NAME: testdb' '      DB_TYPE: maria' '      DB_USER: testc' '      DB_PASS: "%WEB%"' 'volumes:' '  dbdata: {}' > /opt/testapp/compose.yaml.new
mv -n /opt/testapp/compose.yaml.new /opt/testapp/compose.yaml
unset dbroot
docker compose -f /opt/testapp/compose.yaml config -q
docker compose -f /opt/testapp/compose.yaml up -d
docker compose -f /opt/testapp/compose.yaml ps
CMD
block 07 HQ-SRV <<'CMD'
apt-get install -y lamp-server python3
mkdir -p /mnt/additional
if ! mountpoint -q /mnt/additional; then mount -o ro /dev/sr0 /mnt/additional; fi
test -s /mnt/additional/web/dump.sql
test -s /mnt/additional/web/index.php
systemctl enable --now mariadb
mariadb -u root -e "CREATE DATABASE IF NOT EXISTS webdb; CREATE USER IF NOT EXISTS 'web'@'localhost' IDENTIFIED BY '%WEB%'; GRANT ALL PRIVILEGES ON webdb.* TO 'web'@'localhost';"
mariadb -u root webdb < /mnt/additional/web/dump.sql
mkdir -p /var/www/html
if test -d /mnt/additional/web/images; then cp -r /mnt/additional/web/images /var/www/html/; fi
if test -f /mnt/additional/web/logo.png; then cp /mnt/additional/web/logo.png /var/www/html/; fi
CMD
block 07 HQ-SRV raw <<'CMD'
eco_php_config=''
eco_php_config+='import re, pathlib, sys'$'\n'
eco_php_config+='src=pathlib.Path('"'"'/mnt/additional/web/index.php'"'"').read_text()'$'\n'
eco_php_config+='fields={'"'"'host|server|servername'"'"':'"'"'localhost'"'"','"'"'user|username|login'"'"':'"'"'web'"'"','"'"'pass|password|passwd|pwd'"'"':'"'"'%WEB%'"'"','"'"'name|database|dbname|basename'"'"':'"'"'webdb'"'"'}'$'\n'
eco_php_config+='for keys,value in fields.items():'$'\n'
eco_php_config+='    pattern=r"""(?im)^(\s*\$(?:db_?|mysql_?)?(?:%s)\s*=\s*)(['"'"'"])[^'"'"'"\n]*\2(\s*;)""" % keys'$'\n'
eco_php_config+='    src,n=re.subn(pattern,lambda m:m[1]+repr(value)+m[3],src)'$'\n'
eco_php_config+='    if n!=1:'$'\n'
eco_php_config+='        sys.exit('"'"'Check variable names in /mnt/additional/web/index.php before installing'"'"')'$'\n'
eco_php_config+='pathlib.Path('"'"'/var/www/html/index.php'"'"').write_text(src)'$'\n'
python3 -c "$eco_php_config"
unset eco_php_config
chmod 0640 /var/www/html/index.php
chgrp apache2 /var/www/html/index.php
systemctl enable --now httpd2
curl -fsS -o /dev/null http://127.0.0.1/
CMD
block 08 HQ-RTR <<'CMD'
ip nat source static tcp %HQ% 80 %HW% 8080
ip nat source static tcp %HQ% 2026 %HW% 2026
CMD
block 08 BR-RTR <<'CMD'
ip nat source static tcp %BR% 8080 %BW% 8080
ip nat source static tcp %BR% 2026 %BW% 2026
CMD
block 09 ISP <<'CMD'
apt-get install -y nginx
mkdir -p /etc/nginx/sites-available.d /etc/nginx/sites-enabled.d
printf '%s\n' 'server {' '    listen 80;' '    server_name web.%DOM%;' '    location / { proxy_set_header Host $host; proxy_pass http://%HW%:8080; }' '}' 'server {' '    listen 80;' '    server_name docker.%DOM%;' '    location / { proxy_set_header Host $host; proxy_pass http://%BW%:8080; }' '}' > /etc/nginx/sites-available.d/m2.conf
ln -sfn /etc/nginx/sites-available.d/m2.conf /etc/nginx/sites-enabled.d/m2.conf
nginx -t
systemctl enable nginx
nginx -t && systemctl restart nginx
CMD
block 10 ISP <<'CMD'
apt-get install -y apache2-htpasswd
touch /etc/nginx/.htpasswd
printf '%s\n' '%WEB%' | htpasswd -iB /etc/nginx/.htpasswd WEB
ngroup=$(ps -eo group:32,args | awk '/nginx: worker process/ && !/awk/ {print $1; exit}')
test -n "$ngroup"
chgrp "$ngroup" /etc/nginx/.htpasswd
chmod 0640 /etc/nginx/.htpasswd
sed -i '/^    auth_basic/d' /etc/nginx/sites-available.d/m2.conf
sed -i '/server_name web[.]/a\    auth_basic "Office";\n    auth_basic_user_file /etc/nginx/.htpasswd;' /etc/nginx/sites-available.d/m2.conf
nginx -t && systemctl reload nginx
curl -s -o /dev/null -w 'Expected 401, got %{http_code}\n' -H 'Host: web.%DOM%' http://127.0.0.1/
CMD
block 11 HQ-CLI <<'CMD'
apt-get update
apt-get install -y yandex-browser-stable
rpm -q yandex-browser-stable
CMD
for dev in ISP HQ-RTR BR-RTR BR-SRV HQ-SRV HQ-CLI; do
    printf '===== %s | Tasks%s =====\n' "$dev" "${ids[$dev]}"
    if [[ $dev == *-RTR ]]; then
        printf 'configure terminal\n%swrite memory\nexit\n\n' "${sections[$dev]}"
    else
        printf '%s' "${sections[$dev]}"
    fi
done > "$other"
for dest in "$out" "$grouped"; do [[ ! -d $dest ]] || fail "$dest is a directory"; done
mv -T "$tmp" "$out"
mv -T "$other" "$grouped"
trap - EXIT
echo "Saved $out and $grouped. Keep both private."
echo 'Use task order across hosts. Run time sync before joining AD. Run Ansible tests after HQ-CLI joins.'
echo 'Verify the HQ-CLI lease matches the inventory and SSH is enabled on both routers.'
echo 'Attach Additional.iso to BR-SRV and HQ-SRV. Only use RAID on blank lab disks.'
