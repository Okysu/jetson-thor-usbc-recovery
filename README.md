# Jetson AGX Thor T5000: Re-enumerating a RealSense D435i on J81 without unplugging it

[中文](README.zh-CN.md) · [MIT License](LICENSE) · **Experimental bench procedure**

On one Jetson AGX Thor developer kit, we cycled the J81 USB-C port through the CYPD8225 controller. The camera stayed plugged in. Linux logged a disconnect and began enumerating the same D435i at SuperSpeed 4.54 seconds later. **The camera was online at the start of this test. We have yet to verify recovery after a failed cold boot.**

## 1. Why we tried this

Our robots have enclosed camera cables. On some units, the camera occasionally disappears from `lsusb` after power-up. The [NVIDIA workaround for issue 5251623](https://docs.nvidia.com/jetson/archives/r39.2.2/ReleaseNotes/Jetson_Linux_Release_Notes_r39.2.2.pdf#page=7) calls for connecting the peripheral between the two role changes. With the camera already connected, our automated variation worked on some units but failed on others, even when the role read `host`.

~~~bash
# Earlier role-switch test only. This can disconnect USB gadget sessions.
sudo sh -ec '
role=/sys/class/usb_role/usb2-0-role-switch/role
echo none > "$role"
sleep 3
echo host > "$role"
sleep 5
cat "$role"
lsusb -t'
~~~

## 2. Hardware and scope

We used the J81 recovery port in host mode, a directly connected D435i (`8086:0b3a`), XUSB firmware `90.05`, and CYPD8225 firmware `b0.15` in both slots. The board used independent 12 V DC power through the four-pin Micro-Fit connector. J82 was idle. We did not record the exact BSP version for this run.

**Before any write**, stop capture, keep the robot stationary, disconnect critical peripherals and ensure independent power and local recovery access. Verify the carrier, I²C bus, address, firmware and port mapping. Never cycle a power input or force access to a driver-owned controller. This writes a shared mask and can interrupt devices. Keep other writers off the controller.

## 3. Verify the J81 mapping

A [community report on J82](https://forums.developer.nvidia.com/t/390314) led us to inspect the [Infineon HPI registers](https://infineon.github.io/hpi/html/group__group__hpis__enums.html). We used `i2ctransfer` from `i2c-tools`. These commands select a register and read its contents.

~~~bash
sudo i2ctransfer -y 2 w2@0x08 0x18 0x00 r16  # FW1, FW2
sudo i2ctransfer -y 2 w2@0x08 0x2c 0x00 r1   # enable mask
sudo i2ctransfer -y 2 w2@0x08 0x0c 0x10 r2   # Port 1
sudo i2ctransfer -y 2 w2@0x08 0x0c 0x20 r2   # Port 2
~~~

During this initial mapping check only, we manually reconnected J81 while sampling every half second. Stop the loop with Ctrl+C.

~~~bash
sudo bash -c '
while true; do
    date +%T
    printf "Port 1: "; i2ctransfer -y 2 w2@0x08 0x0c 0x10 r2
    printf "Port 2: "; i2ctransfer -y 2 w2@0x08 0x0c 0x20 r2
    printf "Enable: "; i2ctransfer -y 2 w2@0x08 0x2c 0x00 r1
    sleep 0.5
done'
~~~

~~~text
Time       Port 1      Port 2      Enable
10:05:49   0x00 0x00   0x00 0x00   0x03
10:05:50   0x00 0x00   0x85 0x30   0x03
~~~

Only Port 2 changed. The second byte, `0x30`, represents 48 × 100 mV = 4.8 V. We measured no connector voltages directly. The [Linux CCG driver](https://github.com/torvalds/linux/blob/master/drivers/usb/typec/ucsi/ucsi_ccg.c#L60-L62) defines bits 0 and 1 of `0x002C` for ports 1 and 2. On this board, clearing bit 1 targets J81. We inferred the J82 mapping by elimination.

## 4. Cycle J81 with the camera connected

In terminal 1, watch for a disconnect and a new device on the same USB path.

~~~bash
sudo dmesg -w | grep --line-buffered -iE 'usb|uvc'
~~~

In terminal 2, run the following only after verifying the mapping above. The key operation is `0x03 → 0x01 → 0x03`. This is a guarded revision of the bench script. We added firmware and disable-state checks after the test. The cleanup handler attempts to restore the original mask on exit. It cannot guarantee restoration after a power loss or I²C failure. Register readback alone does not confirm camera recovery.

~~~bash
sudo bash -s -- --cycle-verified-j81 <<'EOF'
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
EOF
~~~

## 5. Observed results

We left the cable in place throughout this test. The following table is transcribed from register readbacks. Kernel log excerpts follow.

~~~text
Time       Enable  J81         Port 1      VBUS (J81)
10:09:25   0x03    0x85 0x30   0x00 0x00   4.8 V
10:09:26   0x01    0x00 0x00   0x00 0x00   0 V
10:09:29   0x03    0x85 0x30   0x00 0x00   4.8 V
10:09:34   0x03    0x85 0x30   0x00 0x00   4.8 V

[ 4685.138616] usb 2-2: USB disconnect, device number 3
[ 4685.140397] tegra-xusb a80aa10000.usb: WARN Set TR Deq Ptr cmd failed due to incorrect slot or ep state.
[ 4685.146500] tegra-xusb a80aa10000.usb: WARN Set TR Deq Ptr cmd failed due to incorrect slot or ep state.
[ 4689.679138] usb 2-2: new SuperSpeed USB device number 4 using tegra-xusb
[ 4689.706235] usb 2-2: New USB device found, idVendor=8086, idProduct=0b3a, bcdDevice=50.f1
~~~

The 4.54 s interval includes the three-second pause. `lsusb -t` showed `uvcvideo` and `usbhid` at `5000M` on device 004. We did not time the first usable frame or verify IMU samples. We have yet to test repeated cycles, b0.16, J82 cycling or the effect on an active second port.

## 6. Questions for NVIDIA and other users

Does NVIDIA support this HPI operation on J81? Does it restart Type-C attachment detection? What command-completion check and minimum off time should we use? Are the two xHCI warnings expected? Is there a supported driver interface or firmware update for this use case?

If you reproduce the cold-boot failure, please share the carrier revision, BSP, PD firmware, power source, port, before/after readings and whether frames resumed. Please redact device serial numbers.
