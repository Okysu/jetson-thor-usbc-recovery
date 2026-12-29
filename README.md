# Jetson AGX Thor: recover a missing D435i on J81

[中文](README.zh-CN.md) · [MIT](LICENSE) · [Test records](docs/results.md)

On one setup, a RealSense D435i was absent from USB after startup. With the cable left in place, switching the recovery port from `device` to `none`, waiting three seconds and selecting `host` restored 5 Gbps enumeration in **three separate boots**, including one full power cycle. No PD register writes were needed. The sample is too small to estimate reliability.

## Before running

Use the AGX Thor developer kit host with a dedicated, directly connected D435i (`8086:0b3a`) on J81 (`2-2`). Keep the robot stationary and stop capture. Use independent DC power and a local console or Ethernet. Disconnect other hosts and critical USB peripherals. Do not run during flashing, USB networking or active data collection. The tool cannot identify a missing peripheral or verify the power source before switching roles.

Requires Bash, GNU coreutils, util-linux, usbutils and i2c-tools. Review [recovery.sh](recovery.sh) before using sudo. Start with a read-only snapshot. Redact serial numbers before sharing logs.

~~~bash
git clone https://github.com/Okysu/jetson-thor-usbc-recovery.git
cd jetson-thor-usbc-recovery
sudo bash recovery.sh status
~~~

## First choice: one role cycle

~~~bash
sudo bash recovery.sh recover
~~~

To require a specific device, append `--serial NUMBER` using the numeric serial from a known-good connection. Without it, any matching D435i on this path qualifies.

The script checks the port before switching and again during the pause. It reads CYPD8225 status via I²C but writes only to the Linux role interface by default. It accepts the observed J81 readings `85 2f` or `85 30`, a single matching UDC in `default` or `not attached`, and a starting role of `device` or `host`. A device already present at reduced speed or with the wrong identity blocks cycling.

A directory at `/run/jetson-j81-role-attempt` reserves one attempt per boot, including failures. Choose the mode **before** starting. An opt-in retry after a role-only failure in the same boot is blocked. No service is installed.

## Experimental fallback: bench only

**Direct HPI writes can interrupt hardware.** First verify Port 2 maps to J81 by observing a manual reconnect with `sudo bash j81.sh monitor`. Leave J82 idle, remove USB disks, ensure local recovery access and exclude concurrent controller users. The following option authorizes a single PD cycle only if role recovery times out and no device was observed at the target. It never overrides a failed safety check.

~~~bash
sudo bash recovery.sh recover --allow-pd-cycle
~~~

The fallback checks P4071/P3834, both b0.15 firmware tags, an unclaimed I²C address, idle J82, USB storage and the original mask. It writes `0x03 → 0x01 → 0x03` at `0x002C`, checking for detached status and reported 0 V. Restoration is best effort. Advisory locks cannot exclude unrelated software. Power loss, I²C failure or SIGKILL can leave the port disabled. An unexpected mask is never overwritten. If interrupted, inspect the role and mask locally.

The original [j81.sh](j81.sh) bench tool remains available for existing links. Its explicit cycle command bypasses role recovery and the per-boot limit. Do not automate it.

## Results

`ALREADY_OK`, `RECOVERED` and `RECOVERED_PD` mean that SuperSpeed and UVC were stable for three seconds. Check image and IMU delivery separately. A nonzero exit means stop and inspect. An unsuccessful attempt may leave the role at `host` or `none`. No reboot or automatic retry follows.

Run `bash tests/recovery.sh` without sudo for simulations. The integrated fallback has yet to be verified on a real failed boot.
