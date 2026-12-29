#!/usr/bin/env bash
# Bench test for the verified J81 wiring only. No writes by default.
set -euo pipefail

read_hpi() { i2ctransfer -y 2 w2@0x08 "$@"; }
mask() { read_hpi 0x2c 0x00 r1; }
status() {
    date +%T
    printf 'Enable: '; mask
    printf 'Port 1: '; read_hpi 0x0c 0x10 r2
    printf 'Port 2: '; read_hpi 0x0c 0x20 r2
}
restore() {
    i2ctransfer -y 2 w3@0x08 0x2c 0x00 0x03 || return 1
    sleep 1
    [[ $(mask) == 0x03 ]]
}
cleanup() {
    local rc=$?
    trap - EXIT
    trap '' HUP INT TERM
    if ! restore; then
        echo 'Could not verify restoration. Check port state manually.' >&2
        exit 2
    fi
    exit "$rc"
}
case "${1:-status}" in
    status) read_hpi 0x18 0x00 r16; status; exit 0 ;;
    monitor) while true; do status; sleep 0.5; done ;;
    --cycle-verified-j81) ;;
    *) echo "Usage: $0 [status|monitor|--cycle-verified-j81]" >&2; exit 2 ;;
esac
echo 'Bench test only. Confirm independent DC power, J81 mapping and idle peripherals.'
exec 9</sys/class/usb_role/usb2-0-role-switch/role
flock -n 9 || { echo 'J81 recovery already running'; exit 1; }
exec 8</dev/i2c-2
flock -n 8 || { echo 'I2C adapter locked'; exit 1; }
[[ ! -L /sys/bus/i2c/devices/2-0008/driver ]] || exit 1
[[ $(read_hpi 0x0c 0x10 r2) == '0x00 0x00' ]] || { echo 'J82 not idle'; exit 1; }
[[ $(read_hpi 0x18 0x00 r16) == '0x55 0x01 0x00 0x37 0x62 0x6e 0xb0 0x15 0x55 0x01 0x00 0x37 0x62 0x6e 0xb0 0x15' ]] ||
    { echo 'Unverified firmware. Aborting.' >&2; exit 1; }
status
[[ $(mask) == 0x03 ]] || { echo 'Expected 0x03. Aborting.' >&2; exit 1; }
trap cleanup EXIT
trap 'exit 130' INT TERM HUP
i2ctransfer -y 2 w3@0x08 0x2c 0x00 0x01
sleep 1
status
[[ $(mask) == 0x01 ]] || { echo 'Disable not confirmed.' >&2; exit 1; }
sleep 2
restore
trap - EXIT INT TERM HUP
sleep 5
status
lsusb -t
echo 'Check the kernel log, camera speed and frame delivery before resuming capture.'
