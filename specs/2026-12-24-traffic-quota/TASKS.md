# Tasks: Single-User Monthly Traffic Quota

- [x] Research repo config structure (`nokey.sh` inbounds, `nokey-common.sh`, `nokey.service`, `nokey.rc`) and Xray built-in API capabilities
- [x] Confirm scope with user: single user across all generated inbounds, single global monthly `reset_day`, 5-minute default sampling interval, and Enter-for-default / non-TTY zero-interaction UX
- [x] Draft `SPEC.md` and `TASKS.md` under `specs/2026-12-24-traffic-quota/`
- [x] Audit existing `prepare_node_identity` node name prompt in `nokey.sh` (already defaults to `current_hostname` on Enter / non-TTY)
- [ ] Phase 1 Probe (VPS): verify `api.listen`, `statsInbound*`, `statsquery -reset`, and `rmi`/`adi` across VLESS Reality, SS2022, SS-AES-256-GCM, and Hysteria2 on real Xray binary
- [x] Add `REALITY_TAG="nokey-reality"` in `nokey-common.sh` and tag `inbounds[0]` in `nokey.sh`
- [x] Fix `GITHUB_CMD` default under `set -u` in `nokey-common.sh`
- [x] Implement `nokey-quota.sh` (`enable`, `set`, `status`, `tick`, `reset`, `disable`) reusing `nokey-common.sh`
- [ ] Wire optional graceful-stop `tick` hook in `nokey.service` and `nokey.rc` (follow-up after VPS probe)
- [x] Add unit/module tests in `tests/test_quota.sh` (month-end clamping, missed-day reset, restart delta persistence, disable/restore flow, idempotent config patch)
- [x] Run syntax & test suite (`bash -n`, `test_nokey.sh`, `test_features.sh`, `test_default_route.sh`, `test_locale.sh`, `test_quota.sh`; `shellcheck` not installed on local macOS host)
- [x] Update `AGENTS.md` context routing

## Handover Notes
- Core implementation (`nokey-quota.sh`, `REALITY_TAG` in `nokey-common.sh`/`nokey.sh`, and `tests/test_quota.sh`) is complete and pushed to `main`.
- Next verification step: run `nokey-quota.sh enable` on a real Linux/Alpine VPS with Xray to verify live `api.listen`, `statsquery -reset`, and `rmi`/`adi` behavior across all four inbound protocols, and optionally add `stop_pre` / `ExecStop` tick hook.
