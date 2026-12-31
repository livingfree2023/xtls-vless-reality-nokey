#!/usr/bin/env bash
# shellcheck disable=SC2034,SC2154,SC2317,SC2030,SC2031,SC2329  # mock globals/functions read indirectly by sourced nokey.sh code; subshell-write/read pairs are intentional
set -euo pipefail

# *_url vars below are assigned inside generate_share_links (sourced script).

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
REPO_ROOT="$(cd "$SCRIPT_DIR/.." && pwd)"

# shellcheck source=/dev/null
source "$REPO_ROOT/nokey.sh"
non_interactive=1

pass() { echo "PASS: $1"; }
fail() { echo "FAIL: $1"; exit 1; }

bash "$SCRIPT_DIR/test_locale.sh" || fail "UTF-8 locale preparation"

# Common node names support all ISO-style country letters and safe output syntax.
if (
  [[ "$(country_flag HK)" == '🇭🇰' && "$(country_flag SG)" == '🇸🇬' && "$(country_flag TW)" == '🇹🇼' && "$(country_flag JP)" == '🇯🇵' && "$(country_flag US)" == '🇺🇸' ]] || exit 1
  ! country_flag 'bad' || exit 1
  node_country=HK
  node_base_name=WAWO200
  [[ "$(format_node_name SS 6)" == '🇭🇰HK.WAWO200.SS.V6' ]] || exit 1
  [[ "$(format_node_name VR 4)" == '🇭🇰HK.WAWO200.VR' ]] || exit 1
  [[ "$(format_node_name SS2022 6)" == '🇭🇰HK.WAWO200.SS2022.V6' ]] || exit 1
  node_country=""
  node_base_name=""
  current_hostname=testhost
  [[ "$(format_node_name VR 4)" == testhost.VR ]] || exit 1
  unsafe_name='a: "b" #c &d'
  [[ "$(node_name_yaml "$unsafe_name" | jq -r '.')" == "$unsafe_name" ]] || exit 1
  [[ "$(node_name_uri "$unsafe_name")" == 'a%3A%20%22b%22%20%23c%20%26d' ]]
); then
  pass "country flags, protocol/family suffixes and escaped node names"
else
  fail "node names must be portable and safe in URLs/YAML"
fi

if command -v python3 >/dev/null 2>&1; then
  python3 "$SCRIPT_DIR/test_node_names.py" || fail "node-name TTY prompt"
fi

# The default output must give Mihomo a REALITY-compatible Chrome fingerprint.
fingerprint_dir="$(mktemp -d)"
if (
  cd "$fingerprint_dir" || exit 1
  netstack="4"
  ip="198.51.100.10"
  IPv6=""
  port="443"
  domain="example.com"
  uuid="test-uuid"
  public_key="test-pbk"
  shortid="abcd"
  current_hostname="testhost"
  mldsa_enabled=0
  addsocks_mode=0
  check_service_status() { :; }
  print_service_commands() { :; }
  prepare_node_identity() { :; }
  output_results >/dev/null 2>&1
  grep -q 'fp=chrome' "$URL_FILE" \
    && grep -q 'client-fingerprint: chrome' "$URL_FILE" \
    && ! grep -q 'fp=random\|client-fingerprint: random' "$URL_FILE"
); then
  pass "default REALITY fingerprint is chrome"
else
  fail "share link and Mihomo config should use chrome by default"
fi
rm -rf "$fingerprint_dir"

share_stage_dir="$(mktemp -d)"
if (
  cd "$share_stage_dir" || exit 1
  printf 'previous-share\n' > "$URL_FILE"
  begin_share_output || exit 1
  printf 'new-share\n' >> "$share_output_file"
  [[ "$(cat "$URL_FILE")" == previous-share ]] || exit 1
  commit_share_output || exit 1
  [[ "$(cat "$URL_FILE")" == new-share ]]
); then
  pass "share output replaces previous file only after commit"
else
  fail "share output staging did not preserve previous file"
fi
rm -rf "$share_stage_dir"

interrupted_share_dir="$(mktemp -d)"
printf 'previous-share\n' > "$interrupted_share_dir/url.nokey"
if (
  cd "$interrupted_share_dir" || exit 1
  begin_share_output || exit 1
  printf 'partial-share\n' >> "$share_output_file"
  exit 1
); then
  fail "interrupted share generation unexpectedly succeeded"
fi
[[ "$(cat "$interrupted_share_dir/url.nokey")" == previous-share ]] \
  && [[ -z "$(find "$interrupted_share_dir" -name 'url.nokey.stage.*' -print)" ]] \
  || fail "interruption changed saved shares or left a stage file"
pass "interrupted share generation preserves previous file"
rm -rf "$interrupted_share_dir"

# Test 1: netstack=4 resolves IP after detection values exist
netstack=""
ip=""
IPv4="198.51.100.10"
IPv6="2001:db8::10"
port="12345"
domain="example.com"
caddy_mode=0
initialize_variables >/dev/null 2>&1 || fail "initialize_variables auto mode"
[[ "$netstack" == "4" ]] || fail "auto netstack should prefer IPv4"
[[ "$ip" == "$IPv4" ]] || fail "auto netstack should assign IPv4 ip"
pass "auto netstack IP assignment"

# Test 2: explicit netstack=6 assigns IPv6 IP
netstack="6"
ip=""
IPv4="198.51.100.11"
IPv6="2001:db8::11"
port="12346"
domain="example.com"
caddy_mode=0
initialize_variables >/dev/null 2>&1 || fail "initialize_variables netstack=6"
[[ "$ip" == "$IPv6" ]] || fail "netstack=6 should assign IPv6 ip"
pass "explicit netstack=6 IP assignment"

# Test 3: public key extraction from xray x25519 output
keys_sample=$'PrivateKey: PRIVATE_VALUE\nPublicKey: PUBLIC_VALUE'
extracted="$(extract_public_key_from_x25519_output "$keys_sample")"
[[ "$extracted" == "PUBLIC_VALUE" ]] || fail "public key extraction should return PUBLIC_VALUE"
pass "public key extraction"

# Test 4: key extraction supports spaced labels used by some xray builds
keys_sample_spaced=$'Private key: PRIVATE_SPACED\nPublic key: PUBLIC_SPACED'
extracted_private="$(extract_private_key_from_x25519_output "$keys_sample_spaced")"
extracted_public="$(extract_public_key_from_x25519_output "$keys_sample_spaced")"
[[ "$extracted_private" == "PRIVATE_SPACED" ]] || fail "private key extraction should support 'Private key:' format"
[[ "$extracted_public" == "PUBLIC_SPACED" ]] || fail "public key extraction should support 'Public key:' format"
pass "spaced label key extraction"

# Current Xray builds label the public key as Password (PublicKey).
keys_sample_password=$'PrivateKey: PRIVATE_VALUE\nPassword (PublicKey): PUBLIC_VALUE\nHash32: HASH_VALUE'
[[ "$(extract_public_key_from_x25519_output "$keys_sample_password")" == "PUBLIC_VALUE" ]] || fail "public key extraction should support Password (PublicKey)"
pass "password label public key extraction"

crypto_failure_output="$(
  uuid="existing-uuid"
  private_key=""
  xray() { return 137; }
  generate_crypto 2>&1
)" && fail "generate_crypto should fail when xray is killed"
[[ "$crypto_failure_output" == *"退出码137"* ]] || fail "killed xray should report exit 137"
pass "x25519 killed process diagnostic"

legacy_log_dir="$(mktemp -d)"
printf 'old access log\n' > "$legacy_log_dir/access.log"
cleanup_legacy_xray_access_log "$legacy_log_dir/access.log"
[[ ! -e "$legacy_log_dir/access.log" ]] || fail "legacy access log should be removed"
printf 'keep me\n' > "$legacy_log_dir/target"
ln -s "$legacy_log_dir/target" "$legacy_log_dir/access.log"
cleanup_legacy_xray_access_log "$legacy_log_dir/access.log"
[[ -L "$legacy_log_dir/access.log" && -f "$legacy_log_dir/target" ]] || fail "legacy log cleanup should skip symlinks"
rm -rf "$legacy_log_dir"
pass "legacy Xray access log cleanup"

# Test 5: architecture mapping helper
[[ "$(resolve_arch_binary_name x86_64)" == "xray_amd64" ]] || fail "x86_64 should map to xray_amd64"
[[ "$(resolve_arch_binary_name amd64)" == "xray_amd64" ]] || fail "amd64 should map to xray_amd64"
[[ "$(resolve_arch_binary_name aarch64)" == "xray_arm64" ]] || fail "aarch64 should map to xray_arm64"
[[ "$(resolve_arch_binary_name arm64)" == "xray_arm64" ]] || fail "arm64 should map to xray_arm64"
if resolve_arch_binary_name mips >/dev/null 2>&1; then
  fail "unsupported architecture should fail"
fi
pass "architecture mapping helper"

# Test 6: OS family helper
ID="alpine"
ID_LIKE=""
[[ "$(resolve_os_family)" == "alpine" ]] || fail "ID=alpine should map to alpine"
ID="debian"
ID_LIKE="debian"
[[ "$(resolve_os_family)" == "debian/systemd-compatible" ]] || fail "debian-like should map to debian/systemd-compatible"
pass "os family helper"

service_policy_dir="$(mktemp -d)"
cat > "$service_policy_dir/openrc" <<'EOF'
#!/sbin/openrc-run
command="/usr/local/bin/example"
command_background="yes"
EOF
configure_openrc_crash_restart "$service_policy_dir/openrc"
configure_openrc_crash_restart "$service_policy_dir/openrc"
[[ "$(grep -c '^supervisor=supervise-daemon$' "$service_policy_dir/openrc")" -eq 1 ]] || fail "OpenRC service should use supervise-daemon"
[[ "$(grep -c '^respawn_delay=5$' "$service_policy_dir/openrc")" -eq 1 ]] || fail "OpenRC service should delay crash respawns"
[[ "$(grep -c '^respawn_max=0$' "$service_policy_dir/openrc")" -eq 1 ]] || fail "OpenRC service should keep respawning after crashes"
if grep -q '^command_background=' "$service_policy_dir/openrc"; then
  fail "OpenRC supervised service should remain in the foreground"
fi

cat > "$service_policy_dir/systemd" <<'EOF'
[Service]
ExecStart=/usr/local/bin/example
Restart=no
RestartSec=30s

[Install]
WantedBy=multi-user.target
EOF
configure_systemd_crash_restart "$service_policy_dir/systemd"
configure_systemd_crash_restart "$service_policy_dir/systemd"
[[ "$(grep -c '^Restart=on-failure$' "$service_policy_dir/systemd")" -eq 1 ]] || fail "systemd service should restart after crashes"
[[ "$(grep -c '^RestartSec=5s$' "$service_policy_dir/systemd")" -eq 1 ]] || fail "systemd service should delay crash restarts"
[[ "$(sed -n '/^\[Service\]$/,/^\[Install\]$/p' "$service_policy_dir/systemd" | grep -c '^Restart=on-failure$')" -eq 1 ]] || fail "systemd restart policy should be in the Service section"
rm -rf "$service_policy_dir"
pass "service crash restart policies"

# Test 7: dry-run output includes expected download and service lines
ID="alpine"
ID_LIKE=""
dry_run_out="$(dry_run_preview 2>&1 || true)"
grep -Eq 'releases/latest/download/xray_(amd64|arm64) -> /usr/local/bin/xray' <<< "$dry_run_out" || fail "dry-run should include xray download path"
[[ "$dry_run_out" == *"releases/latest/download/geoip.dat -> /usr/local/share/xray/geoip.dat"* ]] || fail "dry-run should include geoip.dat download path"
[[ "$dry_run_out" == *"releases/latest/download/geosite.dat -> /usr/local/share/xray/geosite.dat"* ]] || fail "dry-run should include geosite.dat download path"
[[ "$dry_run_out" == *"/etc/init.d/nokey"* ]] || fail "dry-run alpine should include OpenRC path"
[[ "$dry_run_out" == *"/usr/local/etc/nokey/nokey.yaml"* ]] || fail "dry-run should include nokey.yaml config path"
ID="debian"
ID_LIKE="debian"
dry_run_out="$(dry_run_preview 2>&1 || true)"
[[ "$dry_run_out" == *"/etc/systemd/system/nokey.service"* ]] || fail "dry-run systemd should include nokey.service path"
pass "dry-run preview output"

# Test 7b: Xray assets and config remain usable by the unprivileged systemd user
xray_permissions_source="$(declare -f normalize_xray_runtime_permissions)"
expected_asset_dir_permission="chmod 755 \"\$XRAY_ASSET_DIR\""
expected_asset_file_permission="chmod 644 \"\$asset_file\""
expected_config_owner="chown \"\$XRAY_SERVICE_USER\" \"\$config_path\""
expected_config_permission="chmod 600 \"\$config_path\""
[[ "$xray_permissions_source" == *"$expected_asset_dir_permission"* ]] || fail "Xray asset directory should remain searchable by the service user"
[[ "$xray_permissions_source" == *"$expected_asset_file_permission"* ]] || fail "Xray rule files should remain readable by the service user"
[[ "$xray_permissions_source" == *"$expected_config_owner"* && "$xray_permissions_source" == *"$expected_config_permission"* ]] || fail "Xray config should be readable only by the service user"
grep -qx 'StandardOutput=journal' "$REPO_ROOT/nokey.service" || fail "nokey service should send stdout to journald"
grep -qx 'StandardError=journal' "$REPO_ROOT/nokey.service" || fail "nokey service should send stderr to journald"
pass "xray runtime permissions and journald logging"

# Test 8: BBR guard/message exists for readonly environments
enable_bbr_source="$(declare -f enable_bbr)"
[[ "$enable_bbr_source" == *'[[ ! -w /etc/sysctl.conf ]]'* ]] || fail "enable_bbr should check writable sysctl.conf"
[[ "$enable_bbr_source" == *'/etc/sysctl.conf is not writable'* ]] || fail "enable_bbr should expose clear skip message"
pass "bbr readonly guard present"

# Test 8b: enable_bbr verifies live kernel state instead of trusting sysctl -p exit code
sysctl_apply_cmd="sysctl -p >> \"\$LOG_FILE\" 2>&1 || true"
[[ "$enable_bbr_source" == *'cat /proc/sys/net/ipv4/tcp_congestion_control'* ]] || fail "enable_bbr should read back the live tcp_congestion_control value"
[[ "$enable_bbr_source" == *'BBR not active'* ]] || fail "enable_bbr should warn when BBR did not take effect"
[[ "$enable_bbr_source" == *"$sysctl_apply_cmd"* ]] || fail "enable_bbr should not abort when sysctl -p reports failure"
pass "bbr live-state verification present"

# Test 9: initialize_ip_from_netstack auto-detects IPv4 when IPv4/IPv6 empty
if (
  ip=""
  IPv4=""
  IPv6=""
  netstack=""
  detect_network_interfaces() {
      IPv4="203.0.113.10"
  }
  initialize_ip_from_netstack >/dev/null 2>&1
  [[ -n "$ip" ]]
  [[ "$ip" == "203.0.113.10" ]]
); then
  pass "netstack fallback detection"
else
  fail "initialize_ip_from_netstack should trigger detection when IPv4/IPv6 empty"
fi

# Test 10: netstack=6 yields non-empty ip when IPv6 is present (defensive detection)
netstack="6"
ip=""
IPv4=""
IPv6="2001:db8::20"
port="12348"
domain="example.com"
caddy_mode=0
initialize_variables >/dev/null 2>&1 || fail "initialize_variables netstack=6 with IPv6"
[[ -n "$ip" ]] || fail "ip should be non-empty when netstack=6 and IPv6 is present"
[[ "$ip" == "$IPv6" ]] || fail "ip should match IPv6"
pass "netstack=6 IP validation after detection"

# Test 11: parse_args rejects invalid --port/--netstack/unknown flag (non-zero exit)
if (parse_args --port=abc >/dev/null 2>&1); then
  fail "invalid --port should exit non-zero"
fi
if (parse_args --netstack=9 >/dev/null 2>&1); then
  fail "invalid --netstack should exit non-zero"
fi
if (parse_args --unknown-flag >/dev/null 2>&1); then
  fail "unknown flag should exit non-zero"
fi
pass "parse_args rejects invalid input"

# Test 12: parse_args accepts valid --port
port=""
arg_port_set=0
parse_args --port=8443
[[ "$port" == "8443" ]] || fail "--port=8443 should set port=8443"
pass "parse_args valid --port"

arg_count=0
menu_mode=0
parse_args --menu
[[ "$menu_mode" -eq 1 ]] || fail "--menu should set menu_mode=1"
pass "parse_args --menu"

# Test 13: parse_args --remove sets remove_mode without early exit
remove_mode=0
parse_args --remove
[[ "$remove_mode" -eq 1 ]] || fail "--remove should set remove_mode=1"
pass "parse_args --remove flag"

# Test 14: IPv6 vless share URL brackets the address
share_dir="$(mktemp -d)"
if (
  cd "$share_dir" || exit 1
  netstack="6"
  ip="2001:db8::1"
  port="443"
  domain="example.com"
  uuid="test-uuid"
  fingerprint="chrome"
  public_key="test-pbk"
  shortid="abcd"
  current_hostname="testhost"
  mldsa_enabled=0
  generate_share_links >/dev/null 2>&1
  [[ "$vless_reality_url_short" == *"@[2001:db8::1]:443"* ]]
); then
  pass "IPv6 share URL bracketing"
else
  fail "IPv6 share URL should bracket the address"
fi
rm -rf "$share_dir"

# Test 15: mldsa URL uses &pqv= before # fragment, never &# 
share_dir="$(mktemp -d)"
if (
  cd "$share_dir" || exit 1
  netstack="4"
  ip="198.51.100.10"
  port="443"
  domain="example.com"
  uuid="test-uuid"
  fingerprint="chrome"
  public_key="test-pbk"
  shortid="abcd"
  current_hostname="testhost"
  mldsa_enabled=1
  mldsa65Verify="VERIFYVALUE"
  generate_share_links >/dev/null 2>&1
  [[ "$vless_reality_mldsa_url" == *"&pqv=VERIFYVALUE#testhost.VR" ]] \
    && [[ "$vless_reality_mldsa_url" != *"&#"* ]]
); then
  pass "mldsa share URL fragment"
else
  fail "mldsa URL should use &pqv= then #, never &#"
fi
rm -rf "$share_dir"

# Test 16: URL_FILE stays ANSI-free even on a TTY (colors active)
if command -v script >/dev/null 2>&1 && command -v mktemp >/dev/null 2>&1; then
  pty_dir="$(mktemp -d)"
  tmp_script="$(mktemp)"
  cat > "$tmp_script" <<'EOF'
cd "$1" || exit 1
source "$2" || exit 1
netstack=4
ip='198.51.100.10'
port='12345'
domain='example.com'
uuid='test-uuid'
fingerprint='chrome'
public_key='test-pbk'
shortid='abcd'
current_hostname='testhost'
mldsa_enabled=0
generate_share_links >/dev/null 2>&1
EOF
  script -qec "bash '$tmp_script' '$pty_dir' '$REPO_ROOT/nokey.sh'" /dev/null >/dev/null 2>&1 \
    || script -qc "bash '$tmp_script' '$pty_dir' '$REPO_ROOT/nokey.sh'" /dev/null >/dev/null 2>&1 \
    || script -q /dev/null bash "$tmp_script" "$pty_dir" "$REPO_ROOT/nokey.sh" >/dev/null 2>&1 \
    || true
  if [[ -s "$pty_dir/url.nokey" ]] && ! LC_ALL=C grep -qF "$(printf '\033')" "$pty_dir/url.nokey"; then
    pass "URL_FILE stays ANSI-free on a TTY"
  else
    fail "URL_FILE must not contain ANSI escapes even on a TTY"
  fi
  rm -rf "$pty_dir" "$tmp_script"
else
  pass "URL_FILE plainness skipped (script/mktemp unavailable)"
fi

# Test 17: is_port_reusable returns 0 when nothing is listening (free port)
if (
  ss() { return 0; }  # mock: no listeners
  is_port_reusable 443 xray "$SERVICE_NAME" "$SERVICE_NAME_ALPINE"
); then
  pass "port reusable when free"
else
  fail "free port should be reported reusable"
fi

# Test 18: is_port_reusable returns 1 when another process owns the port
if (
  ss() { echo "LISTEN 0 128 0.0.0.0:443 users:((\"nginx\"))"; }
  ! is_port_reusable 443 xray "$SERVICE_NAME" "$SERVICE_NAME_ALPINE"
); then
  pass "port not reusable when owned by another process"
else
  fail "foreign-owned port must not be reusable"
fi

# Test 19: is_port_reusable returns 0 when xray already owns the port
if (
  ss() { echo "LISTEN 0 128 0.0.0.0:443 users:((\"xray\"))"; }
  is_port_reusable 443 xray "$SERVICE_NAME" "$SERVICE_NAME_ALPINE"
); then
  pass "port reusable when owned by xray"
else
  fail "xray-owned port should be reusable"
fi

# Test 20: initialize_variables prefers 443 when it is reusable
if (
  is_port_reusable() { return 0; }  # mock: 443 deemed reusable
  netstack=""
  ip=""
  IPv4="198.51.100.30"
  IPv6="2001:db8::30"
  port=""
  domain="example.com"
  caddy_mode=0
  initialize_variables >/dev/null 2>&1
  [[ "$port" == "443" ]]
); then
  pass "443 preferred when reusable"
else
  fail "port should be 443 when reusable"
fi

# Test 21: initialize_variables falls back to a random port >= 10000 when 443 is taken
if (
  is_port_reusable() { return 1; }  # mock: 443 occupied by another process
  netstack=""
  ip=""
  IPv4="198.51.100.31"
  IPv6="2001:db8::31"
  port=""
  domain="example.com"
  caddy_mode=0
  initialize_variables >/dev/null 2>&1
  [[ "$port" != "443" && "$port" -ge 40000 && "$port" -le 60000 ]]
); then
  pass "random fallback when 443 occupied (40000-60000)"
else
  fail "port should be random 40000-60000 when 443 is taken"
fi

# Test 22: probe_reality_target accepts a candidate whose curl probe reports h2
# and records TLS-handshake latency into probe_latency_ms
if (
  curl() { printf '2|0.045\n'; }  # mock: %{http_version}|%{time_appconnect} -> h2, 45ms
  probe_reality_target www.cloudflare.com
  [[ "$probe_latency_ms" == "45" ]]
); then
  pass "probe accepts h2 target with latency"
else
  fail "h2-negotiating target should be accepted and latency recorded"
fi

# Test 23: probe_reality_target rejects a candidate whose curl probe fails
if (
  curl() { return 1; }  # mock: connection/TLS failure
  probe_reality_target www.cloudflare.com
); then
  fail "failed probe must not be accepted"
else
  pass "probe rejects failed target"
fi

# Test 24: pick_default_domain picks the first feasible candidate, skipping failures
if (
  probe_reality_target() {
    [[ "$1" == "www.amazon.com" ]] && return 0
    return 1
  }
  domain=""
  pick_default_domain >/dev/null 2>&1
  [[ "$domain" == "www.amazon.com" ]]
); then
  pass "picker selects first feasible candidate"
else
  fail "picker should select first feasible candidate"
fi

# Test 25: pick_default_domain falls back to DEFAULT_DOMAIN when nothing is feasible
if (
  probe_reality_target() { return 1; }
  domain=""
  pick_default_domain >/dev/null 2>&1
  [[ "$domain" == "$DEFAULT_DOMAIN" ]]
); then
  pass "picker falls back to default domain"
else
  fail "picker should fall back to DEFAULT_DOMAIN when scan finds nothing"
fi

# Test 26: detect_network_interfaces falls back to ip.sb when the cloudflare v6 probe is empty
if (
  unset IPv4 IPv6
  curl() {
    if [[ "$1" == "-4s" ]]; then
      printf 'ip=203.0.113.10\n'
    elif [[ "$*" == *"ip.sb"* ]]; then
      printf '2001:db8::10\n'
    else
      printf ''  # cloudflare v6 trace probe returns empty -> triggers ip.sb fallback
    fi
  }
  detect_network_interfaces >/dev/null 2>&1
  [[ "$IPv4" == "203.0.113.10" && "$IPv6" == "2001:db8::10" ]]
); then
  pass "ip.sb fallback detection"
else
  fail "IPv6 should fall back to ip.sb when cloudflare v6 probe is empty"
fi

# Test 27: dual-stack box emits IPv6 share URL + clash entry when netstack=4
share_dir="$(mktemp -d)"
if (
  cd "$share_dir" || exit 1
  netstack="4"
  ip="198.51.100.10"
  IPv6="2001:db8::10"
  port="443"
  domain="example.com"
  uuid="test-uuid"
  fingerprint="chrome"
  public_key="test-pbk"
  shortid="abcd"
  current_hostname="testhost"
  mldsa_enabled=0
  generate_ipv6_variants >/dev/null 2>&1
  [[ -f "$URL_FILE" ]] \
    && grep -q "vless://test-uuid@\[2001:db8::10\]:443" "$URL_FILE" \
    && grep -q "#testhost.VR.V6" "$URL_FILE" \
    && grep -q -- "- name: \"testhost.VR.V6\"" "$URL_FILE" \
    && grep -q "server: 2001:db8::10" "$URL_FILE" \
    && grep -q "support-x25519mlkem768: true" "$URL_FILE"
); then
  pass "dual-stack IPv6 variants"
else
  fail "netstack=4 with IPv6 detected should emit IPv6 share URL and clash entry"
fi
rm -rf "$share_dir"

# Test 28: IPv6 variants skipped when netstack=6 (primary is already IPv6)
share_dir="$(mktemp -d)"
if (
  cd "$share_dir" || exit 1
  netstack="6"
  ip="[2001:db8::10]"
  IPv6="2001:db8::10"
  port="443"
  domain="example.com"
  uuid="test-uuid"
  fingerprint="chrome"
  public_key="test-pbk"
  shortid="abcd"
  current_hostname="testhost"
  mldsa_enabled=0
  generate_ipv6_variants >/dev/null 2>&1
  [[ ! -f "$URL_FILE" ]]
); then
  pass "IPv6 variants skipped on netstack=6"
else
  fail "netstack=6 should not emit duplicate IPv6 variants"
fi
rm -rf "$share_dir"

# Test 29: parse_args --add-limiter sets add_limiter_mode (standalone)
if (
  arg_count=0
  add_limiter_mode=0
  parse_args --add-limiter
  [[ "$add_limiter_mode" -eq 1 ]]
); then
  pass "parse_args --add-limiter"
else
  fail "--add-limiter should set add_limiter_mode=1"
fi

# Test 30: parse_args --change-sni sets change_sni_mode (standalone)
if (
  arg_count=0
  change_sni_mode=0
  parse_args --change-sni
  [[ "$change_sni_mode" -eq 1 ]]
); then
  pass "parse_args --change-sni"
else
  fail "--change-sni should set change_sni_mode=1"
fi

# Test 31: parse_args rejects --add-limiter combined with another flag
if (
  arg_count=0
  parse_args --add-limiter --port=8443 >/dev/null 2>&1
); then
  fail "--add-limiter with another flag should be rejected"
else
  pass "--add-limiter rejects other flags"
fi

# Test 32: parse_args rejects --add-limiter and --change-sni together
if (
  arg_count=0
  parse_args --add-limiter --change-sni >/dev/null 2>&1
); then
  fail "--add-limiter --change-sni together should be rejected"
else
  pass "patch modes reject each other"
fi

# Test 33: add_limiter_to_existing_config injects limitFallback objects with
# randomized values in the documented 85%-115% band (106250-143750 / 212500-287500)
if command -v jq >/dev/null 2>&1; then
  patch_dir="$(mktemp -d)"
  cat > "$patch_dir/config.json" <<'JSON'
{
  "inbounds": [{
    "port": 443,
    "protocol": "vless",
    "settings": {"clients": [{"id": "test-uuid"}], "decryption": "none"},
    "streamSettings": {
      "network": "tcp",
      "security": "reality",
      "realitySettings": {
        "show": false,
        "dest": "www.amazon.com:443",
        "xver": 0,
        "serverNames": ["www.amazon.com"],
        "privateKey": "PRIV",
        "shortIds": ["abcd"]
      }
    }
  }],
  "outbounds": [{"protocol": "freedom"}]
}
JSON
  if (
    xray_config_path="$patch_dir/config.json"
    patch_jq_source=""
    patch_cleanup=""
    resolve_jq_config_source
    patch_tmp_out="$(mktemp)"
    add_limiter_to_existing_config
    up="$(jq -r '.inbounds[0].streamSettings.realitySettings.limitFallbackUpload.bytesPerSec' "$patch_tmp_out")"
    up_burst="$(jq -r '.inbounds[0].streamSettings.realitySettings.limitFallbackUpload.burstBytesPerSec' "$patch_tmp_out")"
    down="$(jq -r '.inbounds[0].streamSettings.realitySettings.limitFallbackDownload.bytesPerSec' "$patch_tmp_out")"
    [[ "$up" -ge 106250 && "$up" -le 143750 ]]
    [[ "$up_burst" -ge 212500 && "$up_burst" -le 287500 ]]
    [[ "$down" -ge 106250 && "$down" -le 143750 ]]
  ); then
    pass "add-limiter injects fallback limiters"
  else
    fail "add_limiter_to_existing_config should add limitFallbackUpload/limitFallbackDownload"
  fi
  rm -rf "$patch_dir"
else
  pass "add-limiter jq test skipped (jq unavailable)"
fi

# Test 34: change_sni_in_existing_config swaps dest host + serverNames[0],
# preserving the existing dest port
if command -v jq >/dev/null 2>&1; then
  patch_dir="$(mktemp -d)"
  cat > "$patch_dir/config.json" <<'JSON'
{
  "inbounds": [{
    "port": 443,
    "protocol": "vless",
    "settings": {"clients": [{"id": "test-uuid"}], "decryption": "none"},
    "streamSettings": {
      "network": "tcp",
      "security": "reality",
      "realitySettings": {
        "show": false,
        "dest": "www.amazon.com:8443",
        "xver": 0,
        "serverNames": ["www.amazon.com"],
        "privateKey": "PRIV",
        "shortIds": ["abcd"]
      }
    }
  }],
  "outbounds": [{"protocol": "freedom"}]
}
JSON
  if (
    xray_config_path="$patch_dir/config.json"
    patch_jq_source=""
    patch_cleanup=""
    resolve_jq_config_source
    patch_tmp_out="$(mktemp)"
    pick_default_domain() { domain="www.nvidia.com"; }  # mock: fixed pick, no probe
    change_sni_in_existing_config
    dest="$(jq -r '.inbounds[0].streamSettings.realitySettings.dest' "$patch_tmp_out")"
    server="$(jq -r '.inbounds[0].streamSettings.realitySettings.serverNames[0]' "$patch_tmp_out")"
    [[ "$dest" == "www.nvidia.com:8443" ]]
    [[ "$server" == "www.nvidia.com" ]]
  ); then
    pass "change-sni swaps host + serverName, keeps port"
  else
    fail "change_sni_in_existing_config should swap dest host and serverNames[0] while preserving port"
  fi
  rm -rf "$patch_dir"
else
  pass "change-sni jq test skipped (jq unavailable)"
fi

# Test 35: resolve_jq_config_source strips JSONC comments into a parseable temp copy
if command -v jq >/dev/null 2>&1; then
  patch_dir="$(mktemp -d)"
  cat > "$patch_dir/config.json" <<'JSON'
{
  // comment line
  "inbounds": []
}
JSON
  if (
    xray_config_path="$patch_dir/config.json"
    patch_jq_source=""
    patch_cleanup=""
    resolve_jq_config_source
    [[ -n "$patch_jq_source" && "$patch_jq_source" != "$xray_config_path" ]]
    jq empty "$patch_jq_source"
    rm -f "$patch_cleanup"
  ); then
    pass "resolve_jq_config_source strips JSONC"
  else
    fail "resolve_jq_config_source should produce a parseable stripped copy for JSONC configs"
  fi
  rm -rf "$patch_dir"
else
  pass "jsonc resolution test skipped (jq unavailable)"
fi

# Test 36: parse_args accepts --addsocks as an Xray feature flag
if (
  arg_count=0
  addsocks_mode=0
  parse_args --addsocks
  [[ "$addsocks_mode" -eq 1 ]]
); then
  pass "parse_args --addsocks"
else
  fail "--addsocks should set addsocks_mode=1"
fi

if (
  arg_count=0
  addsocks_mode=0
  parse_args --addsocks --netstack=6 >/dev/null 2>&1
); then
  fail "--addsocks with another flag should be rejected"
else
  pass "--addsocks rejects other flags"
fi

# Test 37: SOCKS generation creates random URL-safe credentials and valid Xray JSON
if command -v jq >/dev/null 2>&1; then
  if (
    port=443
    netstack=6
    socks_port=""
    socks_username=""
    socks_password=""
    is_tcp_port_unused() { return 0; }
    prepare_socks_inbound
    [[ "$socks_port" -ge 10000 && "$socks_port" -le 60000 ]]
    [[ "$socks_port" != "$port" ]]
    [[ "$socks_username" =~ ^nokey[0-9a-f]{8}$ ]]
    [[ "$socks_password" =~ ^[0-9a-f]{24}$ ]]
    jq -e '.protocol == "socks" and .settings.auth == "password" and (.settings.users | length == 1)' <<< "$socks_inbound_json" >/dev/null
    [[ "$(jq -r '.listen' <<< "$socks_inbound_json")" == "::" ]]
  ); then
    pass "SOCKS inbound generation"
  else
    fail "prepare_socks_inbound should create valid random SOCKS settings"
  fi

  # Test 38: patching appends the SOCKS inbound without changing existing inbounds
  socks_patch_dir="$(mktemp -d)"
  cat > "$socks_patch_dir/config.json" <<'JSON'
{
  "inbounds": [{"tag": "existing", "port": 443, "protocol": "vless"}],
  "outbounds": [{"protocol": "freedom", "tag": "direct"}]
}
JSON
  if (
    port=""
    patch_jq_source="$socks_patch_dir/config.json"
    patch_tmp_out="$socks_patch_dir/patched.json"
    socks_port=""
    is_tcp_port_unused() { return 0; }
    add_socks_to_existing_config
    [[ "$(jq -r '.inbounds[0].tag' "$patch_tmp_out")" == "existing" ]]
    [[ "$(jq -r '.inbounds[0].port' "$patch_tmp_out")" == "443" ]]
    [[ "$(jq -r '.inbounds[1].protocol' "$patch_tmp_out")" == "socks" ]]
    [[ "$(jq -r '.outbounds[0].tag' "$patch_tmp_out")" == "direct" ]]
  ); then
    pass "--addsocks preserves existing config entries"
  else
    fail "add_socks_to_existing_config should only append one inbound"
  fi
  rm -rf "$socks_patch_dir"
else
  pass "SOCKS jq tests skipped (jq unavailable)"
fi

# Test 39: SOCKS output includes the proxy URL and ipinfo curl command in url.nokey
socks_output_dir="$(mktemp -d)"
if (
  cd "$socks_output_dir" || exit 1
  ip="2001:db8::50"
  socks_port=23456
  socks_username="nokeyuser"
  socks_password="secret"
  output_socks_proxy >/dev/null
  grep -qF "socks5h://nokeyuser:secret@[2001:db8::50]:23456" "$URL_FILE"
  grep -qF "curl --proxy 'socks5h://nokeyuser:secret@[2001:db8::50]:23456' https://ipinfo.io" "$URL_FILE"
); then
  pass "SOCKS proxy output"
else
  fail "output_socks_proxy should write the proxy and ipinfo curl command"
fi
rm -rf "$socks_output_dir"

# Test 40: the standalone patch path supports non-REALITY Xray configs
if command -v jq >/dev/null 2>&1; then
  socks_mode_dir="$(mktemp -d)"
  cat > "$socks_mode_dir/config.json" <<'JSON'
{
  "inbounds": [{"tag": "api", "port": 8080, "protocol": "dokodemo-door"}],
  "outbounds": [{"tag": "direct", "protocol": "freedom"}]
}
JSON
  if (
    xray_config_path="$socks_mode_dir/config.json"
    addsocks_mode=1
    add_limiter_mode=0
    change_sni_mode=0
    patch_jq_source=""
    patch_cleanup=""
    patch_tmp_out=""
    port=""
    socks_port=""
    is_tcp_port_unused() { return 0; }
    restart_xray_service() { :; }
    xray() { return 0; }  # Unit fixture accepts validation; real Xray is covered separately.
    initialize_ip_from_netstack() { ip="198.51.100.80"; }
    output_socks_proxy() { :; }
    patch_existing_xray_config >/dev/null
    [[ "$(jq -r '.inbounds[0].tag' "$xray_config_path")" == "api" ]]
    [[ "$(jq -r '.inbounds[1].protocol' "$xray_config_path")" == "socks" ]]
  ); then
    pass "standalone --addsocks supports generic Xray config"
  else
    fail "standalone --addsocks should not require a REALITY inbound"
  fi
  rm -rf "$socks_mode_dir"
else
  pass "standalone SOCKS patch test skipped (jq unavailable)"
fi

# Test 41: a fresh Xray config includes the generated SOCKS inbound
if command -v jq >/dev/null 2>&1 && command -v yq >/dev/null 2>&1; then
  socks_build_dir="$(mktemp -d)"
  if (
    xray_config_path="$socks_build_dir/nokey.yaml"
    port=443
    domain="example.com"
    reality_dest_port=443
    uuid="test-uuid"
    private_key="test-private-key"
    shortid="abcd1234"
    mldsa_enabled=0
    mldsa65Seed=""
    socks_port=""
    is_tcp_port_unused() { return 0; }
    prepare_socks_inbound
    egress_ipv4_available=1
    egress_ipv6_available=1
    default_route_choice=4
    build_xray_config >/dev/null
    [[ ! -e "$xray_config_path" ]] || exit 1
    yq -o=json '.' "$pending_xray_config" > "$socks_build_dir/output.json"
    jq -e '.inbounds | length == 2' "$socks_build_dir/output.json" >/dev/null
    [[ "$(jq -r '.inbounds[0].protocol' "$socks_build_dir/output.json")" == "vless" ]]
    [[ "$(jq -r '.inbounds[0].streamSettings.realitySettings.minClientVer' "$socks_build_dir/output.json")" == "0.0.0" ]]
    [[ "$(jq -r '.inbounds[1].protocol' "$socks_build_dir/output.json")" == "socks" ]]
    [[ "$(jq -r '.log | has("access")' "$socks_build_dir/output.json")" == "false" ]]
    [[ "$(jq -r '.log | has("error")' "$socks_build_dir/output.json")" == "false" ]]
    rm -f "$pending_xray_config"
  ); then
    pass "fresh Xray config includes SOCKS inbound"
  else
    fail "build_xray_config should emit valid YAML with VLESS and SOCKS inbounds"
  fi
  rm -rf "$socks_build_dir"

else
  pass "fresh SOCKS config test skipped (jq or yq unavailable)"
fi

# --addsocks must use the full installation path when no YAML config exists,
# even if an older service is still active.
addsocks_main_dir="$(mktemp -d)"
if (
  cd "$addsocks_main_dir" || exit 1
  parse_args() { addsocks_mode=1; xray_config_path="$addsocks_main_dir/nokey.yaml"; }
  check_root() { :; }
  init_output_files() { :; }
  begin_share_output() { :; }
  show_banner() { :; }
  install_dependencies() { :; }
  require_xray_yaml_tool() { :; }
  detect_network_interfaces() { :; }
  detect_egress_network() { :; }
  install_xray() { printf 'install\n' >> "$addsocks_main_dir/steps"; }
  configure_xray() { printf 'configure\n' >> "$addsocks_main_dir/steps"; }
  enable_bbr() { :; }
  add_alias_if_missing() { :; }
  output_results() { :; }
  commit_share_output() { :; }
  patch_existing_xray_config() { return 1; }
  menu_mode=0
  default_route_mode=0
  remove_mode=0
  realm_only=0
  keepconfig=0
  add_limiter_mode=0
  change_sni_mode=0
  dry_run=0
  egress_ipv4_available=1
  egress_ipv6_available=0
  # Exercise the main dispatch on macOS too, where /etc/os-release is absent.
  : > "$addsocks_main_dir/os-release"
  run_feature_script() { :; }
  eval "$(declare -f main | sed "s@/etc/os-release@$addsocks_main_dir/os-release@g")"
  main --addsocks >/dev/null
  [[ "$(cat "$addsocks_main_dir/steps")" == $'install\nconfigure' ]]
); then
  pass "--addsocks without YAML runs fresh installation"
else
  fail "--addsocks without YAML must install and configure Xray"
fi
rm -rf "$addsocks_main_dir"

# Sharing uses public endpoints, independently of local address and preferred netstack.
ss_output_dir="$(mktemp -d)"
if (
  ss_inbound_json='{}'
  ss_aes_inbound_json='{}'
  ss_aes_port=12346
  ss_aes_password='independent-aes-key'
  ss_password='test-key'
  ss_port=12345
  current_hostname='test-host'
  share_output_file="$ss_output_dir/connections"
  netstack=6
  for family_case in dual v4 v6; do
    IPv4="192.0.2.10"
    IPv6="2001:db8::10"
    [[ "$family_case" != v4 ]] || IPv6=""
    [[ "$family_case" != v6 ]] || IPv4=""
    : > "$share_output_file"
    output_default_shadowsocks > "$ss_output_dir/stdout"
    grep -q 'SS 连接不可过GFW！只能做为中转落地使用' "$ss_output_dir/stdout" || exit 1
    if [[ -n "$IPv4" ]]; then
      grep -q '@192.0.2.10:12345#' "$share_output_file" || exit 1
      grep -q 'server: 192.0.2.10' "$share_output_file" || exit 1
    else
      ! grep -q 'server: 192.0.2.10' "$share_output_file" || exit 1
    fi
    if [[ -n "$IPv6" ]]; then
      grep -q '@\[2001:db8::10\]:12345#' "$share_output_file" || exit 1
      grep -q 'server: 2001:db8::10' "$share_output_file" || exit 1
    else
      ! grep -q 'server: 2001:db8::10' "$share_output_file" || exit 1
    fi
    credentials="$(printf '%s' 'aes-256-gcm:independent-aes-key' | base64 | tr -d '\n')"
    if [[ -n "$IPv4" ]]; then
      grep -Fq "ss://${credentials}@192.0.2.10:12346#test-host.SS" "$share_output_file" || exit 1
    fi
    if [[ -n "$IPv6" ]]; then
      grep -Fq "ss://${credentials}@[2001:db8::10]:12346#test-host.SS.V6" "$share_output_file" || exit 1
    fi
    grep -q 'cipher: aes-256-gcm' "$share_output_file" || exit 1
    grep -q 'password: independent-aes-key' "$share_output_file" || exit 1
    [[ "$(grep -c 'SS 连接不可' "$ss_output_dir/stdout")" -eq 1 ]] || exit 1
    ! grep -q 'SS 连接不可'  "$share_output_file" || exit 1
  done
  # Capture the color argument even when the test runner disables ANSI colors.
  display_result() { printf '%s|%s\n' "${2:-}" "$1"; }
  [[ "$(output_default_shadowsocks | head -n 1)" == "${red}|SS 连接不可过GFW！只能做为中转落地使用" ]]
); then
  pass "SS public IPv4/IPv6 sharing and colored warning"
else
  fail "SS sharing should cover each detected address and warn in red"
fi
rm -rf "$ss_output_dir"

# Test 41b: existing file logs are migrated to systemd journal output
if command -v jq >/dev/null 2>&1 && command -v yq >/dev/null 2>&1; then
  ss_build_dir="$(mktemp -d)"
  if (
    cd "$ss_build_dir" || exit 1
    xray_config_path="$ss_build_dir/nokey.yaml"
    port=443
    domain="example.com"
    reality_dest_port=443
    uuid="test-uuid"
    private_key="test-private-key"
    shortid="abcd1234"
    mldsa_enabled=0
    mldsa65Seed=""
    socks_port=""
    socks_inbound_json=""
    egress_ipv4_available=1
    egress_ipv6_available=1
    default_route_choice=4
    IPv4="192.0.2.10"
    IPv6="2001:db8::10"
    is_tcp_port_unused() { return 0; }
    prepare_default_shadowsocks_inbound || exit 1
    [[ "$ss_aes_port" != "$ss_port" && "$ss_aes_port" != "$port" && "$ss_aes_port" != "$socks_port" ]] || exit 1
    [[ "$ss_aes_password" != "$ss_password" && "$ss_aes_password" =~ ^[0-9a-f]{64}$ ]] || exit 1
    [[ "$ss_port" != "$port" ]]
    [[ "$(printf '%s' "$ss_password" | base64 -d | wc -c | tr -d ' ')" -eq 16 ]]
    build_xray_config >/dev/null
    yq -o=json '.' "$pending_xray_config" > "$ss_build_dir/output.json"
    jq -e '.inbounds | length == 3 and .[0].protocol == "vless" and .[1].protocol == "shadowsocks" and (.[1] | has("listen") | not) and .[1].settings.method == "2022-blake3-aes-128-gcm" and .[1].settings.network == "tcp,udp"' "$ss_build_dir/output.json" >/dev/null
    jq -e --arg key "$ss_aes_password" --argjson aes_port "$ss_aes_port" '.inbounds[2] | .protocol == "shadowsocks" and .port == $aes_port and .settings.method == "aes-256-gcm" and .settings.password == $key and .settings.network == "tcp,udp" and (has("listen") | not)' "$ss_build_dir/output.json" >/dev/null || exit 1
    jq -e '.outbounds[] | select(.tag == "warp_out") | .protocol == "socks" and .settings.address == "127.0.0.1" and .settings.port == 40000 and (.settings | has("servers") | not)' "$ss_build_dir/output.json" >/dev/null || exit 1
    jq -e '.outbounds[] | select(.tag == "block") | .protocol == "freedom" and .settings.firewall == [{"action":"block"}]' "$ss_build_dir/output.json" >/dev/null || exit 1
    xray() {
      if [[ "${1:-}" == "tls" && "${2:-}" == "cert" ]]; then
        printf '%s\n' '{"certificate":["-----BEGIN CERTIFICATE-----","ZmFrZS1jZXJ0","-----END CERTIFICATE-----"],"key":["-----BEGIN RSA PRIVATE KEY-----","ZmFrZS1rZXk=","-----END RSA PRIVATE KEY-----"]}'
      elif [[ "${1:-}" == "tls" && "${2:-}" == "hash" ]]; then
        printf '%s\n' 'Leaf SHA256:  0123456789abcdef0123456789abcdef0123456789abcdef0123456789abcdef'
      else
        return 1
      fi
    }
    is_udp_port_unused() { return 0; }
    prepare_default_hysteria2_inbound || exit 1
    [[ "$hy2_port" != "$port" && "$hy2_port" != "$ss_port" && "$hy2_port" != "$ss_aes_port" ]] || exit 1
    build_xray_config >/dev/null
    yq -o=json '.' "$pending_xray_config" > "$ss_build_dir/output-hy2.json"
    jq -e --arg pw "$hy2_password" --argjson hp "$hy2_port" '.inbounds | length == 4 and (any(.[]; .tag == "nokey-hysteria2" and .port == $hp and .protocol == "hysteria" and .settings.version == 2 and .settings.clients[0].auth == $pw and .streamSettings.network == "hysteria" and .streamSettings.security == "tls" and .streamSettings.hysteriaSettings.version == 2 and (.streamSettings.tlsSettings.certificates[0].certificate | length == 3)))' "$ss_build_dir/output-hy2.json" >/dev/null || exit 1
    output_default_hysteria2 >/dev/null
    grep -q "hysteria2://${hy2_password}@192.0.2.10:${hy2_port}/?sni=example.com&insecure=1&pinSHA256=${hy2_pin_sha256}#" "$URL_FILE" || exit 1
    grep -q "hysteria2://${hy2_password}@\[2001:db8::10\]:${hy2_port}/?sni=example.com&insecure=1&pinSHA256=${hy2_pin_sha256}#" "$URL_FILE" || exit 1
    grep -q "fingerprint: ${hy2_pin_sha256}" "$URL_FILE" || exit 1
    fw_out="$(output_firewall_ports)"
    grep -q "TCP ${port} (VLESS REALITY)" <<< "$fw_out" || exit 1
    grep -q "TCP/UDP ${ss_port} (Shadowsocks 2022)" <<< "$fw_out" || exit 1
    grep -q "TCP/UDP ${ss_aes_port} (Shadowsocks aes-256-gcm)" <<< "$fw_out" || exit 1
    grep -q "UDP ${hy2_port} (Hysteria2)" <<< "$fw_out" || exit 1
    grep -q "TCP: ${port},${ss_port},${ss_aes_port}" <<< "$fw_out" || exit 1
    grep -q "UDP: ${ss_port},${ss_aes_port},${hy2_port}" <<< "$fw_out" || exit 1
    output_default_shadowsocks >/dev/null
    grep -q 'ss://.*@\[2001:db8::10\]' "$URL_FILE"
  ); then
    pass "fresh Reality config adds wildcard Shadowsocks inbound"
  else
    fail "IPv6 fresh config should contain Reality and Shadowsocks"
  fi
  rm -rf "$ss_build_dir"

  no_ipv6_dir="$(mktemp -d)"
  if (
    cd "$no_ipv6_dir" || exit 1
    xray_config_path="$no_ipv6_dir/nokey.yaml"
    port=443
    domain="example.com"
    reality_dest_port=443
    uuid="test-uuid"
    private_key="test-private-key"
    shortid="abcd1234"
    mldsa_enabled=0
    mldsa65Seed=""
    socks_inbound_json=""
    egress_ipv4_available=1
    egress_ipv6_available=0
    default_route_choice=4
    IPv4="192.0.2.10"
    IPv6=""
    prepare_default_shadowsocks_inbound
    [[ -n "$ss_inbound_json" ]]
    build_xray_config >/dev/null
    yq -o=json '.' "$pending_xray_config" | jq -e '.inbounds | length == 3 and .[0].protocol == "vless" and .[1].protocol == "shadowsocks"' >/dev/null
  ); then
    pass "fresh Reality config includes Shadowsocks without IPv6"
  else
    fail "no-IPv6 fresh config should contain Reality and Shadowsocks"
  fi
  rm -rf "$no_ipv6_dir"
fi

# Test 41b: existing file logs are migrated to systemd journal output
if command -v jq >/dev/null 2>&1; then
  journald_config_dir="$(mktemp -d)"
  if (
    xray_config_path="$journald_config_dir/config.json"
    printf '%s\n' '{"log":{"access":"/tmp/xray_access.log","error":"/tmp/xray_error.log","loglevel":"error"}}' > "$xray_config_path"
    patch_jq_source=""
    patch_cleanup=""
    xray() { return 0; }
    restart_xray_service() { :; }
    configure_xray_journald_logging >/dev/null
    [[ "$(jq -r '.log | has("access")' "$xray_config_path")" == "false" ]]
    [[ "$(jq -r '.log | has("error")' "$xray_config_path")" == "false" ]]
  ); then
    pass "existing Xray logs migrate to journald"
  else
    fail "configure_xray_journald_logging should remove file log paths"
  fi
  rm -rf "$journald_config_dir"
else
  pass "journald migration test skipped (jq unavailable)"
fi

# YAML remains the runtime format after a jq-based patch and Xray validation.
if command -v jq >/dev/null 2>&1 && command -v yq >/dev/null 2>&1; then
  yaml_patch_dir="$(mktemp -d)"
  if (
    xray_config_path="$yaml_patch_dir/nokey.yaml"
    printf '%s\n' 'log:' '  loglevel: error' 'inbounds: []' > "$xray_config_path"
    resolve_jq_config_source
    jq '.log.loglevel = "warning"' "$patch_jq_source" > "$yaml_patch_dir/staged.json"
    xray() { [[ "$*" == *"-format yaml"* ]]; }
    restart_xray_service() { :; }
    commit_xray_config "$yaml_patch_dir/staged.json" >/dev/null
    [[ "$(yq -r '.log.loglevel' "$xray_config_path")" == "warning" ]]
    [[ "$(head -n 1 "$xray_config_path")" == "log:" ]]
    rm -f "$patch_cleanup"
  ); then
    pass "YAML patch validates and remains YAML"
  else
    fail "YAML patch should preserve runtime format"
  fi
  rm -rf "$yaml_patch_dir"
else
  pass "YAML patch test skipped (jq or yq unavailable)"
fi

# Protocol flags (--vless / --ss / --hy2), conflicts, help, dry-run, VLESS-only/SS-only/Hy2-only outputs, and real PTY tests.
if (
  arg_count=0; vless_enabled=1; ss_enabled=0; hy2_enabled=0; arg_vless_set=0; arg_ss_set=0; arg_hy2_set=0
  arg_port_set=0; arg_domain_set=0; arg_uuid_set=0; arg_shortid_set=0; arg_mldsa_set=0; arg_mldsa65seed_set=0; arg_mldsa65verify_set=0; caddy_mode=0
  parse_args --vless
  [[ "$vless_enabled" -eq 1 && "$arg_vless_set" -eq 1 && "$ss_enabled" -eq 0 && "$hy2_enabled" -eq 0 ]]
) && (
  arg_count=0; vless_enabled=1; ss_enabled=0; hy2_enabled=0; arg_vless_set=0; arg_ss_set=0; arg_hy2_set=0
  arg_port_set=0; arg_domain_set=0; arg_uuid_set=0; arg_shortid_set=0; arg_mldsa_set=0; arg_mldsa65seed_set=0; arg_mldsa65verify_set=0; caddy_mode=0
  parse_args --ss
  [[ "$vless_enabled" -eq 0 && "$ss_enabled" -eq 1 && "$arg_ss_set" -eq 1 && "$hy2_enabled" -eq 0 ]]
) && (
  arg_count=0; vless_enabled=1; ss_enabled=0; hy2_enabled=0; arg_vless_set=0; arg_ss_set=0; arg_hy2_set=0
  arg_port_set=0; arg_domain_set=0; arg_uuid_set=0; arg_shortid_set=0; arg_mldsa_set=0; arg_mldsa65seed_set=0; arg_mldsa65verify_set=0; caddy_mode=0
  parse_args --hy2 --domain=www.nvidia.com
  [[ "$vless_enabled" -eq 0 && "$ss_enabled" -eq 0 && "$hy2_enabled" -eq 1 && "$domain" == "www.nvidia.com" ]]
) && (
  arg_count=0; vless_enabled=1; ss_enabled=0; hy2_enabled=0; arg_vless_set=0; arg_ss_set=0; arg_hy2_set=0
  arg_port_set=0; arg_domain_set=0; arg_uuid_set=0; arg_shortid_set=0; arg_mldsa_set=0; arg_mldsa65seed_set=0; arg_mldsa65verify_set=0; caddy_mode=0
  parse_args --ss --hy2
  [[ "$vless_enabled" -eq 0 && "$ss_enabled" -eq 1 && "$hy2_enabled" -eq 1 ]]
) && (
  arg_count=0; vless_enabled=1; ss_enabled=0; hy2_enabled=0; arg_vless_set=0; arg_ss_set=0; arg_hy2_set=0; port=""; arg_port_set=0
  arg_domain_set=0; arg_uuid_set=0; arg_shortid_set=0; arg_mldsa_set=0; arg_mldsa65seed_set=0; arg_mldsa65verify_set=0; caddy_mode=0
  parse_args --vless --ss --hy2 --port=8443
  [[ "$vless_enabled" -eq 1 && "$ss_enabled" -eq 1 && "$hy2_enabled" -eq 1 && "$port" == "8443" ]]
); then
  pass "parse_args accepts --vless, --ss, and --hy2 flags"
else
  fail "parse_args should support --vless, --ss, --hy2, and combinations"
fi

if (arg_count=0; parse_args --keepconfig --vless >/dev/null 2>&1) \
   || (arg_count=0; parse_args --keepconfig --ss >/dev/null 2>&1) \
   || (arg_count=0; parse_args --keepconfig --hy2 >/dev/null 2>&1) \
   || (arg_count=0; parse_args --addsocks --vless >/dev/null 2>&1) \
   || (arg_count=0; parse_args --addsocks --ss >/dev/null 2>&1) \
   || (arg_count=0; parse_args --add-limiter --hy2 >/dev/null 2>&1) \
   || (arg_count=0; parse_args --change-sni --ss >/dev/null 2>&1) \
   || (arg_count=0; arg_port_set=0; parse_args --ss --port=8443 >/dev/null 2>&1) \
   || (arg_count=0; arg_uuid_set=0; parse_args --hy2 --uuid=abc >/dev/null 2>&1) \
   || (arg_count=0; arg_domain_set=0; parse_args --ss --domain=example.com >/dev/null 2>&1); then
  fail "protocol flags should enforce keepconfig, patch-mode, and VLESS-option conflicts"
else
  pass "--vless/--ss/--hy2 conflict checks"
fi

help_out="$(show_help 0 2>&1 || true)"
if grep -q -- '--vless' <<< "$help_out" \
   && grep -q -- '--ss' <<< "$help_out" \
   && grep -q -- '--hy2' <<< "$help_out" \
   && grep -q -- '--yes' <<< "$help_out" \
   && grep -q -- '--non-interactive' <<< "$help_out"; then
  pass "show_help documents --vless, --ss, --hy2, --yes, and --non-interactive"
else
  fail "show_help should list --vless, --ss, --hy2, --yes, and --non-interactive"
fi

if (
  arg_count=0; non_interactive=0; parse_args -y
  [[ "$non_interactive" -eq 1 ]]
) && (
  arg_count=0; non_interactive=0; parse_args --yes
  [[ "$non_interactive" -eq 1 ]]
) && (
  arg_count=0; non_interactive=0; parse_args --non-interactive
  [[ "$non_interactive" -eq 1 ]]
) && (
  arg_count=0; non_interactive=0; keepconfig=0; arg_port_set=0; arg_vless_set=0; arg_ss_set=0; arg_hy2_set=0; addsocks_mode=0
  parse_args --keepconfig --yes
  [[ "$non_interactive" -eq 1 && "$keepconfig" -eq 1 ]]
) && (
  arg_count=0; non_interactive=0; vless_enabled=1; ss_enabled=0; arg_vless_set=0; arg_ss_set=0; arg_hy2_set=0
  arg_port_set=0; arg_domain_set=0; arg_uuid_set=0; arg_shortid_set=0; arg_mldsa_set=0; arg_mldsa65seed_set=0; arg_mldsa65verify_set=0; caddy_mode=0
  parse_args --ss --non-interactive
  [[ "$non_interactive" -eq 1 && "$vless_enabled" -eq 0 && "$ss_enabled" -eq 1 ]]
); then
  pass "parse_args accepts -y, --yes, and --non-interactive"
else
  fail "parse_args should accept -y, --yes, and --non-interactive"
fi

if (
  ID="debian"; ID_LIKE="debian"; keepconfig=0
  vless_enabled=1; arg_vless_set=0; ss_enabled=0; hy2_enabled=0; arg_ss_set=0; arg_hy2_set=0; non_interactive=0
  out_default="$(dry_run_preview 2>&1 || true)"
  grep -q 'VLESS REALITY' <<< "$out_default"
  grep -q 'prompt for Shadowsocks and Hysteria2' <<< "$out_default"
  ! grep -q 'Would add SS 2022' <<< "$out_default"
  ! grep -q 'Would add Hysteria2' <<< "$out_default"

  vless_enabled=1; arg_vless_set=0; ss_enabled=0; hy2_enabled=0; arg_ss_set=0; arg_hy2_set=0; non_interactive=1
  out_nonint="$(dry_run_preview 2>&1 || true)"
  grep -q 'Non-interactive mode' <<< "$out_nonint"
  ! grep -q 'prompt for Shadowsocks and Hysteria2' <<< "$out_nonint"
  ! grep -q 'Would add SS 2022' <<< "$out_nonint"
  ! grep -q 'Would add Hysteria2' <<< "$out_nonint"

  vless_enabled=1; arg_vless_set=1; ss_enabled=0; arg_ss_set=0; hy2_enabled=0; arg_hy2_set=0; non_interactive=0
  out_vless="$(dry_run_preview 2>&1 || true)"
  grep -q 'Would add VLESS REALITY inbound' <<< "$out_vless"
  ! grep -q 'Would add SS 2022' <<< "$out_vless"
  ! grep -q 'Would add Hysteria2' <<< "$out_vless"
  ! grep -q 'prompt for Shadowsocks and Hysteria2' <<< "$out_vless"

  vless_enabled=0; arg_vless_set=0; ss_enabled=1; arg_ss_set=1; hy2_enabled=0; arg_hy2_set=0; non_interactive=0
  out_ss="$(dry_run_preview 2>&1 || true)"
  ! grep -q 'Would add VLESS REALITY inbound' <<< "$out_ss"
  grep -q 'Would add SS 2022' <<< "$out_ss"
  ! grep -q 'Would add Hysteria2' <<< "$out_ss"
  ! grep -q 'prompt for Shadowsocks and Hysteria2' <<< "$out_ss"

  vless_enabled=0; arg_vless_set=0; ss_enabled=0; arg_ss_set=0; hy2_enabled=1; arg_hy2_set=1; non_interactive=0
  out_hy2="$(dry_run_preview 2>&1 || true)"
  ! grep -q 'Would add VLESS REALITY inbound' <<< "$out_hy2"
  ! grep -q 'Would add SS 2022' <<< "$out_hy2"
  grep -q 'Would add Hysteria2' <<< "$out_hy2"
  ! grep -q 'prompt for Shadowsocks and Hysteria2' <<< "$out_hy2"

  vless_enabled=1; arg_vless_set=1; ss_enabled=1; arg_ss_set=1; hy2_enabled=1; arg_hy2_set=1; non_interactive=1
  out_all="$(dry_run_preview 2>&1 || true)"
  grep -q 'Would add VLESS REALITY inbound' <<< "$out_all"
  grep -q 'Would add SS 2022' <<< "$out_all"
  grep -q 'Would add Hysteria2' <<< "$out_all"
  grep -q 'Non-interactive mode' <<< "$out_all"
  ! grep -q 'prompt for Shadowsocks and Hysteria2' <<< "$out_all"
); then
  pass "dry-run preview reflects VLESS-only default, --vless/--ss/--hy2, and --non-interactive"
else
  fail "dry_run_preview should reflect default prompt vs --vless/--ss/--hy2/--non-interactive flags"
fi

quota_forward_dir="$(mktemp -d)"
if (
  cd "$quota_forward_dir" || exit 1
  xray_config_path="$quota_forward_dir/nokey.yaml"
  check_root() { :; }
  init_output_files() { :; }
  begin_share_output() { :; }
  show_banner() { :; }
  install_dependencies() { :; }
  require_xray_yaml_tool() { :; }
  detect_network_interfaces() { :; }
  detect_egress_network() { :; }
  install_xray() { :; }
  configure_xray() { :; }
  enable_bbr() { :; }
  add_alias_if_missing() { :; }
  output_results() { :; }
  commit_share_output() { :; }
  egress_ipv4_available=1
  egress_ipv6_available=0
  arg_count=0
  menu_mode=0
  default_route_mode=0
  remove_mode=0
  realm_mode=0
  realm_only=0
  keepconfig=0
  add_limiter_mode=0
  change_sni_mode=0
  addsocks_mode=0
  dry_run=0
  non_interactive=0
  arg_vless_set=0
  arg_ss_set=0
  arg_hy2_set=0
  : > "$quota_forward_dir/os-release"
  run_feature_script() { printf '%s\n' "$*" > "$quota_forward_dir/quota-call"; }
  eval "$(declare -f main | sed "s@/etc/os-release@$quota_forward_dir/os-release@g")"
  main --yes >/dev/null
  grep -q -- '--skip-if-unlimited --yes' "$quota_forward_dir/quota-call"
); then
  pass "main forwards --yes to nokey-quota.sh when non-interactive"
else
  fail "main should forward --yes to nokey-quota.sh in non-interactive mode"
fi
rm -rf "$quota_forward_dir"

vless_only_dir="$(mktemp -d)"
if (
  cd "$vless_only_dir" || exit 1
  xray_config_path="$vless_only_dir/nokey.yaml"
  egress_ipv4_available=1
  egress_ipv6_available=0
  default_route_choice=4
  netstack=4
  ip="198.51.100.10"
  IPv4="198.51.100.10"
  IPv6=""
  port=443
  domain="example.com"
  reality_dest_port=443
  uuid="test-uuid"
  private_key="test-private-key"
  public_key="test-public-key"
  shortid="abcd1234"
  current_hostname="testhost"
  mldsa_enabled=0
  addsocks_mode=0
  vless_enabled=1
  ss_enabled=0
  hy2_enabled=0
  arg_vless_set=0
  arg_ss_set=0
  arg_hy2_set=0
  initialize_variables() { :; }
  generate_crypto() { :; }
  prompt_optional_protocol() { return 1; }
  xray() { return 0; }
  restart_xray_service() { :; }
  check_service_status() { :; }
  print_service_commands() { :; }
  prepare_node_identity() { :; }
  configure_xray >/dev/null
  [[ -z "$ss_inbound_json" && -z "$ss_aes_inbound_json" && -z "$hy2_inbound_json" ]] || exit 1
  if command -v jq >/dev/null 2>&1 && command -v yq >/dev/null 2>&1; then
    yq -o=json '.' "$xray_config_path" | jq -e '.inbounds | length == 1 and .[0].protocol == "vless"' >/dev/null || exit 1
  else
    grep -q 'protocol: vless' "$xray_config_path" || exit 1
    ! grep -q 'protocol: shadowsocks' "$xray_config_path" || exit 1
    ! grep -q 'protocol: hysteria' "$xray_config_path" || exit 1
  fi
  out_text="$(output_results 2>&1)"
  grep -q 'TCP 443 (VLESS REALITY)' <<< "$out_text" || exit 1
  ! grep -q 'UDP:' <<< "$out_text" || exit 1
  ! grep -q 'SS 连接不可' <<< "$out_text" || exit 1
  grep -q 'vless://test-uuid@198.51.100.10:443' "$URL_FILE" || exit 1
  ! grep -Eq '^ss://' "$URL_FILE" || exit 1
  ! grep -Eq '^hysteria2://' "$URL_FILE" || exit 1
); then
  pass "default fresh configure_xray installs VLESS only"
else
  fail "default fresh configure_xray should install VLESS only and omit SS/Hysteria2"
fi
rm -rf "$vless_only_dir"

no_vless_output_dir="$(mktemp -d)"
if (
  cd "$no_vless_output_dir" || exit 1
  egress_ipv4_available=1; egress_ipv6_available=0; default_route_choice=4
  netstack=4; ip="198.51.100.10"; IPv4="198.51.100.10"; IPv6=""
  current_hostname="testhost"; mldsa_enabled=0; addsocks_mode=0; realm_only=0; realm_mode=0
  is_tcp_port_unused() { return 0; }
  is_udp_port_unused() { return 0; }
  check_service_status() { :; }
  print_service_commands() { :; }
  prepare_node_identity() { :; }
  xray() {
    if [[ "${1:-}" == "tls" && "${2:-}" == "cert" ]]; then
      printf '%s\n' '{"certificate":["-----BEGIN CERTIFICATE-----","ZmFrZS1jZXJ0","-----END CERTIFICATE-----"],"key":["-----BEGIN RSA PRIVATE KEY-----","ZmFrZS1rZXk=","-----END RSA PRIVATE KEY-----"]}'
    elif [[ "${1:-}" == "tls" && "${2:-}" == "hash" ]]; then
      printf '%s\n' 'Leaf SHA256:  0123456789abcdef0123456789abcdef0123456789abcdef0123456789abcdef'
    else
      return 0
    fi
  }

  # SS-only output omits VLESS links, VLESS header, and VLESS firewall port.
  : > "$URL_FILE"
  vless_enabled=0; ss_enabled=1; hy2_enabled=0; port=""; uuid=""; hy2_inbound_json=""; hy2_port=""
  prepare_default_shadowsocks_inbound >/dev/null
  ss_out="$(output_results 2>&1)"
  ! grep -q 'VLESS REALITY' <<< "$ss_out" || exit 1
  grep -q "TCP/UDP ${ss_port} (Shadowsocks 2022)" <<< "$ss_out" || exit 1
  grep -q 'SS 连接不可' <<< "$ss_out" || exit 1
  grep -Eq '^ss://' "$URL_FILE" || exit 1
  ! grep -Eq '^vless://' "$URL_FILE" || exit 1
  ! grep -Eq '^hysteria2://' "$URL_FILE" || exit 1

  # Hy2-only output omits VLESS/SS and only lists UDP in firewall ports.
  : > "$URL_FILE"
  vless_enabled=0; ss_enabled=0; hy2_enabled=1; port=""; uuid=""; domain="www.nvidia.com"
  ss_inbound_json=""; ss_aes_inbound_json=""; ss_port=""; ss_aes_port=""
  prepare_default_hysteria2_inbound >/dev/null
  hy2_out="$(output_results 2>&1)"
  ! grep -q 'VLESS REALITY' <<< "$hy2_out" || exit 1
  ! grep -q 'TCP:' <<< "$hy2_out" || exit 1
  grep -q "UDP ${hy2_port} (Hysteria2)" <<< "$hy2_out" || exit 1
  grep -q "UDP: ${hy2_port}" <<< "$hy2_out" || exit 1
  grep -Eq '^hysteria2://' "$URL_FILE" || exit 1
  ! grep -Eq '^vless://' "$URL_FILE" || exit 1
  ! grep -Eq '^ss://' "$URL_FILE" || exit 1
); then
  pass "SS-only and Hy2-only outputs omit VLESS links and firewall ports"
else
  fail "SS-only and Hy2-only output_results should omit VLESS links, headers, and TCP 443"
fi
rm -rf "$no_vless_output_dir"

if command -v jq >/dev/null 2>&1 && command -v yq >/dev/null 2>&1; then
  flags_yaml_dir="$(mktemp -d)"
  if (
    cd "$flags_yaml_dir" || exit 1
    require_xray_yaml_tool() { xray_yaml_tool_path="$(command -v yq)"; }
    egress_ipv4_available=1
    egress_ipv6_available=0
    default_route_choice=4
    netstack=4
    ip="198.51.100.10"
    IPv4="198.51.100.10"
    IPv6=""
    port=443
    domain="example.com"
    reality_dest_port=443
    uuid="test-uuid"
    private_key="test-private-key"
    public_key="test-public-key"
    shortid="abcd1234"
    mldsa_enabled=0
    addsocks_mode=0
    initialize_variables() { :; }
    generate_crypto() { :; }
    is_tcp_port_unused() { return 0; }
    is_udp_port_unused() { return 0; }
    prompt_optional_protocol() { return 99; }
    restart_xray_service() { :; }
    xray() {
      if [[ "${1:-}" == "tls" && "${2:-}" == "cert" ]]; then
        printf '%s\n' '{"certificate":["-----BEGIN CERTIFICATE-----","ZmFrZS1jZXJ0","-----END CERTIFICATE-----"],"key":["-----BEGIN RSA PRIVATE KEY-----","ZmFrZS1rZXk=","-----END RSA PRIVATE KEY-----"]}'
      elif [[ "${1:-}" == "tls" && "${2:-}" == "hash" ]]; then
        printf '%s\n' 'Leaf SHA256:  0123456789abcdef0123456789abcdef0123456789abcdef0123456789abcdef'
      else
        return 0
      fi
    }

    xray_config_path="$flags_yaml_dir/vless-only.yaml"
    vless_enabled=1; arg_vless_set=1; ss_enabled=0; arg_ss_set=0; hy2_enabled=0; arg_hy2_set=0
    configure_xray >/dev/null
    yq -o=json '.' "$xray_config_path" | jq -e '.inbounds | length == 1 and (map(.protocol) == ["vless"])' >/dev/null || exit 1

    xray_config_path="$flags_yaml_dir/ss-only.yaml"
    vless_enabled=0; arg_vless_set=0; ss_enabled=1; arg_ss_set=1; hy2_enabled=0; arg_hy2_set=0
    configure_xray >/dev/null
    yq -o=json '.' "$xray_config_path" | jq -e '.inbounds | length == 2 and (map(.protocol) == ["shadowsocks","shadowsocks"])' >/dev/null || exit 1

    xray_config_path="$flags_yaml_dir/hy2-only.yaml"
    vless_enabled=0; arg_vless_set=0; ss_enabled=0; arg_ss_set=0; hy2_enabled=1; arg_hy2_set=1
    configure_xray >/dev/null
    yq -o=json '.' "$xray_config_path" | jq -e '.inbounds | length == 1 and (map(.protocol) == ["hysteria"])' >/dev/null || exit 1

    xray_config_path="$flags_yaml_dir/ss-hy2.yaml"
    vless_enabled=0; arg_vless_set=0; ss_enabled=1; arg_ss_set=1; hy2_enabled=1; arg_hy2_set=1
    configure_xray >/dev/null
    yq -o=json '.' "$xray_config_path" | jq -e '.inbounds | length == 3 and (map(.protocol) == ["shadowsocks","shadowsocks","hysteria"])' >/dev/null || exit 1

    xray_config_path="$flags_yaml_dir/vless-ss.yaml"
    port=443; uuid="test-uuid"; private_key="test-private-key"; public_key="test-public-key"; shortid="abcd1234"
    vless_enabled=1; arg_vless_set=1; ss_enabled=1; arg_ss_set=1; hy2_enabled=0; arg_hy2_set=0
    configure_xray >/dev/null
    yq -o=json '.' "$xray_config_path" | jq -e '.inbounds | length == 3 and (map(.protocol) == ["vless","shadowsocks","shadowsocks"])' >/dev/null || exit 1

    xray_config_path="$flags_yaml_dir/vless-hy2.yaml"
    vless_enabled=1; arg_vless_set=1; ss_enabled=0; arg_ss_set=0; hy2_enabled=1; arg_hy2_set=1
    configure_xray >/dev/null
    yq -o=json '.' "$xray_config_path" | jq -e '.inbounds | length == 2 and (map(.protocol) == ["vless","hysteria"])' >/dev/null || exit 1

    xray_config_path="$flags_yaml_dir/all.yaml"
    vless_enabled=1; arg_vless_set=1; ss_enabled=1; arg_ss_set=1; hy2_enabled=1; arg_hy2_set=1
    configure_xray >/dev/null
    yq -o=json '.' "$xray_config_path" | jq -e '.inbounds | length == 4 and (map(.protocol) == ["vless","shadowsocks","shadowsocks","hysteria"])' >/dev/null || exit 1
  ); then
    pass "--vless, --ss, and --hy2 flags produce exact YAML inbound combinations"
  else
    fail "--vless/--ss/--hy2 flags should produce exact YAML inbound combinations"
  fi
  rm -rf "$flags_yaml_dir"
fi

if command -v python3 >/dev/null 2>&1; then
  python3 "$SCRIPT_DIR/test_optional_protocols.py" || fail "optional SS/Hysteria2 PTY prompt tests"
fi

# Test: per-service port CLI flags and 40000-60000 random range
if (
  set -e
  (
    arg_count=0
    parse_args --ss-port=45001 --ss-aes-port=45002 --hy2-port=45003 --socks-port=45004
    [[ "$arg_ss_port" == "45001" && "$arg_ss_aes_port" == "45002" && "$arg_hy2_port" == "45003" && "$arg_socks_port" == "45004" ]]
  )
  (
    arg_count=0
    parse_args --addsocks --socks-port=45005
    [[ "$addsocks_mode" -eq 1 && "$arg_socks_port" == "45005" ]]
  )
  is_tcp_port_unused() { return 0; }
  is_udp_port_unused() { return 0; }
  select_random_unused_port ""
  [[ "$random_unused_port" -ge 40000 && "$random_unused_port" -le 60000 ]]
  select_random_unused_udp_port ""
  [[ "$random_unused_port" -ge 40000 && "$random_unused_port" -le 60000 ]]
); then
  pass "per-service port flags and 40000-60000 random range"
else
  fail "per-service port flags or 40000-60000 random range failed"
fi

echo "All tests passed."
