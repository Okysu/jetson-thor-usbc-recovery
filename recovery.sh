#!/usr/bin/env bash
# J81 data-role recovery. Experimental PD fallback requires explicit opt-in.
# Use recover only on independent DC power with J81 dedicated to an idle D435i.
# A missing USB device cannot be identified until after re-enumeration.
set -euo pipefail
export PATH=/usr/sbin:/usr/bin:/sbin:/bin LC_ALL=C
shopt -s nullglob
mode=status
expected=''
allow_pd=0
usage(){
    echo "Usage: sudo bash recovery.sh [status | recover [--serial NUMBER] [--allow-pd-cycle]]"
    echo "Use only with independent DC power and an idle, dedicated J81 D435i."
}
parse(){
    mode=${1:-status}
    case "$mode" in
        -h|--help) usage; exit 0 ;;
        status) (( $# <= 1 )) || fail 'status takes no options'; return 0 ;;
        recover) shift ;;
        *) usage >&2; exit 1 ;;
    esac
    while (($#)); do
        case $1 in
            --serial)
                [[ -z $expected && ${2:-} =~ ^[0-9]+$ ]] || fail 'Expected one numeric serial'
                expected=$2; shift 2 ;;
            --allow-pd-cycle) allow_pd=1; shift ;;
            *) fail "Unknown argument: $1" ;;
        esac
    done
}
usb=/sys/bus/usb/devices
cam=$usb/2-2
role=/sys/class/usb_role/usb2-0-role-switch/role
udc=/sys/class/udc
fail(){ echo "STOP: $*" >&2; exit 1; }
getrole(){ cat "$role"; }
putrole(){ printf '%s\n' "$1" >"$role"; }
pd(){
    if [[ -c /dev/i2c-2 && ! -L /sys/bus/i2c/devices/2-0008/driver ]] && command -v i2ctransfer >/dev/null; then
        printf 'J81 status/VBUS: '
        timeout 2s i2ctransfer -y 2 w2@0x08 0x0c 0x20 r2 || echo unavailable
    fi
}
snapshot(){
    echo "=== $1 $(date +%T) role=$(getrole) ==="
    pd
    if [[ -e $cam ]]; then
        grep -H . "$cam"/{idVendor,idProduct,serial,speed,devnum} || :
    else
        echo 'USB 2-2 absent'
    fi
    lsusb -t || :
    dmesg | grep -Ei 'usb (2-2|1-1|1-2):|over.current' | tail -12 || :
}
healthy(){
    local l
    [[ -r $cam/serial && -r $cam/speed && -r $cam/devnum ]] || return 1
    [[ $(<"$cam/idVendor") == 8086 && $(<"$cam/idProduct") == 0b3a &&
       ( -z $expected || $(<"$cam/serial") == "$expected" ) && $(<"$cam/speed") =~ ^(5000|10000|20000)$ ]] || return 1
    for l in "$usb"/2-2:*/driver; do
        [[ $(readlink -f "$l") == */uvcvideo ]] && return 0
    done
    return 1
}
stable(){
    local n=$1 i last='' num count=0
    for ((i=0;i<n;i++)); do
        if [[ -e $cam ]]; then saw_device=1; fi
        if healthy && num=$(cat "$cam/devnum") && [[ -n $num && $(getrole) == host ]]; then
            if [[ $last == "$num" ]]; then count=$((count+1)); else count=1; fi
            last=$num
            if ((count>=7)); then return 0; fi
        else
            count=0
        fi
        if ((i%2==0)); then echo "  +$((i/2))s: D435i stable samples $count/7"; fi
        sleep 0.5
    done
    return 1
}
readj81(){
    [[ ! -L /sys/bus/i2c/devices/2-0008/driver ]] || return 1
    timeout 2s i2ctransfer -y 2 w2@0x08 0x0c 0x20 r2
}
stamp=/run/jetson-j81-role-attempt
power_check(){
    local log f
    log=$(dmesg) || fail 'Cannot inspect kernel messages'
    if grep -Eiq '(usb|xhci|xusb|vbus).*(over[-_ ]?current|undervoltage|under-voltage)|(over[-_ ]?current|undervoltage|under-voltage).*(usb|xhci|xusb|vbus)' <<<"$log"; then
        fail 'Possible USB power fault in kernel log. Inspect locally.'
    fi
    for f in /sys/class/net/usb*/carrier; do
        [[ $(cat "$f" 2>/dev/null || :) != 1 ]] || fail 'Active USB network'
    done
}
guard(){
    local p s
    power_check
    # Refuse if anything is already enumerated on the target or possible USB2 companion.
    for p in "$cam" "$usb/1-1" "$usb/1-2"; do
        [[ ! -e $p && ! -L $p ]] || fail "Occupied $p; no cycle"
    done
    for p in "$usb"/*/serial; do
        s=$(cat "$p") || fail "Cannot read $p"
        [[ -z $expected || $s != "$expected" ]] || fail "Camera already present at $p"
    done
    case "$(readj81)" in
        '0x85 0x30'|'0x85 0x2f') ;;
        *) fail 'Unverified J81 status; no cycle' ;;
    esac
    local states=("$udc"/*/state)
    (( ${#states[@]} == 1 )) || fail 'Expected a single UDC'
    p=${states[0]}
    [[ $p == "$udc/a808670000.usb/state" ]] || fail "Unexpected UDC: $p"
    s=$(cat "$p")
    echo "UDC $p: $s"
    [[ $s == default || $s == 'not attached' ]] || fail "USB gadget state: $s; no cycle"
    [[ $(getrole) == "${1:-$original}" ]] || fail 'Role changed during test'
}
restore(){
    local rc=$?
    trap - EXIT
    trap '' HUP INT TERM
    if [[ -e $cam || -e $usb/1-1 || -e $usb/1-2 ]]; then
        echo 'Device appeared; no rollback. Check role manually.' >&2
        exit "$rc"
    fi
    if [[ $original == host ]]; then
        echo 'Interrupted host cycle. Inspect role locally before re-enabling.' >&2
        exit "$rc"
    fi
    if [[ $(getrole) != none ]]; then
        echo 'Role no longer none; no additional role change.' >&2
        exit "$rc"
    fi
    if ! putrole "$original" || [[ $(getrole) != "$original" ]]; then
        echo 'WARNING: original role not confirmed; inspect locally' >&2
        exit 2
    fi
    echo "Restored original role: $original"
    exit "$rc"
}
hpi(){
    [[ ! -L /sys/bus/i2c/devices/2-0008/driver ]] || return 1
    timeout 3s i2ctransfer -y 2 "$@"
}
mask(){ hpi w2@0x08 0x2c 0x00 r1; }
other(){ hpi w2@0x08 0x0c 0x10 r2; }
firmware(){ hpi w2@0x08 0x18 0x00 r16; }
setmask(){
    [[ $1 == 0x01 || $1 == 0x03 ]] || return 1
    hpi w3@0x08 0x2c 0x00 "$1"
}
pd_guard(){
    local fw8='0x55 0x01 0x00 0x37 0x62 0x6e 0xb0 0x15'
    [[ $(firmware) == "$fw8 $fw8" ]] || fail 'PD fallback requires b0.15 in both slots'
    [[ $(other) == '0x00 0x00' ]] || fail 'J82 is not idle'
    storage_guard
    guard host
    [[ $(mask) == 0x03 ]] || fail 'Expected both ports enabled'
}
storage_guard(){
    local disk path
    for disk in /sys/block/*; do
        path=$(readlink -f "$disk") || fail 'Cannot check storage'
        [[ $path != */usb[0-9]*/* ]] || fail 'USB storage detected'
    done
}
restore_mask(){
    local current
    current=$(mask) || return 1
    case $current in
        0x03) return 0 ;;
        0x01) setmask 0x03 || return 1 ;;
        *) return 1 ;;
    esac
    sleep 1
    [[ $(mask) == 0x03 ]]
}
pd_cleanup(){
    local rc=$?
    trap - EXIT
    trap '' HUP INT TERM
    if ! restore_mask; then
        echo 'ALERT: PD mask restoration unconfirmed. Inspect locally.' >&2
        exit 2
    fi
    echo 'PD enable mask verified at 0x03'
    exit "$rc"
}
pd_cycle(){
    trap pd_cleanup EXIT
    trap 'exit 130' INT TERM HUP
    setmask 0x01
    sleep 1
    [[ $(mask) == 0x01 && $(readj81) == '0x00 0x00' && $(other) == '0x00 0x00' ]] ||
        fail 'PD detach not confirmed'
    sleep 2
    trap '' HUP INT TERM
    restore_mask || fail 'Could not confirm mask, checking again on exit'
    trap - EXIT HUP INT TERM
}
fallback(){
    local compat
    compat=$(tr '\000' '\n' </proc/device-tree/compatible)
    [[ $compat == *p4071* && $compat == *p3834* ]] || fail 'Unverified carrier or module'
    exec 8</dev/i2c-2
    flock -n 8 || fail 'I2C adapter locked'
    pd_attempt
}
pd_attempt(){
    echo 'Experimental PD fallback: checking firmware, storage and both ports'
    pd_guard
    sleep 1
    pd_guard
    pd_cycle
}
probe(){
    saw_device=0
    snapshot BEFORE
    [[ $mode == status ]] && return 0
    original=$(getrole)
    [[ $original == host || $original == device || $original == none ]] || fail 'Unknown role'
    echo 'Waiting for normal enumeration first...'
    if stable 10; then echo 'ALREADY_OK: stable SuperSpeed + UVC; no role write'; return 0; fi
    echo 'Checking J81 twice...'
    [[ $original == device || $original == host ]] || fail 'Unexpected initial role'
    (( saw_device == 0 )) || fail 'Device appeared but did not stabilize'
    [[ ! -e $stamp ]] || fail 'One attempt already reserved this boot'
    guard
    sleep 1
    guard
    (umask 077; mkdir "$stamp") || fail 'Cannot reserve one attempt per boot'
    trap restore EXIT
    trap 'exit 130' HUP INT TERM
    putrole none
    for n in 3 2 1; do echo "role=none; host in ${n}s"; sleep 1; done
    [[ $(getrole) == none ]] || fail 'none not confirmed'
    echo 'role=none'
    guard none
    putrole host
    echo 'Host requested; checking enumeration immediately...'
    [[ $(getrole) == host ]] || fail 'host not confirmed'
    trap - EXIT HUP INT TERM
    if stable 40; then
        trap - EXIT HUP INT TERM
        snapshot AFTER
        echo 'RECOVERED: matching D435i, SuperSpeed + UVC stable for 3 s. Check actual frames separately.'
    else
        snapshot ROLE_FAILED
        (( allow_pd )) || fail 'No stable camera. No PD writes allowed.'
        (( saw_device == 0 )) || fail 'Device seen during enumeration. No PD cycle.'
        fallback
        if stable 40; then
            snapshot AFTER_PD
            echo 'RECOVERED_PD: stable SuperSpeed + UVC. Check frames separately.'
        else
            snapshot FAILED
            fail 'Camera not stable after PD cycle. No retries.'
        fi
    fi
}
main(){
    [[ $EUID == 0 && ! -e /.dockerenv && ! -e /run/.containerenv ]] || fail 'Use sudo bash on host'
    [[ -r $role && -d $usb && -e $usb/usb2 ]] || fail 'USB sysfs unavailable'
    echo "mode=$mode serial=${expected:-any} pd_opt_in=$allow_pd"
    model=$(tr -d '\000' </proc/device-tree/model)
    echo "$model"
    [[ $model == 'NVIDIA Jetson AGX Thor Developer Kit' ]] || fail 'Unverified board'
    exec 9<"$role"
    flock -n 9 || fail 'Role lock unavailable; another test may be active'
    probe
}
parse "$@"
main "$@"
