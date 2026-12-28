# Spec: VLESS-Only Default with Optional SS and Hysteria2 Prompts / Flags

## Background & Goal

Previously, fresh `nokey.sh` installs always generated VLESS REALITY together with Shadowsocks (`2022-blake3-aes-128-gcm` and `aes-256-gcm`) and Xray built-in Hysteria2 inbounds.

This change makes fresh installs deploy **VLESS REALITY only by default**, then interactively ask after VLESS is installed whether to add Shadowsocks and Hysteria2 (both defaulting to `N`), while supporting `--ss` and `--hy2` CLI flags to select them non-interactively without prompting.

## Functional Contract

1. **CLI Flags (`parse_args`, `show_help`, `dry_run_preview`)**:
   - `--vless`: Enable VLESS REALITY inbound.
   - `--ss`: Enable Shadowsocks inbounds (`2022-blake3-aes-128-gcm` + `aes-256-gcm`).
   - `--hy2`: Enable Xray built-in Hysteria2 inbound.
   - Protocol switch semantics:
     - When **none** of `--vless`, `--ss`, `--hy2` is passed: default installs VLESS REALITY (`vless_enabled=1`), then prompts interactively after VLESS starts for SS and Hysteria2 (both default `N`).
     - When **any** of `--vless`, `--ss`, `--hy2` is passed: explicit protocol selection mode — **only** the switched-on protocols are installed, and no SS/Hysteria2 prompts are shown:
       - `--vless` -> VLESS only (no prompts)
       - `--ss` -> Shadowsocks only (no VLESS, no prompts)
       - `--hy2` -> Hysteria2 only (no VLESS, no prompts)
       - `--ss --hy2` -> Shadowsocks + Hysteria2 (no VLESS, no prompts)
       - `--vless --ss` / `--vless --hy2` / `--vless --ss --hy2` -> exact selected combination (no prompts)
   - Conflicts:
     - `--keepconfig` conflicts with `--vless`, `--ss`, and `--hy2` (checked in `validate_keepconfig_conflicts`).
     - When VLESS is not enabled (`vless_enabled=0`), VLESS-only flags (`--port`, `--uuid`, `--shortid`, `--mldsa`, `--mldsa65Seed`, `--mldsa65Verify`, `--caddy`) are rejected cleanly with instructions to add `--vless`.
     - When neither VLESS nor Hysteria2 is enabled (`--ss` only), `--domain` is rejected cleanly.
     - `--domain` is allowed with `--hy2` (used for Hysteria2 self-signed cert SNI and masquerade proxy).
     - Standalone modes (`--addsocks`, `--add-limiter`, `--change-sni`, and `--default-route` on existing config) continue rejecting extra flags via existing `arg_count` checks.
   - `-y`, `--yes`, `--non-interactive`: Force non-interactive execution even when attached to a controlling TTY:
     - Skips post-VLESS SS/Hysteria2 prompts (default `N`, while still honoring explicit `--vless`/`--ss`/`--hy2`).
     - Passes `--yes` to `nokey-quota.sh enable --skip-if-unlimited` so quota prompts are skipped (default `0`, unlimited).
     - Skips the `/dev/tty` node-name prompt in `prepare_node_identity` (defaults to `hostname`).
     - Fails fast on explicitly interactive-only flows (`--menu`, `--default-route` without `=4|6`, and `--caddy` with an unspecified wildcard domain) instead of blocking.
     - Allowed with `--keepconfig` (skips the node-name prompt) and with `--dry-run`.
   - `--dry-run` preview accurately reports:
     - Default (no `--vless`/`--ss`/`--hy2`): VLESS REALITY only, plus notice that SS/Hysteria2 will be prompted after VLESS (default `N`, skippable with `--vless`/`--ss`/`--hy2`), or non-interactive VLESS-only notice when `-y`/`--yes`/`--non-interactive` is set.
     - Explicit protocol switches: lists the exact inbounds that would be added (`VLESS REALITY`, `SS 2022 + aes-256-gcm`, `Hysteria2`).

2. **Fresh Install Flow (`configure_xray`, `initialize_variables`, `build_xray_config`, `output_results`)**:
   - Reset optional protocol runtime variables at the start of fresh configuration (and clear VLESS runtime fields when `vless_enabled=0`).
   - When `vless_enabled=0`, skip VLESS port discovery, skip `generate_crypto()`, skip REALITY SNI scan unless `hy2_enabled=1`, omit VLESS inbound from YAML, omit VLESS share links/Clash entries, and omit TCP VLESS port from firewall summary.
   - When any protocol switch (`--vless` / `--ss` / `--hy2`) is set:
     - Prepare only the requested inbound(s), then run `build_xray_config` + `commit_xray_config` once. Do not prompt for SS/Hysteria2.
   - When no protocol switch is set:
     - Stage, validate, write, and start Xray with **VLESS REALITY only** (plus SOCKS5 if fresh `--addsocks`) via `build_xray_config` + `commit_xray_config`.
     - After VLESS is installed and running, prompt via `/dev/tty` (unless `-y`/`--yes`/`--non-interactive` or `/dev/tty` is unavailable):
       1. Shadowsocks (`SS 2022 + aes-256-gcm`) `[y/N]`
       2. Hysteria2 `[y/N]`
     - Only case-insensitive `y` or `yes` (ignoring surrounding whitespace) enables the protocol; empty input, `n`, or any other value defaults to `N`.
     - If either or both are accepted, prepare the chosen inbound(s), rebuild the full YAML config (preserving YAML comments and existing VLESS parameters), validate with `xray run -test`, atomically apply, and reload Xray once.
   - Because optional inbounds are finalized inside `configure_xray()`, downstream steps (`nokey-quota.sh`, `output_results`, `url.nokey`, and `output_firewall_ports`) automatically reflect the exact set of installed protocols without extra wiring.

3. **Output & Firewall Summary**:
   - VLESS-only installs emit no SS red warning, no `ss://` links, no `hysteria2://` links, and only list TCP `<port> (VLESS REALITY)` in firewall ports.
   - Enabling SS and/or Hy2 via flags or interactive confirmation outputs their corresponding share URLs, Clash.meta entries, and TCP/UDP firewall ports as before.

## Out of Scope

- Do not modify standalone `hysteria2.sh`.
- `nokey-quota.sh` only gains `--non-interactive` as an alias for existing `-y`/`--yes`.
- Do not modify `SCRIPT_VERSION` manually (handled by git pre-commit hook).
- Do not change `--keepconfig` or existing patch modes (`--add-limiter`, `--change-sni`, `--addsocks` on existing config).

## Verification Plan

- Syntax check: `bash -n` on all project scripts.
- Static analysis: `shellcheck -x` on modified scripts and tests.
- Unit & module tests in `tests/test_nokey.sh`:
  - `parse_args` acceptance and conflict rejections (`--keepconfig`, `--addsocks`, `--add-limiter`, `--change-sni`).
  - `show_help` and `dry_run_preview` coverage for default, `--ss`, `--hy2`, and `--ss --hy2`.
  - `configure_xray` non-interactive default (VLESS only), `--ss`, `--hy2`, and `--ss --hy2` verifying inbound counts, single commit behavior, and firewall/share outputs.
  - Real controlling-terminal PTY tests (`python3` `pty.fork()`) verifying:
    - Enter/Enter (`N`/`N`) installs VLESS only in 1 commit.
    - `y`/Enter (`Y`/`N`) installs VLESS then adds SS on 2nd commit.
    - Enter/`y` (`N`/`Y`) installs VLESS then adds Hy2 on 2nd commit.
    - `yes`/`Y` (`Y`/`Y`) installs VLESS then adds SS + Hy2 on 2nd commit.
    - `--ss` and `--hy2` on a real PTY emit zero protocol prompts and complete in 1 commit.
