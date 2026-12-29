#!/usr/bin/env bash
# No root, hardware or real sleeps. Run from repository root.
set -eu
tmp=$(mktemp -d)
trap 'rm -rf -- "$tmp"' EXIT
sed '/^parse "\$@"$/,$d' recovery.sh > "$tmp/functions"
for t in status invalid healthy wrong slow default host timeout initially_none retry gadget fault pd blocked storage firmware busy detach signal unexpected failed; do
    mkdir "$tmp/$t"
    rc=0
    (
        set -eu
        cd "$tmp/$t"
        source ../functions
        PATH=/usr/bin:/bin
        usb=$PWD/usb; cam=$usb/2-2; role=$PWD/role; stamp=$PWD/once
        udc=$PWD/udc; state=$udc/a808670000.usb/state
        mkdir -p "$usb" "$udc/a808670000.usb"
        echo device >role; echo default >"$state"
        echo 0x03 >bits
        sleep(){ :; }
        snapshot(){ :; }
        power_check(){ [[ $t != fault ]] || fail fault; }
        storage_guard(){ [[ $t != storage ]] || fail storage; }
        fallback(){ pd_attempt; }
        mask(){ cat bits; }
        firmware(){
            [[ $t != firmware ]] || return 1
            local f='0x55 0x01 0x00 0x37 0x62 0x6e 0xb0 0x15'
            echo "$f $f"
        }
        other(){ if [[ $t == busy ]]; then echo active; else echo '0x00 0x00'; fi; }
        readj81(){
            if [[ $t == blocked ]]; then return 1; fi
            if [[ $(<bits) == 0x01 && $t != detach ]]; then echo '0x00 0x00'; else echo '0x85 0x30'; fi
        }
        readlink(){ echo /drivers/uvcvideo; }
        camera(){
            mkdir -p "$cam" "$usb/2-2:1.1"
            touch "$usb/2-2:1.1/driver"
            echo 8086 > "$cam/idVendor"; echo 0b3a > "$cam/idProduct"
            echo 123 > "$cam/serial"; echo 5000 > "$cam/speed"; echo 4 > "$cam/devnum"
        }
        putrole(){
            echo "$1" >role
            printf '%s ' "$1" >>writes
            if [[ $1 == host && ( $t == default || $t == host ) ]]; then camera; fi
        }
        setmask(){
            printf '%s ' "$1" >>writes
            if [[ $t == failed && $1 == 0x03 ]]; then return 1; fi
            echo "$1" >bits
            if [[ $1 == 0x01 && $t == signal ]]; then kill -TERM "$BASHPID"; fi
            if [[ $t == unexpected ]]; then echo 0x02 >bits; fi
            if [[ $t == pd && $1 == 0x03 ]]; then camera; fi
        }
        case $t in
            status) parse status ;;
            invalid) parse recover --unknown ;;
            default|timeout) parse recover ;;
            *) parse recover --serial 123 --allow-pd-cycle ;;
        esac
        case $t in
            healthy|wrong|slow) camera; echo host > role
                if [[ $t == wrong ]]; then echo 999 > "$cam/serial"; fi
                if [[ $t == slow ]]; then echo 480 > "$cam/speed"; fi ;;
            host) echo host >role ;;
            initially_none) echo none >role ;;
            retry) mkdir once ;;
            gadget) echo configured >"$state" ;;
        esac
        probe
    ) >"$tmp/$t/log" 2>&1 &
    wait "$!" || rc=$?
    writes=''
    if [[ -f $tmp/$t/writes ]]; then writes=$(cat "$tmp/$t/writes"); fi
    case $t in
        status|healthy) want='0:' ;;
        default|host) want='0:none host ' ;;
        pd) want='0:none host 0x01 0x03 ' ;;
        signal) want='130:none host 0x01 0x03 ' ;;
        detach) want='1:none host 0x01 0x03 ' ;;
        unexpected) want='2:none host 0x01 ' ;;
        failed) want='2:none host 0x01 0x03 0x03 ' ;;
        timeout|storage|firmware|busy) want='1:none host ' ;;
        *) want='1:' ;;
    esac
    if [[ "$rc:$writes" != "$want" ]]; then
        cat "$tmp/$t/log"
        echo "FAIL $t: [$rc:$writes] expected [$want]"
        exit 1
    fi
    echo "PASS $t"
done
