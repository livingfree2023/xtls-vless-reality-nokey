#!/bin/bash
# shellcheck disable=SC2154

# Single-user monthly traffic quota manager using Xray's built-in StatsService
# and HandlerService API with delta (-reset) ledger persistence.

readonly QUOTA_VERSION="1.0.0"
readonly QUOTA_DEFAULT_CONFIG="/usr/local/etc/nokey/nokey.yaml"
readonly QUOTA_DEFAULT_STATE="/usr/local/etc/nokey/quota.json"
readonly QUOTA_DEFAULT_API_PORT=10085
readonly QUOTA_DEFAULT_LIMIT_GB=0
QUOTA_DEFAULT_RESET_DAY="$((10#$(date +%d)))"
readonly QUOTA_DEFAULT_RESET_DAY
readonly QUOTA_DEFAULT_INTERVAL=5
readonly QUOTA_CRON_MARKER="# nokey-quota"
readonly QUOTA_CRON_FILE="/etc/cron.d/nokey-quota"
readonly QUOTA_ALPINE_CRONTAB="/etc/crontabs/root"
readonly QUOTA_INSTALLED_SCRIPT="/usr/local/bin/nokey-quota.sh"
readonly QUOTA_SCRIPT_URL="https://raw.githubusercontent.com/livingfree2023/nokey/refs/heads/main/nokey-quota.sh"
readonly QUOTA_XRAY_BIN="xray"

quota_script_dir="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
if [[ -f "${quota_script_dir}/nokey-common.sh" ]]; then
    # shellcheck source=/dev/null
    . "${quota_script_dir}/nokey-common.sh"
else
    common_url="${NOKEY_COMMON_URL:-https://raw.githubusercontent.com/livingfree2023/nokey/refs/heads/main/nokey-common.sh}"
    if ! command -v curl >/dev/null 2>&1; then
        echo "curl is required to load nokey-common.sh" >&2
        exit 1
    fi
    # shellcheck source=/dev/null
    . <(curl -fsSL "$common_url")
fi

quota_command=""
quota_config_path="$QUOTA_DEFAULT_CONFIG"
quota_state_path="$QUOTA_DEFAULT_STATE"
quota_limit_gb=""
quota_reset_day=""
quota_interval=""
quota_api_port=""
quota_non_interactive=0
quota_skip_if_unlimited=0
quota_lock_dir=""
quota_lock_fd=""

quota_usage() {
    local code="${1:-0}"
    cat <<'EOF'
Usage: nokey-quota.sh <command> [options]

Commands:
  enable    Enable Xray API stats, initialize quota.json, and install 5-min cron
  set       Update monthly limit, reset day, or sampling interval
  status    Show current cycle usage, limit, reset day, and inbound state
  tick      Sample inbound traffic deltas (-reset), enforce limit, and reset cycle
  reset     Manually zero current usage and restore disabled inbounds
  disable   Remove cron job, restore disabled inbounds, and disable enforcement
  help      Show this help message

Options:
  --limit-gb=N      Monthly limit in GB (0 = unlimited, default: 0)
  --reset-day=D     Monthly reset day 1-31 (default: today's day of month)
  --interval=M      Cron sampling interval in minutes 1-59 (default: 5)
  --api-port=P      Localhost API port 1-65535 (default: 10085)
  --config=PATH     Xray config path (default: /usr/local/etc/nokey/nokey.yaml)
  --state=PATH      Quota state ledger path (default: /usr/local/etc/nokey/quota.json)
  -y, --yes, --non-interactive  Skip interactive prompts and use defaults
  --skip-if-unlimited  Exit without enabling API/cron when limit is 0
EOF
    return "$code"
}

quota_parse_args() {
    quota_command=""
    quota_config_path="$QUOTA_DEFAULT_CONFIG"
    quota_state_path="$QUOTA_DEFAULT_STATE"
    quota_limit_gb=""
    quota_reset_day=""
    quota_interval=""
    quota_api_port=""
    quota_non_interactive=0
    quota_skip_if_unlimited=0

    while [[ $# -gt 0 ]]; do
        case "$1" in
            enable|set|status|tick|reset|disable|help)
                if [[ -n "$quota_command" ]]; then
                    error "只能指定一个子命令 / Only one subcommand is allowed."
                    return 1
                fi
                quota_command="$1"
                ;;
            --limit-gb=*)
                quota_limit_gb="${1#--limit-gb=}"
                ;;
            --reset-day=*)
                quota_reset_day="${1#--reset-day=}"
                ;;
            --interval=*)
                quota_interval="${1#--interval=}"
                ;;
            --api-port=*)
                quota_api_port="${1#--api-port=}"
                ;;
            --config=*)
                quota_config_path="${1#--config=}"
                ;;
            --state=*)
                quota_state_path="${1#--state=}"
                ;;
            -y|--yes|--non-interactive)
                quota_non_interactive=1
                ;;
            --skip-if-unlimited)
                quota_skip_if_unlimited=1
                ;;
            -h|--help)
                quota_command="help"
                ;;
            *)
                error "未知参数 / Unknown argument: $1"
                quota_usage 1
                return 1
                ;;
        esac
        shift
    done

    if [[ -z "$quota_command" ]]; then
        quota_command="status"
    fi
    return 0
}

is_leap_year() {
    local year="$1"
    (( (year % 4 == 0 && year % 100 != 0) || year % 400 == 0 ))
}

days_in_month() {
    local year="$1" month="$2"
    case "$month" in
        1|3|5|7|8|10|12) printf '31\n' ;;
        4|6|9|11) printf '30\n' ;;
        2)
            if is_leap_year "$year"; then
                printf '29\n'
            else
                printf '28\n'
            fi
            ;;
        *) return 1 ;;
    esac
}

effective_reset_day() {
    local year="$1" month="$2" requested="$3" max_day=""
    max_day="$(days_in_month "$year" "$month")" || return 1
    if (( requested > max_day )); then
        printf '%s\n' "$max_day"
    else
        printf '%s\n' "$requested"
    fi
}

compute_period_id() {
    local reset_day="$1"
    local today="${2:-$(date +%Y-%m-%d)}"
    local year="" month="" day="" eff_day="" prev_year="" prev_month="" prev_eff_day=""

    if [[ ! "$today" =~ ^([0-9]{4})-([0-9]{2})-([0-9]{2})$ ]]; then
        error "无效日期格式 / Invalid date: $today"
        return 1
    fi
    year=$((10#${BASH_REMATCH[1]}))
    month=$((10#${BASH_REMATCH[2]}))
    day=$((10#${BASH_REMATCH[3]}))

    if ! [[ "$reset_day" =~ ^[0-9]+$ ]] || (( reset_day < 1 || reset_day > 31 )); then
        error "重置日必须在 1-31 之间 / Reset day must be between 1 and 31."
        return 1
    fi

    eff_day="$(effective_reset_day "$year" "$month" "$reset_day")" || return 1
    if (( day >= eff_day )); then
        printf '%04d-%02d-%02d\n' "$year" "$month" "$eff_day"
    else
        prev_year="$year"
        prev_month=$((month - 1))
        if (( prev_month < 1 )); then
            prev_month=12
            prev_year=$((year - 1))
        fi
        prev_eff_day="$(effective_reset_day "$prev_year" "$prev_month" "$reset_day")" || return 1
        printf '%04d-%02d-%02d\n' "$prev_year" "$prev_month" "$prev_eff_day"
    fi
}

validate_limit_gb() {
    local val="$1"
    [[ "$val" =~ ^[0-9]+([.][0-9]+)?$ ]]
}

gb_to_bytes() {
    local gb="$1"
    validate_limit_gb "$gb" || return 1
    awk -v g="$gb" 'BEGIN { printf "%.0f\n", g * 1073741824 }'
}

format_bytes() {
    local bytes="$1"
    awk -v b="$bytes" 'BEGIN {
        if (b >= 1099511627776) printf "%.2f TiB\n", b / 1099511627776;
        else if (b >= 1073741824) printf "%.2f GiB\n", b / 1073741824;
        else if (b >= 1048576) printf "%.2f MiB\n", b / 1048576;
        else if (b >= 1024) printf "%.2f KiB\n", b / 1024;
        else printf "%.0f B\n", b;
    }'
}

validate_reset_day() {
    local val="$1"
    [[ "$val" =~ ^[0-9]+$ ]] && (( val >= 1 && val <= 31 ))
}

validate_interval() {
    local val="$1"
    [[ "$val" =~ ^[0-9]+$ ]] && (( val >= 1 && val <= 59 ))
}

validate_port() {
    local val="$1"
    [[ "$val" =~ ^[0-9]+$ ]] && (( val >= 1 && val <= 65535 ))
}

prompt_with_default() {
    local label="$1"
    local default_val="$2"
    local entered=""

    if [[ "$quota_non_interactive" -eq 1 ]]; then
        printf '%s\n' "$default_val"
        return 0
    fi
    if { exec 3</dev/tty; } 2>/dev/null; then
        printf '%s [%s]: ' "$label" "$default_val" >&2
        IFS= read -r entered <&3 || entered=""
        exec 3<&-
    else
        printf '%s\n' "$default_val"
        return 0
    fi
    # Trim leading/trailing whitespace so spaces-only also takes the default.
    entered="$(printf '%s' "$entered" | awk '{$1=$1; print}')"
    if [[ -z "$entered" ]]; then
        printf '%s\n' "$default_val"
    else
        printf '%s\n' "$entered"
    fi
}

atomic_write_json() {
    local target="$1"
    local content="$2"
    local dir="" tmp=""

    dir="$(dirname "$target")"
    if [[ ! -d "$dir" ]]; then
        mkdir -p "$dir" || return 1
    fi
    if ! printf '%s\n' "$content" | jq -e . >/dev/null 2>&1; then
        error "拒绝写入无效 JSON 到 $target / Refusing to write invalid JSON to $target"
        return 1
    fi
    tmp="$(mktemp "${target}.tmp.XXXXXX")" || return 1
    if ! chmod 600 "$tmp" || ! printf '%s\n' "$content" | jq '.' > "$tmp" || ! mv -f "$tmp" "$target"; then
        rm -f "$tmp"
        return 1
    fi
    return 0
}

acquire_quota_lock() {
    local lock_file="${quota_state_path}.lock"
    local lock_dir=""
    lock_dir="$(dirname "$lock_file")"
    mkdir -p "$lock_dir" 2>/dev/null || return 1

    if command -v flock >/dev/null 2>&1; then
        exec 9>"$lock_file" || return 1
        if ! flock -n 9; then
            exec 9>&-
            return 2
        fi
        quota_lock_fd=9
        quota_lock_dir=""
        return 0
    fi

    # Fallback atomic lock directory for minimal BusyBox environments without flock.
    if ! mkdir "${lock_file}.d" 2>/dev/null; then
        return 2
    fi
    quota_lock_dir="${lock_file}.d"
    quota_lock_fd=""
    return 0
}

release_quota_lock() {
    if [[ -n "$quota_lock_fd" ]]; then
        eval "exec ${quota_lock_fd}>&-"
        quota_lock_fd=""
    fi
    if [[ -n "$quota_lock_dir" && -d "$quota_lock_dir" ]]; then
        rmdir "$quota_lock_dir" 2>/dev/null || true
        quota_lock_dir=""
    fi
}

read_config_as_json() {
    local cfg="$1"
    if [[ ! -f "$cfg" ]]; then
        error "缺少配置文件: $cfg / Missing config file: $cfg"
        return 1
    fi
    case "$cfg" in
        *.yaml|*.yml)
            require_xray_yaml_tool || return 1
            "$xray_yaml_tool_path" -o=json '.' "$cfg"
            ;;
        *)
            jq '.' "$cfg"
            ;;
    esac
}

write_config_from_json() {
    local cfg="$1"
    local json_content="$2"
    local stage_base="" stage="" backup="" cfg_dir="" cfg_format="json" orig_owner=""

    cfg_dir="$(dirname "$cfg")"
    mkdir -p "$cfg_dir" || return 1
    case "$cfg" in
        *.yaml|*.yml) cfg_format="yaml" ;;
        *) cfg_format="json" ;;
    esac

    # Xray 26.x validates config file extensions even when -format is supplied.
    stage_base="$(mktemp "${cfg}.quota.stage.XXXXXX")" || return 1
    chmod 600 "$stage_base" || { rm -f "$stage_base"; return 1; }
    stage="${stage_base}.${cfg_format}"
    mv -f "$stage_base" "$stage" || { rm -f "$stage_base"; return 1; }

    case "$cfg_format" in
        yaml)
            if ! require_xray_yaml_tool || ! printf '%s\n' "$json_content" | "$xray_yaml_tool_path" -p=json -o=yaml '.' - > "$stage"; then
                rm -f "$stage"
                return 1
            fi
            ;;
        *)
            if ! printf '%s\n' "$json_content" | jq '.' > "$stage"; then
                rm -f "$stage"
                return 1
            fi
            ;;
    esac

    if ! "$QUOTA_XRAY_BIN" run -test -format="$cfg_format" -c "$stage" >>"$LOG_FILE" 2>&1; then
        rm -f "$stage"
        error "Xray 配置校验失败，已放弃写入 / Xray config validation failed; aborting write."
        return 1
    fi

    if [[ -f "$cfg" ]]; then
        backup="${cfg}.quota.bak"
        if cp -f "$cfg" "$backup" 2>/dev/null; then
            chmod 600 "$backup" 2>/dev/null || true
        fi
        # Preserve original owner/group (e.g. nobody:root) so non-root Xray can read it.
        orig_owner="$(stat -c '%u:%g' "$cfg" 2>/dev/null || stat -f '%u:%g' "$cfg" 2>/dev/null || true)"
        if [[ -n "$orig_owner" ]]; then
            chown "$orig_owner" "$stage" 2>/dev/null || true
        fi
    fi

    if ! mv -f "$stage" "$cfg"; then
        rm -f "$stage"
        return 1
    fi
    return 0
}

parse_stats_deltas() {
    local stats_json="$1"
    local managed_tags_json="$2"

    if [[ -z "$stats_json" ]]; then
        printf '0 0\n'
        return 0
    fi

    jq -r --argjson tags "$managed_tags_json" '
        def to_num:
            if . == null then 0
            elif type == "number" then .
            elif type == "string" then (tonumber? // 0)
            else 0
            end;
        ((.stat // []) | map(
            select((.name // "") | test("^inbound>>>[^>]+>>>traffic>>>(uplink|downlink)$"))
            | (.name | capture("^inbound>>>(?<tag>[^>]+)>>>traffic>>>(?<dir>uplink|downlink)$")) as $m
            | select($m.tag != "api")
            | select(($tags | index($m.tag)) != null)
            | { dir: $m.dir, val: (.value | to_num) }
        )) as $rows
        | [
            ($rows | map(select(.dir == "uplink") | .val) | add // 0),
            ($rows | map(select(.dir == "downlink") | .val) | add // 0)
          ]
        | "\(.[0]) \(.[1])"
    ' <<< "$stats_json" 2>/dev/null || printf '0 0\n'
}

xray_api_statsquery() {
    local api_addr="$1"
    "$QUOTA_XRAY_BIN" api statsquery --server="$api_addr" -pattern="inbound>>>" -reset 2>>"$LOG_FILE"
}

xray_api_remove_inbound() {
    local api_addr="$1"
    local tag="$2"
    "$QUOTA_XRAY_BIN" api rmi --server="$api_addr" "$tag" >/dev/null 2>>"$LOG_FILE"
}

xray_api_add_inbound() {
    local api_addr="$1"
    local inbound_json="$2"
    local tmp=""
    tmp="$(mktemp "${TMPDIR:-/tmp}/nokey-quota-adi.XXXXXX")" || return 1
    chmod 600 "$tmp" || { rm -f "$tmp"; return 1; }
    if ! jq -n --argjson inb "$inbound_json" '{ inbounds: [$inb] }' > "$tmp"; then
        rm -f "$tmp"
        return 1
    fi
    if ! "$QUOTA_XRAY_BIN" api adi --server="$api_addr" "$tmp" >/dev/null 2>>"$LOG_FILE"; then
        rm -f "$tmp"
        return 1
    fi
    rm -f "$tmp"
    return 0
}

restart_matching_xray_service() {
    local cfg="$1"
    local svc_systemd="nokey.service"
    local svc_openrc="nokey"
    if [[ "$cfg" == "/usr/local/etc/xray/config.json" ]]; then
        svc_systemd="xray.service"
        svc_openrc="xray"
    fi
    if command -v rc-service >/dev/null 2>&1; then
        rc-service "$svc_openrc" restart >/dev/null 2>>"$LOG_FILE"
    elif command -v systemctl >/dev/null 2>&1; then
        systemctl restart "$svc_systemd" >/dev/null 2>>"$LOG_FILE"
    else
        warn "未检测到 systemd 或 OpenRC，请手动重启 Xray 服务 / Please restart Xray manually."
        return 0
    fi
}

ensure_persistent_quota_script() {
    local src="${BASH_SOURCE[0]}"
    local dir=""

    case "$src" in
        /dev/fd/*|/proc/*/fd/*|"")
            dir="$(dirname "$QUOTA_INSTALLED_SCRIPT")"
            mkdir -p "$dir" || return 1
            if command -v curl >/dev/null 2>&1; then
                curl -fsSL "$QUOTA_SCRIPT_URL" -o "$QUOTA_INSTALLED_SCRIPT" && chmod 755 "$QUOTA_INSTALLED_SCRIPT" || return 1
            else
                error "无法下载持久化脚本 / curl is required to install $QUOTA_INSTALLED_SCRIPT"
                return 1
            fi
            printf '%s\n' "$QUOTA_INSTALLED_SCRIPT"
            return 0
            ;;
        *)
            if [[ -f "$src" ]]; then
                printf '%s/%s\n' "$(cd "$(dirname "$src")" && pwd)" "$(basename "$src")"
                return 0
            fi
            ;;
    esac
    return 1
}

install_quota_cron() {
    local interval="$1"
    local script_path="$2"
    local cfg="$3"
    local state="$4"
    local cron_line=""
    local tmp=""

    cron_line="*/${interval} * * * * ${script_path} tick --config=${cfg} --state=${state} >/dev/null 2>&1 ${QUOTA_CRON_MARKER}"

    if command -v rc-service >/dev/null 2>&1 && [[ -d "$(dirname "$QUOTA_ALPINE_CRONTAB")" ]]; then
        tmp="$(mktemp)" || return 1
        if [[ -f "$QUOTA_ALPINE_CRONTAB" ]]; then
            grep -vF "$QUOTA_CRON_MARKER" "$QUOTA_ALPINE_CRONTAB" > "$tmp" || true
        fi
        printf '%s\n' "$cron_line" >> "$tmp"
        chmod 600 "$tmp" && mv -f "$tmp" "$QUOTA_ALPINE_CRONTAB" || { rm -f "$tmp"; return 1; }
        if rc-service crond status >/dev/null 2>&1; then
            return 0
        fi
        rc-update add crond default >/dev/null 2>&1 || true
        rc-service crond start >/dev/null 2>&1 || true
        return 0
    fi

    if [[ -d /etc/cron.d ]]; then
        tmp="$(mktemp)" || return 1
        printf 'SHELL=/bin/bash\nPATH=/usr/local/sbin:/usr/local/bin:/sbin:/bin:/usr/sbin:/usr/bin\n' > "$tmp"
        printf '*/%s * * * * root %s tick --config=%s --state=%s >/dev/null 2>&1 %s\n' \
            "$interval" "$script_path" "$cfg" "$state" "$QUOTA_CRON_MARKER" >> "$tmp"
        chmod 644 "$tmp" && mv -f "$tmp" "$QUOTA_CRON_FILE" || { rm -f "$tmp"; return 1; }
        return 0
    fi

    warn "未找到 cron 目录，请手动添加定时任务 / Could not locate cron directory. Add manually: $cron_line"
    return 0
}

remove_quota_cron() {
    local tmp=""
    if [[ -f "$QUOTA_CRON_FILE" ]]; then
        rm -f "$QUOTA_CRON_FILE" || return 1
    fi
    if [[ -f "$QUOTA_ALPINE_CRONTAB" ]] && grep -qF "$QUOTA_CRON_MARKER" "$QUOTA_ALPINE_CRONTAB"; then
        tmp="$(mktemp)" || return 1
        grep -vF "$QUOTA_CRON_MARKER" "$QUOTA_ALPINE_CRONTAB" > "$tmp" || true
        chmod 600 "$tmp" && mv -f "$tmp" "$QUOTA_ALPINE_CRONTAB" || { rm -f "$tmp"; return 1; }
    fi
    return 0
}

restore_disabled_inbounds() {
    local state_json="$1"
    local cfg="$2"
    local api_addr="$3"
    local disabled_json="" cfg_json="" updated_cfg="" count=0 i=0 inb=""

    disabled_json="$(jq -c '.disabled_inbounds // []' <<< "$state_json")"
    count="$(jq 'length' <<< "$disabled_json")"
    if [[ "$count" -eq 0 ]]; then
        return 0
    fi

    cfg_json="$(read_config_as_json "$cfg")" || return 1
    updated_cfg="$(jq --argjson restore "$disabled_json" '
        .inbounds = ((.inbounds // []) as $cur |
            $cur + ($restore | map(select(.tag as $t | ($cur | map(.tag) | index($t)) == null))))
    ' <<< "$cfg_json")" || return 1

    write_config_from_json "$cfg" "$updated_cfg" || return 1

    local adi_failed=0
    while [[ "$i" -lt "$count" ]]; do
        inb="$(jq -c ".[$i]" <<< "$disabled_json")"
        if ! xray_api_add_inbound "$api_addr" "$inb"; then
            adi_failed=1
        fi
        i=$((i + 1))
    done

    if [[ "$adi_failed" -ne 0 ]]; then
        log_info "event=quota_restore_fallback reason=adi_failed action=restart_service"
        restart_matching_xray_service "$cfg" || return 1
    fi
    return 0
}

disable_managed_inbounds() {
    local state_json="$1"
    local cfg="$2"
    local api_addr="$3"
    local tags_json="" cfg_json="" snap_json="" updated_cfg="" tag=""

    tags_json="$(jq -c '.managed_tags // []' <<< "$state_json")"
    cfg_json="$(read_config_as_json "$cfg")" || return 1

    snap_json="$(jq -c --argjson tags "$tags_json" '
        (.inbounds // []) | map(select((.tag // "") as $t | $t != "api" and (($tags | index($t)) != null)))
    ' <<< "$cfg_json")" || return 1

    updated_cfg="$(jq -c --argjson tags "$tags_json" '
        .inbounds = ((.inbounds // []) | map(select((.tag // "") as $t | $t == "api" or (($tags | index($t)) == null))))
    ' <<< "$cfg_json")" || return 1

    # Save snapshot in quota state BEFORE removing from live/config so recovery is guaranteed.
    disabled_snapshot_json="$snap_json"

    while IFS= read -r tag; do
        [[ -n "$tag" ]] || continue
        xray_api_remove_inbound "$api_addr" "$tag" || \
            log_info "event=quota_rmi_warning tag=$tag"
    done < <(jq -r '.[]' <<< "$tags_json")

    write_config_from_json "$cfg" "$updated_cfg" || return 1
    return 0
}

ensure_api_and_tags_in_config() {
    local cfg="$1"
    local api_port="$2"
    local cfg_json="" patched="" changed=0

    cfg_json="$(read_config_as_json "$cfg")" || return 1
    patched="$(jq --arg addr "127.0.0.1:${api_port}" --arg rtag "$REALITY_TAG" '
        .inbounds = ((.inbounds // []) | to_entries | map(
            if .key == 0 and ((.value.tag // "") == "") then
                .value + { tag: $rtag }
            else
                .value
            end
        ))
        | .api = {
            tag: "api",
            listen: (.api.listen // $addr),
            services: (((.api.services // []) + ["StatsService", "HandlerService"]) | unique)
          }
        | .stats = (.stats // {})
        | .policy.system = ((.policy.system // {}) + {
            statsInboundUplink: true,
            statsInboundDownlink: true
          })
    ' <<< "$cfg_json")" || return 1

    if [[ "$(jq -cS '.' <<< "$cfg_json")" != "$(jq -cS '.' <<< "$patched")" ]]; then
        changed=1
        write_config_from_json "$cfg" "$patched" || return 1
    fi

    quota_effective_api_addr="$(jq -r '.api.listen' <<< "$patched")"
    quota_managed_tags_json="$(jq -c '[(.inbounds // [])[] | .tag // empty | select(. != "api")] | unique' <<< "$patched")"
    quota_config_changed="$changed"
    return 0
}

quota_cmd_enable() {
    local limit_gb="" reset_day="" interval="" api_port="" limit_bytes="" period_id="" state_json=""
    local self_path="" is_unlimited=0

    limit_gb="$quota_limit_gb"
    if [[ -z "$limit_gb" ]]; then
        limit_gb="$(prompt_with_default "每月流量上限 GB (0=不限流) / Monthly limit GB (0=unlimited)" "$QUOTA_DEFAULT_LIMIT_GB")"
    fi
    validate_limit_gb "$limit_gb" || { error "无效的流量上限 / Invalid --limit-gb: $limit_gb"; return 1; }

    if awk -v g="$limit_gb" 'BEGIN { exit !(g == 0) }'; then
        is_unlimited=1
    fi
    if [[ "$is_unlimited" -eq 1 && "$quota_skip_if_unlimited" -eq 1 ]]; then
        info "已跳过流量限制（默认不限流）/ Traffic quota skipped (unlimited). Run nokey-quota.sh enable later if needed."
        return 0
    fi

    reset_day="$quota_reset_day"
    if [[ -z "$reset_day" ]]; then
        if [[ "$is_unlimited" -eq 1 ]]; then
            reset_day="$QUOTA_DEFAULT_RESET_DAY"
        else
            reset_day="$(prompt_with_default "每月重置日 (1-31, 默认今天) / Monthly reset day (1-31, default today)" "$QUOTA_DEFAULT_RESET_DAY")"
        fi
    fi
    validate_reset_day "$reset_day" || { error "重置日必须是 1-31 / Invalid --reset-day: $reset_day"; return 1; }

    interval="${quota_interval:-$QUOTA_DEFAULT_INTERVAL}"
    validate_interval "$interval" || { error "采样间隔必须是 1-59 / Invalid --interval: $interval"; return 1; }

    api_port="${quota_api_port:-$QUOTA_DEFAULT_API_PORT}"
    validate_port "$api_port" || { error "无效 API 端口 / Invalid --api-port: $api_port"; return 1; }

    limit_bytes="$(gb_to_bytes "$limit_gb")" || return 1
    period_id="$(compute_period_id "$reset_day")" || return 1

    ensure_api_and_tags_in_config "$quota_config_path" "$api_port" || return 1

    if [[ -f "$quota_state_path" ]]; then
        state_json="$(jq \
            --arg api_addr "$quota_effective_api_addr" \
            --argjson limit_bytes "$limit_bytes" \
            --argjson reset_day "$reset_day" \
            --argjson interval "$interval" \
            --arg period_id "$period_id" \
            --argjson tags "$quota_managed_tags_json" '
            .version = 1
            | .enabled = true
            | .api_addr = $api_addr
            | .limit_bytes = $limit_bytes
            | .reset_day = $reset_day
            | .interval_minutes = $interval
            | .period_id = (.period_id // $period_id)
            | .used_up = (.used_up // 0)
            | .used_down = (.used_down // 0)
            | .disabled = (.disabled // false)
            | .managed_tags = $tags
            | .disabled_inbounds = (.disabled_inbounds // [])
        ' "$quota_state_path")" || return 1
    else
        state_json="$(jq -n \
            --arg api_addr "$quota_effective_api_addr" \
            --argjson limit_bytes "$limit_bytes" \
            --argjson reset_day "$reset_day" \
            --argjson interval "$interval" \
            --arg period_id "$period_id" \
            --argjson tags "$quota_managed_tags_json" '
            {
              version: 1,
              enabled: true,
              api_addr: $api_addr,
              limit_bytes: $limit_bytes,
              reset_day: $reset_day,
              interval_minutes: $interval,
              period_id: $period_id,
              used_up: 0,
              used_down: 0,
              disabled: false,
              managed_tags: $tags,
              disabled_inbounds: []
            }
        ')" || return 1
    fi

    atomic_write_json "$quota_state_path" "$state_json" || return 1

    if [[ "$quota_config_changed" -eq 1 ]]; then
        restart_matching_xray_service "$quota_config_path" || return 1
    fi

    self_path="$(ensure_persistent_quota_script)" || return 1
    install_quota_cron "$interval" "$self_path" "$quota_config_path" "$quota_state_path" || return 1

    log_info "event=quota_enabled api_addr=$quota_effective_api_addr limit_bytes=$limit_bytes reset_day=$reset_day interval=$interval"
    success "流量配额已启用 / Traffic quota enabled (limit=${limit_gb}GB, reset_day=${reset_day}, interval=${interval}m)"
    return 0
}

quota_cmd_set() {
    local state_json="" limit_bytes="" reset_day="" interval="" updated="" self_path=""
    if [[ ! -f "$quota_state_path" ]]; then
        error "未找到配额状态文件，请先运行 enable / State not found; run enable first: $quota_state_path"
        return 1
    fi

    state_json="$(jq '.' "$quota_state_path")" || return 1
    updated="$state_json"

    if [[ -n "$quota_limit_gb" ]]; then
        validate_limit_gb "$quota_limit_gb" || { error "无效的流量上限 / Invalid --limit-gb: $quota_limit_gb"; return 1; }
        limit_bytes="$(gb_to_bytes "$quota_limit_gb")" || return 1
        updated="$(jq --argjson limit "$limit_bytes" '.limit_bytes = $limit' <<< "$updated")" || return 1
    fi

    if [[ -n "$quota_reset_day" ]]; then
        validate_reset_day "$quota_reset_day" || { error "重置日必须是 1-31 / Invalid --reset-day: $quota_reset_day"; return 1; }
    reset_day="$quota_reset_day"
        updated="$(jq --argjson rd "$reset_day" '.reset_day = $rd' <<< "$updated")" || return 1
    fi

    if [[ -n "$quota_interval" ]]; then
        validate_interval "$quota_interval" || { error "采样间隔必须是 1-59 / Invalid --interval: $quota_interval"; return 1; }
        interval="$quota_interval"
        updated="$(jq --argjson iv "$interval" '.interval_minutes = $iv' <<< "$updated")" || return 1
    fi

    atomic_write_json "$quota_state_path" "$updated" || return 1

    if [[ -n "$interval" ]]; then
        self_path="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)/$(basename "${BASH_SOURCE[0]}")"
        install_quota_cron "$interval" "$self_path" "$quota_config_path" "$quota_state_path" || return 1
    fi

    success "配额设置已更新 / Quota settings updated."
    if [[ "$(jq -r '.enabled // false' <<< "$updated")" == "true" ]]; then
        quota_cmd_tick
    fi
    return 0
}

quota_cmd_status() {
    local enabled="" api_addr="" limit_bytes="" reset_day="" interval="" period_id=""
    local used_up="" used_down="" total_used="" disabled="" tags=""

    if [[ ! -f "$quota_state_path" ]]; then
        info "流量配额未初始化 / Traffic quota is not initialized ($quota_state_path)."
        return 0
    fi

    enabled="$(jq -r '.enabled // false' "$quota_state_path")"
    api_addr="$(jq -r '.api_addr // ""' "$quota_state_path")"
    limit_bytes="$(jq -r '.limit_bytes // 0' "$quota_state_path")"
    reset_day="$(jq -r '.reset_day // 1' "$quota_state_path")"
    interval="$(jq -r '.interval_minutes // 5' "$quota_state_path")"
    period_id="$(jq -r '.period_id // ""' "$quota_state_path")"
    used_up="$(jq -r '.used_up // 0' "$quota_state_path")"
    used_down="$(jq -r '.used_down // 0' "$quota_state_path")"
    total_used="$(awk -v u="$used_up" -v d="$used_down" 'BEGIN { printf "%.0f\n", u + d }')"
    disabled="$(jq -r '.disabled // false' "$quota_state_path")"
    tags="$(jq -r '(.managed_tags // []) | join(", ")' "$quota_state_path")"

    display_result "Enabled:          $enabled"
    display_result "State:            $(if [[ "$disabled" == "true" ]]; then printf 'STOPPED (quota exceeded)'; else printf 'ACTIVE'; fi)"
    display_result "Cycle start:      $period_id (reset_day=$reset_day)"
    display_result "Sampling:         every ${interval}m ($api_addr)"
    display_result "Managed inbounds: $tags"
    display_result "Used uplink:      $(format_bytes "$used_up")"
    display_result "Used downlink:    $(format_bytes "$used_down")"
    if awk -v l="$limit_bytes" 'BEGIN { exit !(l > 0) }'; then
        display_result "Total / Limit:    $(format_bytes "$total_used") / $(format_bytes "$limit_bytes")"
    else
        display_result "Total / Limit:    $(format_bytes "$total_used") / unlimited"
    fi
    return 0
}

quota_cmd_tick() {
    local lock_rc=0 rc=0

    if [[ ! -f "$quota_state_path" ]]; then
        return 0
    fi

    acquire_quota_lock || lock_rc=$?
    if [[ "$lock_rc" -eq 2 ]]; then
        log_info "event=quota_tick skipped=locked"
        return 0
    elif [[ "$lock_rc" -ne 0 ]]; then
        error "无法获取配额锁 / Failed to acquire quota lock."
        return 1
    fi

    _quota_tick_locked || rc=$?
    release_quota_lock
    return "$rc"
}

_quota_tick_locked() {
    local state_json="" enabled="" api_addr="" limit_bytes="" reset_day=""
    local stored_period="" current_period="" used_up="" used_down="" disabled=""
    local tags_json="" stats_json="" delta_line="" delta_up=0 delta_down=0 total_used=""
    local new_state=""

    state_json="$(jq '.' "$quota_state_path")" || return 1
    enabled="$(jq -r '.enabled // false' <<< "$state_json")"
    if [[ "$enabled" != "true" ]]; then
        return 0
    fi

    api_addr="$(jq -r '.api_addr // "127.0.0.1:10085"' <<< "$state_json")"
    limit_bytes="$(jq -r '.limit_bytes // 0' <<< "$state_json")"
    reset_day="$(jq -r '.reset_day // 1' <<< "$state_json")"
    stored_period="$(jq -r '.period_id // ""' <<< "$state_json")"
    used_up="$(jq -r '.used_up // 0' <<< "$state_json")"
    used_down="$(jq -r '.used_down // 0' <<< "$state_json")"
    disabled="$(jq -r '.disabled // false' <<< "$state_json")"
    tags_json="$(jq -c '.managed_tags // []' <<< "$state_json")"

    current_period="$(compute_period_id "$reset_day")" || return 1

    # 1. Monthly rollover check (missed-run safe).
    if [[ "$stored_period" != "$current_period" ]]; then
        log_info "event=quota_cycle_reset old_period=$stored_period new_period=$current_period"
        if [[ "$disabled" == "true" ]]; then
            restore_disabled_inbounds "$state_json" "$quota_config_path" "$api_addr" || return 1
            disabled="false"
        fi
        used_up=0
        used_down=0
        stored_period="$current_period"
        state_json="$(jq \
            --arg pid "$stored_period" \
            '.period_id = $pid | .used_up = 0 | .used_down = 0 | .disabled = false | .disabled_inbounds = []' \
            <<< "$state_json")" || return 1
        atomic_write_json "$quota_state_path" "$state_json" || return 1
    fi

    # 2. Sample deltas via -reset so Xray restarts do not lose prior persisted usage.
    if stats_json="$(xray_api_statsquery "$api_addr")"; then
        delta_line="$(parse_stats_deltas "$stats_json" "$tags_json")"
        read -r delta_up delta_down <<< "$delta_line"
        used_up="$(awk -v a="$used_up" -v b="${delta_up:-0}" 'BEGIN { printf "%.0f\n", a + b }')"
        used_down="$(awk -v a="$used_down" -v b="${delta_down:-0}" 'BEGIN { printf "%.0f\n", a + b }')"
    else
        log_info "event=quota_tick_warning reason=statsquery_failed api_addr=$api_addr"
    fi

    total_used="$(awk -v u="$used_up" -v d="$used_down" 'BEGIN { printf "%.0f\n", u + d }')"

    new_state="$(jq \
        --argjson up "$used_up" \
        --argjson down "$used_down" \
        '.used_up = $up | .used_down = $down' \
        <<< "$state_json")" || return 1

    # 3. Enforce limit if configured and exceeded.
    if [[ "$disabled" != "true" ]] && awk -v l="$limit_bytes" -v t="$total_used" 'BEGIN { exit !(l > 0 && t >= l) }'; then
        local disabled_snapshot_json="[]"
        disable_managed_inbounds "$new_state" "$quota_config_path" "$api_addr" || return 1
        new_state="$(jq \
            --argjson snap "$disabled_snapshot_json" \
            '.disabled = true | .disabled_inbounds = $snap' \
            <<< "$new_state")" || return 1
        log_info "event=quota_exceeded total_used=$total_used limit_bytes=$limit_bytes action=inbounds_disabled"
        warn "已超出月度流量配额，已自动停用受管入站 / Quota exceeded; managed inbounds disabled."
    fi

    atomic_write_json "$quota_state_path" "$new_state" || return 1
    return 0
}

quota_cmd_reset() {
    local state_json="" api_addr="" reset_day="" period_id="" disabled="" new_state=""
    if [[ ! -f "$quota_state_path" ]]; then
        error "未找到配额状态文件 / Quota state not found: $quota_state_path"
        return 1
    fi

    state_json="$(jq '.' "$quota_state_path")" || return 1
    api_addr="$(jq -r '.api_addr // "127.0.0.1:10085"' <<< "$state_json")"
    reset_day="$(jq -r '.reset_day // 1' <<< "$state_json")"
    disabled="$(jq -r '.disabled // false' <<< "$state_json")"
    period_id="$(compute_period_id "$reset_day")" || return 1

    if [[ "$disabled" == "true" ]]; then
        restore_disabled_inbounds "$state_json" "$quota_config_path" "$api_addr" || return 1
    fi

    new_state="$(jq \
        --arg pid "$period_id" \
        '.period_id = $pid | .used_up = 0 | .used_down = 0 | .disabled = false | .disabled_inbounds = []' \
        <<< "$state_json")" || return 1
    atomic_write_json "$quota_state_path" "$new_state" || return 1

    log_info "event=quota_manual_reset period_id=$period_id"
    success "已手动重置流量计数并恢复入站 / Traffic usage reset and inbounds restored."
    return 0
}

quota_cmd_disable() {
    local state_json="" api_addr="" disabled="" new_state=""
    remove_quota_cron || return 1
    if [[ ! -f "$quota_state_path" ]]; then
        success "流量配额已禁用 / Traffic quota disabled."
        return 0
    fi

    state_json="$(jq '.' "$quota_state_path")" || return 1
    api_addr="$(jq -r '.api_addr // "127.0.0.1:10085"' <<< "$state_json")"
    disabled="$(jq -r '.disabled // false' <<< "$state_json")"

    if [[ "$disabled" == "true" ]]; then
        restore_disabled_inbounds "$state_json" "$quota_config_path" "$api_addr" || return 1
    fi

    new_state="$(jq '.enabled = false | .disabled = false | .disabled_inbounds = []' <<< "$state_json")" || return 1
    atomic_write_json "$quota_state_path" "$new_state" || return 1

    log_info "event=quota_disabled"
    success "流量配额已禁用并恢复所有入站 / Traffic quota disabled and inbounds restored."
    return 0
}

main() {
    quota_parse_args "$@" || return 1
    case "$quota_command" in
        enable)  quota_cmd_enable ;;
        set)     quota_cmd_set ;;
        status)  quota_cmd_status ;;
        tick)    quota_cmd_tick ;;
        reset)   quota_cmd_reset ;;
        disable) quota_cmd_disable ;;
        help)    quota_usage 0 ;;
        *)       quota_usage 1 ;;
    esac
}

if [[ "${BASH_SOURCE[0]}" == "$0" ]] || [[ -n "${BASH_EXECUTION_STRING:-}" ]]; then
    main "$@"
fi
