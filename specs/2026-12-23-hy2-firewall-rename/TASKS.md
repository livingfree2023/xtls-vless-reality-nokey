# Tasks: Freedom Firewall Block, Default Hysteria2 Inbound, and Output File Rename

- [x] Probe Xray `26.12.22` `tls cert`, `tls hash`, inline Hysteria2 inbound, and `settings.firewall` on VPS
- [x] Update `nokey-common.sh` (`log.nokey`, `url.nokey`, `HYSTERIA2_TAG`, `hy2_password`/`auth` redaction, `is_udp_port_unused`)
- [x] Update `nokey.sh` (`blackhole` -> `freedom` firewall, `select_random_unused_port` fix, `select_random_unused_udp_port`, `prepare_default_hysteria2_inbound`, `output_default_hysteria2`, default on all fresh installs, `log.nokey`/`url.nokey`)
- [x] Update tests (`test_default_route.sh`, `test_nokey.sh`, `test_logging.sh`), `README.md`, `AGENTS.md`
- [x] Run local syntax, `shellcheck`, unit tests, and direct Hysteria2/firewall/arg_count assertions
- [x] Commit, push to `main`, and verify live no-arg install on VPS (`34.81.116.115`)
- [x] Remove `arg_count -eq 0` restriction so all fresh installs include Hysteria2 by default
