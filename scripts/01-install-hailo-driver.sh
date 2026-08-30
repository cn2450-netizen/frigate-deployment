#!/bin/bash
set -e
export PATH="/usr/local/sbin:/usr/local/bin:/usr/sbin:/usr/bin:/sbin:/bin:$PATH"

echo "=== 1/8: Installing build deps ==="
apt-get update
apt-get install -y "linux-headers-$(uname -r)" build-essential dkms

echo "=== 2/8: Building + installing Hailo PCIe kernel driver ==="
cd /home/cn2450/hailort-drivers/linux/pcie
make all
make install DEPMOD=/usr/sbin/depmod
/usr/sbin/depmod -a

echo "=== 3/8: Installing udev rule ==="
cp 51-hailo-udev.rules /etc/udev/rules.d/
udevadm control --reload-rules
udevadm trigger

echo "=== 4/8: Installing firmware ==="
mkdir -p /lib/firmware/hailo
cp /home/cn2450/hailort-drivers/hailo8_fw.4.24.0.bin /lib/firmware/hailo/hailo8_fw.bin

echo "=== 5/8: Loading driver ==="
/usr/sbin/modprobe -r hailo_pci 2>/dev/null || true
/usr/sbin/modprobe hailo_pci
echo "hailo_pci" > /etc/modules-load.d/hailo.conf

sleep 2
if [ -e /dev/hailo0 ]; then
    echo "SUCCESS: /dev/hailo0 present"
    ls -la /dev/hailo0
else
    echo "FAILURE: /dev/hailo0 not found after modprobe - stopping before touching frigate config"
    dmesg | tail -30
    exit 1
fi

echo "=== 6/8: Backing up and updating docker-compose.yml ==="
cp /opt/frigate/docker-compose.yml /opt/frigate/docker-compose.yml.bak
python3 - << 'PYEOF'
path = "/opt/frigate/docker-compose.yml"
with open(path) as f:
    content = f.read()

old = "      - /dev/dri/renderD128:/dev/dri/renderD128 # Passes the Intel iGPU to the container\n"
new = old + "      - /dev/hailo0:/dev/hailo0 # Passes the Hailo-8L AI accelerator to the container\n"

if "/dev/hailo0" in content:
    print("docker-compose.yml already has /dev/hailo0, skipping")
elif old in content:
    content = content.replace(old, new)
    with open(path, "w") as f:
        f.write(content)
    print("docker-compose.yml updated")
else:
    raise SystemExit("ERROR: expected devices line not found in docker-compose.yml, aborting")
PYEOF

echo "=== 7/8: Backing up and updating config.yml ==="
cp /opt/frigate/config/config.yml /opt/frigate/config/config.yml.bak
python3 - << 'PYEOF'
path = "/opt/frigate/config/config.yml"
with open(path) as f:
    content = f.read()

old = """detectors:
  cpu:
    type: cpu"""

new = """detectors:
  hailo:
    type: hailo8l
    device: PCIe

model:
  width: 320
  height: 320
  input_tensor: nhwc
  input_pixel_format: rgb
  input_dtype: int
  model_type: yolo-generic
  labelmap_path: /labelmap/coco-80.txt"""

if "type: hailo8l" in content:
    print("config.yml already configured for hailo8l, skipping")
elif old in content:
    content = content.replace(old, new)
    with open(path, "w") as f:
        f.write(content)
    print("config.yml updated")
else:
    raise SystemExit("ERROR: expected detectors block not found in config.yml, aborting")
PYEOF

echo "=== 8/8: Recreating frigate container ==="
cd /opt/frigate
docker compose up -d --force-recreate

echo "=== Done. Waiting 15s then showing detector process ==="
sleep 15
ps aux | grep frigate.detector | grep -v grep
