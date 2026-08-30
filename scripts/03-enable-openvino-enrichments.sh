#!/bin/bash
set -e
export PATH="/usr/local/sbin:/usr/local/bin:/usr/sbin:/usr/bin:/sbin:/bin:$PATH"

echo "=== Backing up config.yml ==="
cp /opt/frigate/config/config.yml /opt/frigate/config/config.yml.bak2

echo "=== Fixing device value: OpenVINO -> GPU (OpenVINO is the provider, GPU is the actual device name) ==="
python3 - << 'PYEOF'
path = "/opt/frigate/config/config.yml"
with open(path) as f:
    content = f.read()

if "device: OpenVINO" in content:
    content = content.replace("device: OpenVINO", "device: GPU")
    with open(path, "w") as f:
        f.write(content)
    print("config.yml fixed: device: OpenVINO -> device: GPU")
elif "device: GPU" in content:
    print("config.yml already has device: GPU set, skipping")
else:
    raise SystemExit("ERROR: expected 'device: OpenVINO' not found - config may be in an unexpected state")
PYEOF

echo "=== Restarting frigate container ==="
cd /opt/frigate
docker compose restart frigate

echo "=== Waiting 20s then checking embeddings stats ==="
sleep 20
curl -s 'http://127.0.0.1:5000/api/stats' | python3 -c "import json,sys; d=json.load(sys.stdin); print(d['embeddings'])"
