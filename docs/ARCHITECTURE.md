# Installer architecture

`nokey.sh` owns Xray installation, REALITY template generation and focused configuration patches. Feature entrypoints cover Realm, SOCKS, WARP, BBR, ACME and Hysteria2. Shared terminal/logging functions live in `nokey-common.sh`; machine-readable helper stdout must remain free of UI messages.

Fresh installs deploy VLESS REALITY only by default, then prompt interactively via `/dev/tty` after VLESS starts for optional Shadowsocks (SS 2022 + aes-256-gcm TCP/UDP) and Xray built-in Hysteria2 (UDP) inbounds (both default `N`; non-interactive runs default `N`). Passing any protocol switch (`--vless`, `--ss`, `--hy2`) enables explicit selection mode, installing only the requested protocol(s) during the initial config build and skipping protocol prompts (e.g. `--ss` installs SS only, `--hy2` installs Hysteria2 only, `--vless --ss` installs VLESS + SS); passing `-y` / `--yes` / `--non-interactive` skips all interactive prompts (optional protocols, traffic quota, and node name) even when running inside a controlling TTY. All inbounds use the same Xray service and staged validation/rollback path. SS sharing uses detected public IPv4/IPv6 endpoints rather than local interface addresses and prints a red relay-use warning. NAT ingress still depends on upstream mapping.

## Configuration flow

```mermaid
flowchart LR
    A[Arguments or terminal menu] --> B[Detect usable egress]
    B --> C[Render or patch staged config]
    C --> D[Actual Xray validation]
    D --> E[Private backup and atomic replacement]
    E --> F[Restart matching service and check readiness]
    F --> G[Connection output]
    F -->|failure| H[Restore backup and check recovery]
```

Egress selection is independent of the server address advertised to clients. `--netstack` selects the latter; `--default-route` chooses preferred egress. The first Freedom outbound carries the default policy. Explicit `force_ipv4`, `force_ipv6`, WARP and block tags retain their routing purpose. TCP Happy Eyeballs applies to unresolved domain targets; UDP and literal IPs have different semantics.

Fresh Xray templates include separate AI (`geosite:category-ai-!cn`) and YouTube
(`geosite:youtube`) rules using the default `direct` outbound. Each has commented
`force_ipv4`/`force_ipv6` outboundTag alternatives for manual selection. They
precede the default block rules. Existing configs are not automatically migrated;
YAML comments survive fresh generation but are lost in JSON conversion/patches.

Global DNS `UseIP` keeps A and AAAA on a reachable dual-stack host. A single-stack host restricts queries to that family. Resolver transport addresses are ordered by preference; existing split DNS objects and unrelated DNS settings survive patches. An incompatible custom proxy, bind or ambiguous default policy is rejected.

## Diagnostics and sensitive output

Terminal output uses complete progress/status lines and terminal-only colors. Diagnostic logs have timestamps, level, run ID, phase, command outcome and duration. `NOKEY_LOG_LEVEL` controls filtering. Output initialization sanitizes legacy diagnostic history and retains a bounded previous log. Sensitive connection details go to stdout and a 0600 share file, never to diagnostic logs. Private keys are not printed.

Xray runtime output remains with systemd journal or the existing OpenRC service configuration. Failed restarts collect bounded service diagnostics. Conventional `/usr/local/etc/xray/config.json` maps to `xray.service`/`xray`; the NoKey path maps to `nokey.service`/`nokey`.

NoKey configs use `/usr/local/etc/nokey/nokey.yaml`, which Xray reads directly. If only a legacy NoKey `nokey.json` exists, the main flow archives it under `/usr/local/etc/nokey-legacy.json.*` and creates a fresh YAML config. Existing JSON values are not migrated. jq-based patch modes use a temporary JSON view for YAML inputs, then serialize the final staged result back to YAML before Xray validation and atomic replacement. A matching Mike Farah `yq` is reused; otherwise the pinned v4.54.1 binary is downloaded to NoKey's private tool directory and verified against a fixed SHA-256 before use. The private tool directory is added to the installer's PATH and to existing Bash/Zsh rc files for future shells. A patch rewrites YAML formatting and comments.

Binary downloads are staged, executable/version checked and atomically renamed. Config rollback restores configuration; it is not a full binary or OS rollback. A new install with no previous config reports that recovery boundary explicitly.

Connection output asks for a node base name through /dev/tty, defaulting to hostname. A single bounded HTTPS ipinfo.io/json lookup supplies country only; failure omits the flag/country prefix. Common naming adds .VR/.SS2022/.SS and .V6 for IPv6, with URI fragment encoding and JSON-quoted YAML names. No hostname or Xray settings are changed.

Xray dependency preparation includes jq and a verified UTF-8 locale before
configuration or node-name output. Locale support is installed only when no
usable locale is found; generation builds a single locale without a shared
archive. The installer exports UTF-8 overrides and persists defaults plus a
managed login profile. Dry runs, removal and Realm-only flows skip locale
changes. See specs/2026-11-25-utf8-locale for platform mappings and limitations.
