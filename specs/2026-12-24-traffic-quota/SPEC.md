# Spec: Single-User Monthly Traffic Quota via Xray Built-in API

## Decisions
- **Scope**: All script-generated inbounds (`vless` Reality, `shadowsocks` 2022, `shadowsocks` AES-256-GCM, `hysteria` v2, and optional `socks` inbound) belong to a single logical user and share **one global monthly quota**.
- **Reset schedule**: One global `reset_day` (`1..31`; clamped to the last day of months with fewer days).
- **Sampling interval**: Default cron interval is **5 minutes** (`*/5 * * * *`).
- **Zero-interaction / Enter-for-default UX**: Every interactive prompt (node name and traffic quota setup) must accept an empty Enter press to select its default value, and non-TTY execution must silently apply defaults without blocking.
  - Existing node name prompt (`prepare_node_identity` in `nokey.sh`): already defaults to `current_hostname` on Enter or missing `/dev/tty`.
  - Quota prompts (if run interactively):
    - Monthly limit GB: default `0` (unlimited / quota enforcement disabled) on Enter or missing `/dev/tty`.
    - Monthly reset day (`1..31`): default `1` on Enter or missing `/dev/tty`.
    - Sampling interval: default `5` minutes (`*/5 * * * *`) on Enter or missing `/dev/tty`.
- **Counting mechanism**: Xray built-in `StatsService` (`statsInboundUplink` / `statsInboundDownlink`) rather than OS network interface counters. Because all managed inbounds belong to one user, inbound-level accounting works across every protocol without rewriting Shadowsocks 2022 / AES-256-GCM from single-password mode to multi-user `clients[]`.

## Architecture

### 1. Xray Configuration Additions (`/usr/local/etc/nokey/nokey.yaml`)
- Ensure every managed inbound has an explicit `tag` (e.g. add `nokey-reality` to `inbounds[0]` if missing; reuse `nokey-shadowsocks-ipv6`, `nokey-shadowsocks-aes-256-gcm`, `nokey-hysteria2`).
- Enable simplified local-only API mode (Xray v1.8.12+, bound strictly to `127.0.0.1`):
  ```yaml
  api:
    tag: api
    listen: "127.0.0.1:<port>" # random unused local port (default 10085)
    services:
      - StatsService
      - HandlerService
  stats: {}
  policy:
    system:
      statsInboundUplink: true
      statsInboundDownlink: true
  ```

### 2. Persistent State Ledger (`/usr/local/etc/nokey/quota.json`, mode `0600`)
Solves Xray's in-memory counter reset across restarts using **delta sampling (`-reset`) + atomic write (`mktemp` + `mv`) + `flock`**:

```json
{
  "version": 1,
  "enabled": true,
  "api_addr": "127.0.0.1:10085",
  "limit_bytes": 107374182400,
  "reset_day": 1,
  "period_id": "2026-12-01",
  "used_up": 0,
  "used_down": 0,
  "disabled": false,
  "managed_tags": [
    "nokey-reality",
    "nokey-shadowsocks-ipv6",
    "nokey-shadowsocks-aes-256-gcm",
    "nokey-hysteria2"
  ],
  "disabled_inbounds": []
}
```

- Every 5 minutes (`tick`), run:
  `xray api statsquery --server="$api_addr" -pattern="inbound>>>" -reset`
- Sum uplink/downlink deltas only for tags in `managed_tags` (ignoring `api`).
- Add deltas to `used_up` and `used_down` and commit atomically.
- **Restart resilience**: History is already persisted on disk. An unexpected crash or restart loses at most the unsampled traffic from the final <=5-minute window. Optionally invoke `tick` in `stop_pre` (OpenRC) / `ExecStop` (systemd) for near-zero loss on planned restarts.

### 3. Quota Enforcement (Disable & Restore)
When `used_up + used_down >= limit_bytes` and `disabled == false`:
1. Snapshot the target inbound JSON definitions from `nokey.yaml` into `disabled_inbounds` in `quota.json` (`0600`).
2. Hot-remove each managed inbound via `xray api rmi --server="$api_addr" <tag>` (keeps Xray process and API alive, zero impact on API reachability).
3. Persist `disabled: true` in `quota.json` and remove the managed inbounds from `nokey.yaml` atomically (without restarting Xray) so a subsequent restart cannot accidentally re-enable traffic.
   - Alternative consideration: stopping/disabling the `nokey` service is even simpler on single-user hosts; we will validate `rmi`/`adi` behavior across VLESS, SS2022, SS-AES, and Hysteria2 in the Phase 1 probe before locking enforcement.

### 4. Monthly Reset (Missed-Run Safe)
Do not check `day == reset_day` directly (a reboot or downtime on the reset day would miss the entire month). Instead compute `current_period_id` from the current date and `reset_day` (clamped to month-end):
- Whenever `period_id != current_period_id`:
  1. Reset `used_up = 0`, `used_down = 0`, and update `period_id = current_period_id`.
  2. If `disabled == true`, restore `disabled_inbounds` into `nokey.yaml` (validated with `xray -test` + atomic swap), hot-add them via `xray api adi` (or restart service as fallback), clear `disabled_inbounds`, and set `disabled = false`.

## Planned Entrypoint (`nokey-quota.sh`)
- Sourced-safe Bash entrypoint reusing `nokey-common.sh` (compatible with Debian/Ubuntu/RHEL systemd+cron and Alpine OpenRC+BusyBox `crond`).
- Subcommands: `enable`, `set`, `status`, `tick`, `reset`, `disable`, `help`.
- Logging: structured `log_info` / `log_event` entries to `log.nokey`; never log sensitive credentials from `disabled_inbounds`.

## Out of Scope
- Per-user separate quotas or multi-user Shadowsocks `clients[]` migration.
- OS-level interface/iptables/nftables byte counters.
- Manual `SCRIPT_VERSION` bumps (handled by git commit hook).

## Verification Plan
- **Phase 1 Probe (Real Xray)**: Verify `api.listen` + `statsInboundUplink/Downlink` + `statsquery -reset` + `rmi`/`adi` across VLESS Reality, Shadowsocks 2022, SS AES-256-GCM, and Hysteria2 on target Xray version.
- **Unit/Module Tests**: `bash -n`, `shellcheck -x`, plus new `tests/test_quota.sh` covering `period_id` calculation (including 28/29/30/31 month-end clamping & missed-day catch-up), delta accumulation across simulated restarts, threshold disable/restore transitions, and ledger locking/atomic writes.
- **Integration Test**: Opt-in real VPS test on Alpine OpenRC + Debian systemd confirming 5-minute cron registration, live traffic counting, restart persistence, auto-disable on quota hit, and reset recovery.
