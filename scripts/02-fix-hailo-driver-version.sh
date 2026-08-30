#!/bin/bash
set -e
export PATH="/usr/local/sbin:/usr/local/bin:/usr/sbin:/usr/bin:/sbin:/bin:$PATH"

echo "=== 1/6: Unloading mismatched driver (4.24.0) ==="
/usr/sbin/modprobe -r hailo_pci

echo "=== 2/6: Building + installing HailoRT 4.21.0 driver (matches Frigate's bundled library) ==="
cd /home/cn2450/hailort-drivers-4210/linux/pcie
make all
make install DEPMOD=/usr/sbin/depmod
/usr/sbin/depmod -a

echo "=== 3/6: Replacing firmware with 4.21.0 build ==="
cp /home/cn2450/hailort-drivers-4210/hailo8_fw.4.21.0.bin /lib/firmware/hailo/hailo8_fw.bin

echo "=== 4/6: Reloading driver ==="
/usr/sbin/modprobe hailo_pci
sleep 2
if [ -e /dev/hailo0 ]; then
    echo "SUCCESS: /dev/hailo0 present"
    ls -la /dev/hailo0
else
    echo "FAILURE: /dev/hailo0 not found after modprobe"
    dmesg | tail -30
    exit 1
fi

echo "=== 5/6: Restarting frigate container ==="
cd /opt/frigate
docker compose restart frigate

echo "=== 6/6: Waiting 20s then showing detector process ==="
sleep 20
ps aux | grep frigate.detector | grep -v grep || echo "no frigate.detector process found yet"
