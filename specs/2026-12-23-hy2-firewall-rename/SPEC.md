# Spec: Freedom Firewall Block, Default Hysteria2 Inbound, and Output File Rename

## Scope
1. Replace the deprecated `blackhole` outbound (`tag: block`) in `nokey.sh` with a `freedom` outbound using `settings.firewall: [{ action: block }]` (verified warning-free on Xray `26.12.22`).
2. On every fresh Xray install (including no-argument launch and fresh installs with flags such as `--port` / `--domain` / `--netstack`), generate a wildcard Hysteria2 (`protocol: hysteria`, `version: 2`) inbound in `/usr/local/etc/nokey/nokey.yaml`:
   - Pick a random unused UDP port (`10000-60000`) distinct from `port`, `socks_port`, `ss_port`, and `ss_aes_port` via `is_udp_port_unused()` and `select_random_unused_udp_port()`.
   - Also allow `select_random_unused_port()` to exclude all passed port arguments instead of only the first two.
   - Generate a 32-hex-char random password and a self-signed TLS certificate (`xray tls cert --domain="$hy2_sni" --expire=87600h`) with no `openssl` dependency.
   - Compute the leaf SHA-256 certificate pin via `xray tls hash --cert`, remove the temporary cert file immediately, and embed `certificate` / `key` arrays inline under `streamSettings.tlsSettings.certificates[0]`.
   - Set `streamSettings.hysteriaSettings.masquerade` to proxy `https://<sni>` with `rewriteHost: true`.
   - Emit `hysteria2://` share URLs (with `sni`, `insecure=1`, and `pinSHA256`) and Mihomo/Clash.meta YAML blocks (with `skip-cert-verify: true` and `fingerprint`) for available public IPv4/IPv6 addresses using `format_node_name HY2 <family>`, writing to stdout and `url.nokey`.
   - Redact `hy2_password` and `auth:` fields in `nokey-common.sh`'s `sanitize_log_stream()`.
3. Rename default diagnostic log and share output files from `nokey.log` / `nokey.url` to `log.nokey` / `url.nokey` in `nokey-common.sh`, `nokey.sh`, tests, `README.md`, and `AGENTS.md`.

## Out of Scope
- Do not modify existing `hysteria2.sh` standalone installer behavior.
- Do not change `NOKEY_YQ_VERSION` pinning.
- Do not modify `SCRIPT_VERSION` manually (handled automatically by git commit hook).
- Do not migrate Shadowsocks inbounds (deprecation warning only).

## Verification Plan
- Unit/module tests: `bash -n`, `shellcheck -x`, `test_default_route.sh`, `test_logging.sh`, `test_locale.sh`, and `build_xray_config` + `prepare_default_hysteria2_inbound` + `output_default_hysteria2` assertions.
- Real integration test: commit and push to `main`, run `nokey.sh` with no arguments on Alpine `3.25.1` + Xray `26.12.22` VPS, verify zero `blackhole` warnings, `Configuration OK.`, active `nokey` service, listening UDP Hysteria2 port, and `log.nokey` / `url.nokey` (`0600`).
