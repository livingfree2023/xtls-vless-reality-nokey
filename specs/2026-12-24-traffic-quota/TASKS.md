# Tasks: Single-User Monthly Traffic Quota

- [x] Research repo config structure (`nokey.sh` inbounds, `nokey-common.sh`, `nokey.service`, `nokey.rc`) and Xray built-in API capabilities
- [x] Confirm scope with user: single user across all generated inbounds, single global monthly `reset_day`, 5-minute default sampling interval, and Enter-for-default / non-TTY zero-interaction UX
- [x] Draft `SPEC.md` and `TASKS.md` under `specs/2026-12-24-traffic-quota/`
- [x] Audit existing `prepare_node_identity` node name prompt in `nokey.sh` (already defaults to `current_hostname` on Enter / non-TTY)
- [ ] Phase 1 Probe: verify `api.listen`, `statsInbound*`, `statsquery -reset`, and `rmi`/`adi` across VLESS Reality, SS2022, SS-AES-256-GCM, and Hysteria2 on real Xray binary
- [ ] Add `nokey-reality` tag (or ensure tagged inbounds) and optional `api`/`stats`/`policy` patch helper
- [ ] Implement `nokey-quota.sh` (`enable`, `set`, `status`, `tick`, `reset`, `disable`) reusing `nokey-common.sh`
- [ ] Wire optional graceful-stop `tick` hook in `nokey.service` and `nokey.rc`
- [ ] Add unit/module tests in `tests/test_quota.sh` (month-end clamping, missed-day reset, restart delta persistence, disable/restore flow)
- [ ] Run full verification suite (`bash -n`, `shellcheck -x`, existing tests + `test_quota.sh`)
- [ ] Update `AGENTS.md` context routing & user-facing docs when shipped

## Handover Notes
- Design is finalized in `specs/2026-12-24-traffic-quota/SPEC.md`.
- No production scripts have been modified yet.
- Waiting for user confirmation (e.g. `OK，开发并push`) before implementing Phase 1 probe and `nokey-quota.sh`.
