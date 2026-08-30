# Frigate NVR Deployment

Configuration and setup notes for a home Frigate NVR: 8 cameras, object detection offloaded to a
Hailo-8L PCIe AI accelerator, and face/license-plate recognition offloaded to the Intel iGPU via
OpenVINO. This repo exists as a record of the working configuration and — just as importantly —
of everything that went wrong along the way and how it got fixed, so the next person (or future
me) doesn't have to rediscover it.

## Hardware / stack

- Debian 13 (trixie), Frigate via Docker Compose (`ghcr.io/blakeblackshear/frigate:stable`, running `0.17.2`)
- 8 cameras: 7× Reolink (H.264) + 1× Annke L91 DM
- Intel Alder Lake iGPU (UHD 770) — VAAPI decode for camera streams, OpenVINO for enrichments
- Hailo-8L PCIe accelerator — main object detector
- Recordings stored on a NAS over NFS

## Repository layout

```
config/
  docker-compose.yml       # Frigate container definition
  config.yml                # Frigate configuration
  .env.example              # Template for the real RTSP password
  fstab-nfs-mount.txt       # Host-level NFS mount backing /mnt/frigate (recordings/clips storage)
  nas-dataset-config.md     # TrueNAS Scale: ZFS dataset properties + NFS export config for the frigate share
scripts/
  01-install-hailo-driver.sh          # Build/install the Hailo-8L kernel driver + firmware
  02-fix-hailo-driver-version.sh      # Rebuild driver at the version that matches Frigate's bundled HailoRT lib
  03-enable-openvino-enrichments.sh   # Point face/LPR recognition at the iGPU via OpenVINO
  check-camera-detect-stability.sh    # One-shot: print each camera's detect-stream ffmpeg uptime
```

## Storage

Recordings, clips, and exports are **not stored on the Frigate host itself** — `/mnt/frigate`
(bind-mounted into the container as `/media/frigate` per `docker-compose.yml`) is an NFS mount
backed by a separate **TrueNAS Scale** NAS. The actual mount is host-level, defined in
`/etc/fstab` (see `config/fstab-nfs-mount.txt`) and must be up before `docker compose up` — the
compose file has no way to verify the mount succeeded, so a misconfigured or failed NFS mount
silently results in Frigate writing to an empty local directory instead, with no error raised.
Capacity at time of writing: 32.1T pool (three 2-disk mirror vdevs striped, ~RAID10), ~24% used.

Full ZFS dataset properties and the NFS export config are in
[`config/nas-dataset-config.md`](config/nas-dataset-config.md) — worth reading since a couple of
settings there directly affect performance/stability, most importantly: the NFS export is locked
to the Frigate host's specific IP rather than a subnet, which is exactly what broke the mount when
that IP changed after a reboot mid-project. **Fixed 2026-08-30** by reserving the Frigate host's
IP in DHCP so it can't drift out from under the export again — see that doc for the one thing that
still isn't automatic (updating the export's allowed IP if the host is ever deliberately re-IP'd).

**Note from the cleanup work:** when purging old recordings, deletes failed with `Permission
denied` even under `su -` on the first attempt, which briefly looked like a WORM/immutable-share
protection on the NAS side. Confirmed via the actual export config (see the linked doc) that this
wasn't it — `no_root_squash` is explicitly set, so root-on-client genuinely has root permissions
here. The real cause was simpler: the first `su -` had silently failed on a mistyped password, so
the delete commands were still running unprivileged the whole time. Confirm `whoami` actually
returns `root` before concluding it's an NFS-side restriction.

## Setup

1. Set up the NAS mount first: add `config/fstab-nfs-mount.txt`'s entry (with your real NAS IP) to
   `/etc/fstab` on the Frigate host, then `mount -a` and confirm `/mnt/frigate` is populated before
   going any further — see [Storage](#storage) above for why this order matters.
2. Copy `config/docker-compose.yml` and `config/config.yml` to `/opt/frigate/` and `/opt/frigate/config/` respectively.
3. Copy `config/.env.example` to `/opt/frigate/.env` and fill in your real camera RTSP password.
   `docker compose` reads `.env` automatically and injects `FRIGATE_RTSP_PASSWORD` into the
   container; Frigate then substitutes `{FRIGATE_RTSP_PASSWORD}` anywhere it appears in
   `config.yml` (this is Frigate's own built-in substitution syntax — single braces,
   `FRIGATE_`-prefixed var names only — not a placeholder you need to hand-edit per line).
4. Replace `<CAMERA_01_IP>` … `<CAMERA_09_IP>` in `config.yml` with each camera's real LAN IP.
5. `docker compose up -d` from `/opt/frigate/`.
6. If you have a Hailo-8L card, run `scripts/01-install-hailo-driver.sh` as root (see [the Hailo-8L section](#2-offloading-detection-to-the-hailo-8l) below for the branch/version pitfalls) — object detection defaults to CPU otherwise.
7. For GPU-accelerated face/LPR recognition, run `scripts/03-enable-openvino-enrichments.sh` as root.

None of the scripts are fully "push-button" — they reference paths (`/home/cn2450/hailort-drivers`, etc.) specific to how this box was set up. Treat them as documented steps to adapt, not a one-shot installer.

---

## The story: what we hit, and how it got fixed

### 1. Saved clips wouldn't play — infinite loading spinner

**Symptom:** clicking any saved clip in the Frigate UI just spun forever, no video, no error shown.

**Diagnosis path:** browser devtools showed no request for the actual video file at all on some
attempts, and unrelated WebSocket errors on the live-view widget threw us off for a while. The
real cause, found by `ffprobe`-ing the actual recording files directly (via a small Python script
reading MP4 box headers, since `ffprobe` wasn't installed on the host) was that **camera_05 (the
Annke) was recording in H.265**, while every other camera was on H.264. Browsers generally can't
decode HEVC — so the file existed and was valid, the player just silently couldn't render it. All
other cameras' clips played fine the whole time; the spinner was scoped to one camera and we
initially chased it too broadly.

**Fix:** switched camera_05's Main stream encode setting from H.265 to H.264 in the camera's own
web admin. Frigate's `record` role just does `-c copy` (no transcode), so once the camera itself
stopped sending HEVC, recordings became playable with zero Frigate-side config changes. The camera
needed a full reboot for the new encode setting to actually take effect on the RTSP stream — a
settings save alone wasn't enough; Frigate was still holding the old H.265 session open until the
stream was force-reconnected.

**Cleanup:** ~28,500 old H.265 recording files (4.4 GB) were purged. This took two tries — the
recordings live on an NFS share, and it turned out **even client-side root** couldn't delete them
at first, which briefly looked like a WORM/immutability protection on the NAS. It turned out to be
simpler: the first `su -` attempt had silently failed on a mistyped password, so the delete
commands were still running as the unprivileged user the whole time. Once actually root, deletion
worked normally.

### 2. Offloading detection to the Hailo-8L

Goal: move object detection off the CPU and onto the newly-installed Hailo-8L card.

**Wrong branch.** `hailo-ai/hailort-drivers`' `master` branch only supports Hailo-10/15 — Hailo-8L
needs the `hailo8` branch. Cloned the wrong one first; the module name alone (`hailo1x_pci` vs.
`hailo_pci`) was the tell.

**`depmod`/`modprobe`: command not found — twice.** This is a deliberately minimal Debian install;
neither binary was reachable via bare name during the kernel module build/load, even after
confirming they existed (as symlinks) at `/usr/sbin/`. Root's PATH under `su -` in this environment
just didn't include `/usr/sbin`. Fixed by calling both with their full path and exporting a
complete `PATH` at the top of every subsequent script.

**Driver/firmware version mismatch.** Built the driver at its latest tag (HailoRT 4.24.0) and hit:

```
[HailoRT] [error] Driver version (4.24.0) is different from library version (4.21.0)
```

Frigate's bundled `hailo_platform` Python library (baked into the `frigate:stable` image) was on
4.21.0. HailoRT enforces an exact driver/library version match — there's no forward/backward
compatibility. Rebuilt the driver from the `v4.21.0` tag and downloaded the matching `4.21.0`
firmware instead of chasing the latest. **Lesson: match the driver to what Frigate's image
actually bundles, not to the newest available release.**

**Result:** `frigate.detector:hailo` running stably at ~15ms inference, CPU detector process gone entirely.

### 3. Post-restart camera instability (partially explained, partially still open)

After the Hailo work required two Frigate container restarts in quick succession, most cameras'
`detect`-role ffmpeg streams (VAAPI decode+scale) started crash-looping —
`Failed to sync surface` / `hwdownload: Failed to download frame: -5`.

Watched this for a full 30-minute window, polling every 2 minutes:

- **6 of 8 cameras** (01, 02, 04, 06, 07, and mostly 09) settled down within a few minutes and
  stayed completely stable for the rest of the window. Consistent with a "mass reconnect storm" —
  16 concurrent streams (record + detect × 8 cameras) all renegotiating with go2rtc/VAAPI at once
  right after a restart.
- **camera_03 and camera_05 never settled** — still cycling or going fully missing 30 minutes in.
  camera_05 had shown this exact chronic pattern for hours *before* any of this work started, so
  it isn't new; camera_03 developing the identical signature the same day is the open question.

Ruled out along the way:
- **GPU compute contention** — sampled `gt_act_freq_mhz` repeatedly during active crash-looping;
  the iGPU read `0` (idle) every time. Not a raw-throughput problem.
- **`xe` vs `i915` driver conflict** — both kernel modules are loaded on this box, but
  `lspci -k` confirms `i915` is the one actually bound to the GPU. Not this.
- **Network path quality** — ping latency to camera_05 was the *best* of all 8 cameras; the worst
  latency (camera_06) belonged to a camera that was rock-solid throughout. No correlation.

**Still open:** what's actually different about camera_03/05's streams. camera_05 runs its detect
stream at 1280×720 vs. 640×480 for the others — worth checking whether camera_03 shares some
non-default setting too.

**Also still open, given restarts will only get more disruptive as camera count grows:** a design
to stagger camera startup — `detect: enabled: false` by default so recording starts instantly with
zero storm, then a companion script ramping detection on 1–2 cameras at a time via Frigate's
`PUT /config/set` API. Not yet built or verified against this Frigate version.

### 4. Face recognition / LPR: wrong "device" value crashed the whole enrichments process

Wanted face recognition and LPR running on the iGPU instead of CPU (`plate_recognition_speed` was
sitting around **1328ms** — clearly unaccelerated). Hailo can't help here — confirmed via Frigate's
docs that Hailo is *only* supported for the main object detector, not enrichments.

First attempt set `device: OpenVINO` in both `face_recognition` and `lpr` config blocks. This
**crashed the entire `embeddings_manager` process** on startup (so face recognition and LPR were
completely down, not just slow):

```
RuntimeError: ... Device with "OpenVINO" name is not registered in the OpenVINO Runtime
```

The bug: `"OpenVINO"` is the onnxruntime **execution provider** name, but Frigate's
`get_optimized_runner()` passes that same config value straight through to
`OpenVINOModelRunner`, which expects an actual **OpenVINO device name** — `CPU`, `GPU`, `AUTO`, or
`NPU`. Two different meanings of "device," same config key. Fixed by changing the value to
`device: GPU`.

Frigate's own routing logic auto-detects whether OpenVINO GPU/NPU acceleration is available at all
(`is_openvino_gpu_npu_available()`) independent of this config value — the `device` field only
controls *which* OpenVINO device to target once it's already decided to use OpenVINO. The fact
that the crash happened *inside* `OpenVINOModelRunner` at all was itself proof the hardware was
being detected correctly.

**Verified working:** after the fix, `frigate.embeddings_manager` started cleanly. A live test
(walking past two cameras) produced `face_recognition_speed: 15.87ms` — populated and fast, vs.
`0.0` (never even attempted) beforehand. LPR remains unverified in practice — no camera on this
property has close enough street/driveway coverage to reliably trigger it — but the crash-causing
misconfiguration is confirmed fixed.

---

## Planned / future work

- **Home Assistant integration:** trigger a door-unlock automation on a matched/named face
  recognition event. Needs: (1) actually enrolling faces in Frigate's face library — nothing is
  enrolled yet, so recognized faces currently come back unnamed; (2) standing up an MQTT broker
  and setting `mqtt.enabled: true` (currently `false`) as the bridge to Home Assistant.
- **Staggered camera startup**, described above, to avoid the reconnect storm — matters more as
  camera count grows toward 16/32.
- **Diagnose camera_03/camera_05** specifically, per the open item above.
