
    
  
#!/usr/bin/env bash
# ALT Linux + EcoRouter lab. Bash 4.3+. Run with bash generate-count.sh.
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

# The count includes all end devices, including the main server or client.
# Reserve one more host for the router and two for network and broadcast.
mode=${1:-}
case "$mode" in
    ""|--edit|--sample|--defaults) ;;
    *) fail "Usage: bash generate-count.sh [--edit|--defaults|--sample]" ;;
esac
ask_count() {
    local name=$1 label=$2 default=$3 minimum=$4 limit=$5
    local gw=$6 input devices size=4 bits=30 peer='' base
    while true; do
        read -r -p "$label devices [$default]: " input || fail "Missing count for $name"
        devices=${input:-$default}
        if [[ $devices =~ ^(0|[1-9][0-9]{0,3})$ ]] && (( devices >= minimum && devices <= 1021 )); then
            break
        fi
        echo "Enter a whole number from $minimum to 1021." >&2
    done
    while (( size < devices+3 )); do
        size=$((size*2))
        bits=$((bits-1))
    done
    if [[ $name == cli ]] && (( bits > 27 )); then
        bits=27
        size=32
    fi
    if (( limit && size > limit )); then
        echo "WARNING: $label needs $size total addresses. Original assignment limit: $limit." >&2
    fi
    if [[ $mode == --edit ]]; then
        read -r -p "$label gateway IP, no prefix [$gw]: " input || fail "Missing IP"
        gw=${input:-$gw}
    fi
    base=$(as_number "$gw")
    (( base % size == 1 )) || fail "$name: use the first usable address as gateway, e.g. $(as_ip $((base/size*size+1)))"
    if [[ $name != mgmt ]]; then
        peer=$(as_ip $((base+1)))
        if [[ $mode == --edit ]]; then
            read -r -p "$label host IP [$peer]: " input || fail "Missing IP"
            peer=${input:-$peer}
        fi
    fi
    segment "$name" "$gw/$bits" "$peer"
    printf '  %s  mask %s  gateway %s  capacity %d  spare %d\n' "${network[$name]}" "$(as_ip $((4294967296-size)))" "$gw" "$((size-3))" "$((size-3-devices))"
}
if [[ $mode == --defaults || $mode == --sample ]]; then
    segment srv 192.168.100.1/27 192.168.100.2
    segment cli 192.168.200.1/24 192.168.200.2
    segment mgmt 192.168.99.1/29
    segment br 192.168.0.1/28 192.168.0.2
else
    echo "Count end devices only. The gateway is added automatically."
    echo "Press Enter to use the number in brackets. VLAN 200 keeps at least /27 capacity."
    ask_count srv 'HQ-SRV VLAN 100' 29 1 32 192.168.100.1
    ask_count cli 'HQ-CLI VLAN 200' 16 1 0 192.168.200.1
    ask_count mgmt 'Management VLAN 999' 5 0 8 192.168.99.1
    ask_count br 'BR-SRV LAN' 13 1 16 192.168.0.1
fi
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

