#!/bin/bash
# shellcheck disable=SC2034,SC2154,SC2317,SC2329
set -euo pipefail

quota_test_dir="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
# shellcheck source=/dev/null
source "$quota_test_dir/../nokey-quota.sh"

fixture_dir="$(mktemp -d)"
trap 'rm -rf "$fixture_dir"' EXIT
trap 'printf "FAIL: quota test at line %s\n" "$LINENO" >&2' ERR

# Quiet UI/log helpers during offline unit/module tests.
log_info() { :; }
info() { :; }
warn() { :; }
error() { :; }
success() { :; }
display_result() { printf '%s\n' "$*"; }

# --- 1. compute_period_id (month-end clamping, leap years, missed-day catch-up) ---
[[ "$(compute_period_id 1 2026-12-24)" == "2026-12-01" ]]
[[ "$(compute_period_id 15 2026-12-24)" == "2026-12-15" ]]
[[ "$(compute_period_id 25 2026-12-24)" == "2026-11-25" ]]
[[ "$(compute_period_id 15 2026-01-10)" == "2025-12-15" ]]
# Month-end clamping: 31st in February (non-leap 2026 -> 28, leap 2024 -> 29) and April (30)
[[ "$(compute_period_id 31 2026-02-28)" == "2026-02-28" ]]
[[ "$(compute_period_id 31 2026-02-27)" == "2026-01-31" ]]
[[ "$(compute_period_id 31 2024-02-29)" == "2024-02-29" ]]
[[ "$(compute_period_id 31 2024-02-28)" == "2024-01-31" ]]
[[ "$(compute_period_id 31 2026-04-30)" == "2026-04-30" ]]
[[ "$(compute_period_id 31 2026-05-01)" == "2026-04-30" ]]

# --- 2. parse_stats_deltas (ignores api and unmanaged tags, handles empty) ---
managed='["nokey-reality","nokey-shadowsocks-ipv6","nokey-hysteria2"]'
[[ "$(parse_stats_deltas '' "$managed")" == "0 0" ]]
[[ "$(parse_stats_deltas '{}' "$managed")" == "0 0" ]]
sample_stats='{
  "stat": [
    {"name": "inbound>>>nokey-reality>>>traffic>>>uplink", "value": "100"},
    {"name": "inbound>>>nokey-reality>>>traffic>>>downlink", "value": 250},
    {"name": "inbound>>>nokey-hysteria2>>>traffic>>>uplink", "value": 50},
    {"name": "inbound>>>api>>>traffic>>>uplink", "value": 99999},
    {"name": "inbound>>>other-inbound>>>traffic>>>downlink", "value": 88888}
  ]
}'
[[ "$(parse_stats_deltas "$sample_stats" "$managed")" == "150 250" ]]

# --- 3. Non-interactive defaults & Enter-for-default helper ---
quota_non_interactive=1
[[ "$(prompt_with_default "Limit" "$QUOTA_DEFAULT_LIMIT_GB")" == "0" ]]
[[ "$QUOTA_DEFAULT_RESET_DAY" == "$((10#$(date +%d)))" ]]
[[ "$(prompt_with_default "Reset" "$QUOTA_DEFAULT_RESET_DAY")" == "$((10#$(date +%d)))" ]]
[[ "$(prompt_with_default "Interval" "$QUOTA_DEFAULT_INTERVAL")" == "5" ]]

# --- 4. Validation helpers ---
validate_limit_gb 0
validate_limit_gb 100
validate_limit_gb 1.5
! validate_limit_gb -1
! validate_limit_gb abc
validate_reset_day 1
validate_reset_day 31
! validate_reset_day 0
! validate_reset_day 32
validate_interval 5
! validate_interval 0
! validate_interval 60

# --- 5. End-to-end tick: restart persistence, disable on exceed, reset restore ---
cfg_json="$fixture_dir/config.json"
state_json="$fixture_dir/quota.json"
events_log="$fixture_dir/events.log"
: > "$events_log"

cat > "$cfg_json" <<'EOF'
{
  "inbounds": [
    { "tag": "nokey-reality", "port": 443, "protocol": "vless", "settings": {} },
    { "tag": "nokey-shadowsocks-ipv6", "port": 20001, "protocol": "shadowsocks", "settings": {} },
    { "tag": "api", "port": 10085, "protocol": "dokodemo-door", "settings": {} }
  ],
  "outbounds": [ { "tag": "direct", "protocol": "freedom" } ]
}
EOF

# Stub xray binary calls (never run real xray in unit tests).
fake_stats_reply=""
xray_api_statsquery() {
    printf '%s\n' "$fake_stats_reply"
}
xray_api_remove_inbound() {
    printf 'rmi:%s\n' "$2" >> "$events_log"
}
xray_api_add_inbound() {
    local tag=""
    tag="$(jq -r '.tag' <<< "$2")"
    printf 'adi:%s\n' "$tag" >> "$events_log"
}
write_config_from_json() {
    atomic_write_json "$1" "$2"
}
restart_matching_xray_service() {
    printf 'restart:%s\n' "$1" >> "$events_log"
}

quota_config_path="$cfg_json"
quota_state_path="$state_json"

today_period="$(compute_period_id 1)"
cat > "$state_json" <<EOF
{
  "version": 1,
  "enabled": true,
  "api_addr": "127.0.0.1:10085",
  "limit_bytes": 1000,
  "reset_day": 1,
  "interval_minutes": 5,
  "period_id": "$today_period",
  "used_up": 0,
  "used_down": 0,
  "disabled": false,
  "managed_tags": ["nokey-reality", "nokey-shadowsocks-ipv6"],
  "disabled_inbounds": []
}
EOF

# Tick 1: 300 up + 200 down = 500 (under limit 1000)
fake_stats_reply='{"stat":[{"name":"inbound>>>nokey-reality>>>traffic>>>uplink","value":300},{"name":"inbound>>>nokey-shadowsocks-ipv6>>>traffic>>>downlink","value":200}]}'
quota_cmd_tick
[[ "$(jq -r '.used_up' "$state_json")" == "300" ]]
[[ "$(jq -r '.used_down' "$state_json")" == "200" ]]
[[ "$(jq -r '.disabled' "$state_json")" == "false" ]]

# Simulate Xray restart: counters drop to smaller deltas (400 up + 200 down).
# Total persisted should be 500 + 600 = 1100 >= 1000 -> auto-disable!
fake_stats_reply='{"stat":[{"name":"inbound>>>nokey-reality>>>traffic>>>uplink","value":400},{"name":"inbound>>>nokey-shadowsocks-ipv6>>>traffic>>>downlink","value":200}]}'
quota_cmd_tick
[[ "$(jq -r '.used_up' "$state_json")" == "700" ]]
[[ "$(jq -r '.used_down' "$state_json")" == "400" ]]
[[ "$(jq -r '.disabled' "$state_json")" == "true" ]]
[[ "$(jq '.disabled_inbounds | length' "$state_json")" == "2" ]]
# Managed inbounds removed from config, api inbound kept.
[[ "$(jq '[.inbounds[].tag] | sort | join(",")' "$cfg_json")" == '"api"' ]]
grep -q '^rmi:nokey-reality$' "$events_log"
grep -q '^rmi:nokey-shadowsocks-ipv6$' "$events_log"

# Simulate monthly rollover by rewinding period_id to an older cycle.
tmp_state="$(jq '.period_id = "2020-01-01"' "$state_json")"
atomic_write_json "$state_json" "$tmp_state"
fake_stats_reply='{}'
quota_cmd_tick
[[ "$(jq -r '.period_id' "$state_json")" == "$today_period" ]]
[[ "$(jq -r '.used_up' "$state_json")" == "0" ]]
[[ "$(jq -r '.used_down' "$state_json")" == "0" ]]
[[ "$(jq -r '.disabled' "$state_json")" == "false" ]]
[[ "$(jq '.disabled_inbounds | length' "$state_json")" == "0" ]]
[[ "$(jq '[.inbounds[].tag] | sort | join(",")' "$cfg_json")" == '"api,nokey-reality,nokey-shadowsocks-ipv6"' ]]
grep -q '^adi:nokey-reality$' "$events_log"
grep -q '^adi:nokey-shadowsocks-ipv6$' "$events_log"

# --- 6. ensure_api_and_tags_in_config adds tag to untagged inbounds[0] + api/stats/policy ---
untagged_cfg="$fixture_dir/untagged.json"
cat > "$untagged_cfg" <<'EOF'
{
  "inbounds": [
    { "port": 443, "protocol": "vless", "settings": {} },
    { "tag": "nokey-hysteria2", "port": 25000, "protocol": "hysteria", "settings": {} }
  ]
}
EOF
ensure_api_and_tags_in_config "$untagged_cfg" 10085
[[ "$quota_config_changed" -eq 1 ]]
[[ "$(jq -r '.inbounds[0].tag' "$untagged_cfg")" == "nokey-reality" ]]
[[ "$(jq -r '.api.listen' "$untagged_cfg")" == "127.0.0.1:10085" ]]
[[ "$(jq -r '.policy.system.statsInboundUplink' "$untagged_cfg")" == "true" ]]
[[ "$(jq -r '.policy.system.statsInboundDownlink' "$untagged_cfg")" == "true" ]]
# Running again is idempotent.
ensure_api_and_tags_in_config "$untagged_cfg" 10085
[[ "$quota_config_changed" -eq 0 ]]

# --- 7. nokey.sh generated YAML includes nokey-reality tag & invokes nokey-quota.sh ---
[[ "$REALITY_TAG" == "nokey-reality" ]]
grep -q 'tag: \${REALITY_TAG}' "$quota_test_dir/../nokey.sh"
grep -q 'run_feature_script nokey-quota.sh enable' "$quota_test_dir/../nokey.sh"

# --- 8. --skip-if-unlimited skips cleanly when limit is 0 ---
quota_parse_args enable --limit-gb=0 --skip-if-unlimited --config="$fixture_dir/nonexistent.yaml" --state="$fixture_dir/nonexistent-state.json" -y
quota_cmd_enable
[[ ! -f "$fixture_dir/nonexistent-state.json" ]]

printf 'PASS: tests/test_quota.sh\n'
