# Tasks: VLESS-Only Default with Optional SS and Hysteria2 Prompts / Flags

- [x] Inspect `nokey.sh`, `nokey-common.sh`, docs, and test suite
- [x] Author `specs/2026-12-27-optional-ss-hy2/SPEC.md` and `TASKS.md`
- [x] Add `--ss` / `--hy2` flags, conflict checks, help text, and dry-run preview in `nokey.sh`
- [x] Implement portable `/dev/tty` `[y/N]` prompt helper and post-VLESS optional protocol installation in `configure_xray()`
- [x] Update `AGENTS.md`, `docs/ARCHITECTURE.md`, `README.md`, `README.en.md`, and `README.fa.md`
- [x] Add unit, module, and real-PTY interactive tests in `tests/test_nokey.sh` and `tests/test_optional_protocols.py`
- [x] Run `bash -n`, `shellcheck -x`, and all test suites to verify
- [x] Add `-y` / `--yes` / `--non-interactive` support in `nokey.sh` (and `--non-interactive` alias in `nokey-quota.sh`) to skip all interactive prompts even on a controlling TTY, with unit and real-PTY tests
- [x] Promote VLESS to a peer `--vless` switch alongside `--ss` / `--hy2` (exact protocol selection when any switch is passed; VLESS-optional config, outputs, firewall summary, conflict checks, and full 7-combination YAML + PTY tests)
