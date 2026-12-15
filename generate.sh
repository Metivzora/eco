
    
  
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
defaults=0
sample=0
clients=0
while [[ ${1:-} == --* ]]; do
    case "$1" in
        --edit) edit=1 ;;
        --defaults) defaults=1 ;;
        --sample) sample=1 ;;
        --clients) clients=1 ;;
        *) fail "Usage: bash generate.sh [--edit] [--clients] [32 16 8 [16]]" ;;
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

