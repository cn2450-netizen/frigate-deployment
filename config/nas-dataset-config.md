# NAS configuration (TrueNAS Scale)

The recordings/clips/exports storage backing `/mnt/frigate` lives on a separate **TrueNAS Scale
25.10.0** box, exported over NFS. Captured here because dataset and export settings genuinely
affect Frigate's write performance and reliability, not just "where the bytes live."

## Pool topology

`Share` pool: three 2-disk mirror vdevs striped together (`mirror-0`, `mirror-1`, `mirror-2` —
effectively RAID10). 32.1T raw, ~24% used at time of writing, 6% fragmentation, scrubs clean.

## Dataset: `Share/frigate`

| Property | Value | Source | Why it matters here |
|---|---|---|---|
| `recordsize` | `1M` | **local override** | Frigate writes large, mostly-sequential video segments — 1M avoids the fragmentation/metadata overhead the 128K default would cause for this workload. This was deliberately set, not left at default. |
| `compression` | `lz4` | inherited | Cheap CPU cost, meaningful space savings on video; standard recommended setting. |
| `sync` | `standard` | default | Not forced to `always` (would hurt write latency) or `disabled` (would risk data loss on power loss) — the safe middle default. |
| `atime` | `off` | inherited | Avoids an access-time metadata write on every single read — meaningful reduction in write load given how often Frigate/the UI reads back clips. |
| `dedup` | `off` | default | Correct call — dedup on a high-churn, mostly-unique video workload would only add overhead for no benefit. |
| `quota` / `refquota` | `none` | default | No cap currently set. |

## NFS export: `/mnt/Share/frigate`

```
"/mnt/Share/frigate"\
	<FRIGATE_HOST_IP>(sec=sys,rw,no_root_squash,no_subtree_check)
```

Two things worth calling out:

- **`no_root_squash` is explicitly set.** This closes the loop on the WORM-protection theory
  mentioned in the main README's Storage section — root-on-client really does have real root
  permissions on this export. The `Permission denied` seen during cleanup was, as documented
  there, an unrelated `su` password typo, not an NFS restriction. Confirmed here, not just
  inferred.
- **The export is locked to a single specific client IP, not a subnet.** This is exactly what
  broke when the Frigate host's DHCP-assigned IP changed after a reboot mid-project (`.55` →
  `.60`) — the export allowlist didn't move with it, and Frigate silently started writing into an
  empty local directory instead of the NAS with no error raised (see the main README's Storage
  section). **Fixed 2026-08-30**: the Frigate host's IP is now a DHCP reservation on the router,
  so it can no longer drift out from under this export on a future reboot. If the Frigate host is
  ever re-IP'd deliberately, remember to update this export's allowed client IP to match — it's
  a hardcoded single address, not a subnet or hostname, so nothing here does that automatically.
