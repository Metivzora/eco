
    
  
#!/usr/bin/env bash
# ALT Linux + EcoRouter lab. Bash 4.3+. Run with bash generate-one.sh.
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

# bash generate-one.sh --edit prompts for addresses. Enter keeps a default.
ask_segment() {
    local name=$1 source=$2 target=${3:-} input
    if [[ ${mode:-} == --edit ]]; then
        read -r -p "$name first host/prefix [$source]: " input
        source=${input:-$source}
        if [[ -n $target ]]; then
            read -r -p "$name second host without mask [$target]: " input
            target=${input:-$target}
        fi
    fi
    segment "$name" "$source" "$target"
}
mode=${1:-}
if [[ $mode == --edit ]]; then
    echo "srv, cli, br: gateway/prefix then server or client IP"
    echo "mgmt: gateway/prefix only"
    echo "hqwan, brwan: ISP/prefix then router IP"
    echo "gre: HQ/prefix then BR IP"
fi

# EDIT THIS SECTION: gateway/prefix and second host
ask_segment srv 192.168.100.1/27 192.168.100.2
ask_segment cli 192.168.200.1/24 192.168.200.2
ask_segment mgmt 192.168.99.1/29
ask_segment br 192.168.0.1/28 192.168.0.2
ask_segment hqwan 172.16.1.1/28 172.16.1.2
ask_segment brwan 172.16.2.1/28 172.16.2.2
ask_segment gre 10.10.10.1/30 10.10.10.2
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

(( prefix[srv]>=27 && prefix[cli]<=27 && prefix[mgmt]>=29 && prefix[br]>=28 && prefix[gre]<=30 )) || fail "Check lab subnet sizes"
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
    out=sample.txt
else
    # Public training credentials from the lab assignment.
    password='P@ssw0rd'
    key='P@ssw0rd'
    out=module1.txt
fi
tmp=$(mktemp ./.module1.XXXXXXXX)
trap 'rm -f -- "$tmp"' EXIT
{
printf '\n===== 01 | BR-RTR =====\n'
cat <<LABEND
configure terminal

