# Jetson AGX Thor：恢复 J81 上未枚举的 D435i

[English](README.md) · [MIT](LICENSE) · [实测记录](docs/results.md)

同一套设备的 D435i 在三次独立启动后均未枚举，其中一次是 PDU 断电再上电。保持线缆连接，把 J81 从 `device` 切到 `none`，等待 3 秒再切到 `host`，三次都恢复到 5 Gbps。全程未写 PD 寄存器。样本不足以估算长期成功率。

## 使用前

仅用于 AGX Thor 开发套件宿主机，J81（`2-2`）专接一台 D435i（`8086:0b3a`）。保持机器人静止、停止采集，使用独立直流供电和本地终端或以太网。断开其他主机和关键 USB 外设。刷机、USB 网络通信或采集期间不要运行。切换前，软件无法核实缺失外设的身份或整机供电来源。

依赖 Bash、GNU coreutils、util-linux、usbutils 和 i2c-tools。使用 sudo 前请检查 [recovery.sh](recovery.sh)。先读取现场状态，分享日志前请隐去序列号。

~~~bash
git clone https://github.com/Okysu/jetson-thor-usbc-recovery.git
cd jetson-thor-usbc-recovery
sudo bash recovery.sh status
~~~

## 首选：仅切换一次数据角色

~~~bash
sudo bash recovery.sh recover
~~~

如需核对特定相机，追加 `--serial NUMBER`，将 NUMBER 换成正常连接时记录的数字序列号。省略时接受此路径上任意符合条件的 D435i。

脚本在切换前和等待期间检查端口。默认通过 I²C 读取 CYPD8225 状态，只对 Linux 角色接口执行控制写入。仅接受实测过的 J81 读数 `85 2f` 或 `85 30`、唯一匹配的 UDC 处于 `default` 或 `not attached`，且初始角色为 `device` 或 `host`。目标路径已有降速设备或身份不符时停止。

脚本在 `/run/jetson-j81-role-attempt` 创建目录，每次启动仅允许一次恢复尝试，失败也计入。请事先选择模式。同一启动周期中，默认模式失败后不能再次运行以追加 PD 操作。脚本不安装服务。

## 实验性备用方案：仅限台架

**直接写 HPI 可能中断设备。** 先通过 `sudo bash j81.sh monitor` 观察一次手动拔插，确认 Port 2 对应 J81。保持 J82 空闲，移除 USB 存储，确保能在现场恢复，避免其他进程同时控制该芯片。只有角色切换超时且目标路径始终未观察到设备时，下列选项才允许尝试一次 PD 重置。保护检查失败时不会强行操作。

~~~bash
sudo bash recovery.sh recover --allow-pd-cycle
~~~

备用路径检查 P4071/P3834、双 b0.15 固件、I²C 地址是否被驱动占用、J82 空闲状态、USB 存储及初始掩码。对 `0x002C` 执行 `0x03 → 0x01 → 0x03`，检查断开状态和 0 V 回读。脚本会尽力恢复，协作锁无法约束其他软件。断电、I²C 故障或 SIGKILL 可能导致端口未恢复。遇到未知掩码不会强行覆盖。中断后请在现场核实角色和掩码。

原有链接使用的 [j81.sh](j81.sh) 仍保留。它的显式重置命令绕过角色恢复和每次启动一次的限制，请勿用于自动化。

## 结果

`ALREADY_OK`、`RECOVERED` 和 `RECOVERED_PD` 表示 SuperSpeed 与 UVC 连续稳定 3 秒。请另行验证图像及 IMU 数据。非零退出时请停止并排查；失败时角色可能停在 `host` 或 `none`。脚本不会重启或自动重复恢复。

使用普通用户执行 `bash tests/recovery.sh` 运行模拟测试。组合备用流程尚未在实际启动故障中验证。
