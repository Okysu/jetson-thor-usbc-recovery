# Jetson AGX Thor T5000 实测：无需拔线，让 J81 上的 RealSense D435i 重新枚举

[English](README.md) · [MIT 许可证](LICENSE) · **实验性台架测试**

我们在一台 Jetson AGX Thor 开发套件上通过 CYPD8225 控制器关闭并重新启用 J81。相机全程保持连接。Linux 记录到断开事件，4.54 秒后开始以 SuperSpeed 重新枚举同一台 D435i。**这次测试开始时相机已在线。冷启动枚举失败后能否恢复，仍待验证。**

## 1. 为什么做这个测试

机器人封装后很难接触相机线缆。部分设备上电后偶尔无法在 `lsusb` 中找到相机。[NVIDIA 对问题 5251623 的临时方案](https://docs.nvidia.com/jetson/archives/r39.2.2/ReleaseNotes/Jetson_Linux_Release_Notes_r39.2.2.pdf#page=7)要求在两次角色切换之间插入外设。我们在相机始终连接的情况下尝试了下面的自动化变体，部分机器有效，另一些机器即使显示 `host` 也无法恢复。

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

## 2. 硬件与适用范围

测试使用 Host 模式的 J81 刷机口，直连 D435i（`8086:0b3a`）。XUSB 固件为 `90.05`，CYPD8225 的 FW1 和 FW2 均为 `b0.15`。整机通过四针 Micro-Fit 接口独立供电（12 V DC），J82 空闲。这次测试未记录确切的 BSP 版本。

**写入前**请停止采集，保持机器人静止，断开关键外设，确保整机独立供电且能在现场恢复。核对载板、I²C 总线、地址、固件及端口映射。不要操作整机供电口，也不要强制访问已由驱动接管的控制器。写入的是共享掩码，可能中断设备，请避免其他程序同时写入。

## 3. 核实 J81 映射

我们参考了[社区的 J82 排查记录](https://forums.developer.nvidia.com/t/390314)和 [Infineon HPI 寄存器定义](https://infineon.github.io/hpi/html/group__group__hpis__enums.html)。下面使用 `i2c-tools` 中的 `i2ctransfer` 选择寄存器并读取内容。

~~~bash
sudo i2ctransfer -y 2 w2@0x08 0x18 0x00 r16  # FW1, FW2
sudo i2ctransfer -y 2 w2@0x08 0x2c 0x00 r1   # enable mask
sudo i2ctransfer -y 2 w2@0x08 0x0c 0x10 r2   # Port 1
sudo i2ctransfer -y 2 w2@0x08 0x0c 0x20 r2   # Port 2
~~~

仅在首次核实映射时，我们手动拔插 J81，每半秒采样一次。按 Ctrl+C 结束循环。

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

只有 Port 2 发生变化。第二字节 `0x30` 对应 48 × 100 mV = 4.8 V。电压来自控制器回读，未在接口处测量。[Linux CCG 驱动](https://github.com/torvalds/linux/blob/master/drivers/usb/typec/ucsi/ucsi_ccg.c#L60-L62)把 `0x002C` 的 bit 0 和 bit 1 分别定义为端口 1 和 2 的使能位。该板上清除 bit 1 对应关闭 J81，J82 的映射由排除法推断。

## 4. 保持相机连接，关闭并恢复 J81

终端 1 监控同一 USB 路径上的断开及重新枚举事件。

~~~bash
sudo dmesg -w | grep --line-buffered -iE 'usb|uvc'
~~~

终端 2 仅在确认上述映射后执行。核心操作为 `0x03 → 0x01 → 0x03`。下面是台架脚本的修订版，实测后增加了固件及关闭状态校验。退出时脚本会尝试恢复原掩码，但断电或 I²C 通信失败时无法保证恢复。还需检查相机，单靠寄存器回读无法确认恢复。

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

## 5. 实测结果

本轮测试全程未触碰线缆。下面是寄存器回读整理结果和内核日志节选。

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

4.54 秒包含主动等待的 3 秒。`lsusb -t` 显示设备 004 的 `uvcvideo` 和 `usbhid` 接口均为 `5000M`。我们尚未测量首帧时间或验证 IMU 数据，也未验证连续重置、b0.16 固件、单独操作 J82 或另一端口正在使用时的影响。

## 6. 想请 NVIDIA 和社区确认的问题

NVIDIA 是否支持通过 HPI 对 J81 执行该操作？它会重新触发 Type-C 连接检测吗？应如何确认命令完成，最短关闭时间是多少？两条 xHCI 警告是否符合预期？是否有官方驱动接口或固件更新支持这个场景？

如果你复现了冷启动故障，欢迎分享载板版本、BSP、PD 固件、供电方式、端口、操作前后读数，以及图像是否恢复。请隐去设备序列号。
