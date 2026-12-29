# J81 test records / J81 实测记录

## Role recovery / 数据角色恢复

One AGX Thor developer kit, one directly connected RealSense D435i, independent DC power. Three distinct Linux boot IDs. The camera was absent at USB path `2-2`, the data role was `device`, and the UDC reported `default`. The camera stayed connected. The procedure follows [NVIDIA issue 5251623](https://docs.nvidia.com/jetson/archives/r39.2/ReleaseNotes/Jetson_Linux_Release_Notes_r39.2.pdf#page=8) with a change: we left the cable in place and held `none` for three seconds before selecting `host`.

同一台开发套件和 D435i，独立直流供电。三次启动的 Linux Boot ID 不同，初始角色均为 device，UDC 为 default，路径 2-2 缺失。我们参考 NVIDIA 的方案，保持线缆连接，在 none 状态等待三秒再切换到 host。

| Run / 测试 | J81 bytes before → after / 回读 | Elapsed / 脚本耗时 | Result / 结果 |
| --- | --- | --- | --- |
| 1 | 85 2f → 85 30 | 14 s | 5000 Mbps + UVC |
| 2, reboot / 软重启 | 85 30 → 85 2f | 14 s | 5000 Mbps + UVC |
| 3, PDU power cycle / 断电重启 | 85 2f → 85 2f | 13 s | 5000 Mbps + UVC |

Elapsed times include preflight and three seconds of stability sampling. These were manual invocations after boot. No control writes to the PD controller were needed. No measurement of first frame, IMU data, automated early-boot timing or long-term success rate. Switching directly from device to host had previously failed in one test. These observations do not isolate the root cause.

耗时包括前置检查和三秒稳定性采样。脚本在启动后手动执行，未向 PD 控制器写入控制值。此前有一次直接从 device 切到 host 未能恢复。尚未测量首帧、IMU、早期开机自启时序或长期成功率，根因未确定。

## Separate PD bench test / 独立的 PD 台架测试

**The camera started online.** On b0.15 with J82 empty, changing the controller mask at `0x002C` from `03` to `01` and back to `03` produced J81 readings of `85 30 → 00 00 → 85 30`. The voltage reports were 4.8 V → 0 V → 4.8 V. No oscilloscope measurement. The kernel logged two xHCI warnings:

**测试前相机已在线。** J82 空闲，固件 b0.15。寄存器报告的电压变化未经示波器验证。内核记录了两条 xHCI 警告。

~~~text
[ 4685.138616] usb 2-2: USB disconnect, device number 3
[ 4685.140397] tegra-xusb a80aa10000.usb: WARN Set TR Deq Ptr cmd failed due to incorrect slot or ep state.
[ 4685.146500] tegra-xusb a80aa10000.usb: WARN Set TR Deq Ptr cmd failed due to incorrect slot or ep state.
[ 4689.679138] usb 2-2: new SuperSpeed USB device number 4 using tegra-xusb
~~~

Re-enumeration began after 4.54 s, including the intentional pause. See the [original bench notes](https://github.com/Okysu/jetson-thor-usbc-recovery/blob/53d186d/README.md), [community measurements](https://forums.developer.nvidia.com/t/390314) and [Linux register definitions](https://github.com/torvalds/linux/blob/master/drivers/usb/typec/ucsi/ucsi_ccg.c#L60-L62). The script checks readbacks and does not implement the kernel driver's full HPI response protocol.

重新枚举在约 4.54 秒后开始，包含主动等待时间。脚本检查寄存器回读，未实现内核驱动的完整 HPI 命令响应协议。

**Open test / 待验证** — Role recovery fails, followed by successful PD recovery in the same boot. This sequence and the initial-host path in the integrated script have only been simulated. / 同一启动周期中角色切换失败后由 PD 成功恢复，以及整合脚本初始角色为 host 的分支，目前仅做了模拟验证。
