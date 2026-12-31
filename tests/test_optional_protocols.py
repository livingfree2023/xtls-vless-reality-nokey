"""Exercise post-VLESS SS/Hysteria2 prompting and --ss/--hy2 flags on a real PTY and detached non-TTY."""
import errno
import os
import pty
import select
import subprocess
import tempfile
import time
from pathlib import Path

REPO = str(Path(__file__).resolve().parent.parent)

HARNESS_TEMPLATE = r'''
source "$1"
work_dir="$2"
xray_config_path="$work_dir/nokey.yaml"
commit_count=0
commit_summary=""
egress_ipv4_available=1
egress_ipv6_available=0
default_route_choice=4
IPv4="198.51.100.10"
IPv6=""
initialize_variables() {
    netstack=4
    ip="198.51.100.10"
    if [[ "${vless_enabled:-1}" -eq 1 ]]; then
        port=443
    fi
    if [[ "${vless_enabled:-1}" -eq 1 || "${hy2_enabled:-0}" -eq 1 ]]; then
        domain="${domain:-example.com}"
    fi
}
generate_crypto() {
    crypto_called=1
    uuid="test-uuid"
    private_key="test-private"
    public_key="test-public"
    shortid="abcd1234"
}
crypto_called=0
is_tcp_port_unused() { return 0; }
is_udp_port_unused() { return 0; }
xray() {
    if [[ "${1:-}" == "tls" && "${2:-}" == "cert" ]]; then
        printf '%s\n' '{"certificate":["-----BEGIN CERTIFICATE-----","ZmFrZS1jZXJ0","-----END CERTIFICATE-----"],"key":["-----BEGIN RSA PRIVATE KEY-----","ZmFrZS1rZXk=","-----END RSA PRIVATE KEY-----"]}'
    elif [[ "${1:-}" == "tls" && "${2:-}" == "hash" ]]; then
        printf '%s\n' 'Leaf SHA256:  0123456789abcdef0123456789abcdef0123456789abcdef0123456789abcdef'
    else
        return 0
    fi
}
build_xray_config() {
    pending_xray_config="$(mktemp "$work_dir/stage.XXXXXX")"
    printf 'vless=%s ss=%s ss_aes=%s hy2=%s\n' \
        "$([[ "${vless_enabled:-1}" -eq 1 ]] && printf '%s' "${port:-1}" || printf 0)" \
        "$([[ -n "$ss_inbound_json" ]] && printf 1 || printf 0)" \
        "$([[ -n "$ss_aes_inbound_json" ]] && printf 1 || printf 0)" \
        "$([[ -n "$hy2_inbound_json" ]] && printf 1 || printf 0)" > "$pending_xray_config"
}
commit_xray_config() {
    commit_count=$((commit_count + 1))
    commit_summary="$(cat "$1")"
    mv -f "$1" "$xray_config_path"
    printf 'COMMIT#%s:%s\n' "$commit_count" "$commit_summary"
}
shift 2
if [[ $# -gt 0 ]]; then
    parse_args "$@"
fi
configure_xray
printf 'FINAL:commits=%s vless=%s ss=%s hy2=%s crypto=%s has_ss=%s has_hy2=%s\n' \
    "$commit_count" \
    "$vless_enabled" \
    "$ss_enabled" \
    "$hy2_enabled" \
    "$crypto_called" \
    "$([[ -n "$ss_inbound_json" && -n "$ss_aes_inbound_json" ]] && printf 1 || printf 0)" \
    "$([[ -n "$hy2_inbound_json" ]] && printf 1 || printf 0)"
'''


def run_pty_case(args, responses):
    with tempfile.TemporaryDirectory() as tmpdir:
        harness = Path(tmpdir) / "harness.sh"
        harness.write_text(HARNESS_TEMPLATE)
        pid, master = pty.fork()
        if pid == 0:
            os.chdir(tmpdir)
            os.execv("/bin/bash", ["bash", str(harness), f"{REPO}/nokey.sh", tmpdir, *args])
        output = bytearray()
        sent = 0
        port_sent = 0
        deadline = time.monotonic() + 10
        try:
            while time.monotonic() < deadline:
                if not select.select([master], [], [], 0.2)[0]:
                    continue
                try:
                    chunk = os.read(master, 65536)
                except OSError as exc:
                    if exc.errno == errno.EIO:
                        break
                    raise
                if not chunk:
                    break
                output.extend(chunk)
                prompt_count = output.count(b"[y/N]: ")
                if prompt_count > sent and sent < len(responses):
                    os.write(master, responses[sent])
                    sent += 1
                port_prompt_count = output.count(b"(Enter=random): ") + output.count(b"(Enter=default): ")
                if port_prompt_count > port_sent:
                    os.write(master, b"\n")
                    port_sent += 1
            else:
                os.kill(pid, 9)
                raise AssertionError(f"PTY test timed out for args={args}: {output.decode(errors='replace')}")
        finally:
            os.close(master)
            _, status = os.waitpid(pid, 0)
        text = output.decode(errors="replace")
        assert status == 0, f"non-zero exit {status} for args={args}:\n{text}"
        return text, sent


# 1. Interactive default (Enter / Enter) -> VLESS committed first, then SS & Hy2 prompts, no 2nd commit.
out, sent = run_pty_case([], [b"\n", b"\n"])
assert sent == 2, f"expected 2 prompts, got {sent}:\n{out}"
assert "COMMIT#1:vless=443 ss=0 ss_aes=0 hy2=0" in out, out
assert out.index("COMMIT#1:vless=443 ss=0 ss_aes=0 hy2=0") < out.index("Install Shadowsocks? [y/N]: "), out
assert out.index("Install Shadowsocks? [y/N]: ") < out.index("Install Hysteria2? [y/N]: "), out
assert "FINAL:commits=1 vless=1 ss=0 hy2=0 crypto=1 has_ss=0 has_hy2=0" in out, out

# 2. Interactive SS only (y / Enter) -> VLESS first, then SS added on 2nd commit.
out, sent = run_pty_case([], [b"y\n", b"\n"])
assert sent == 2, out
assert "COMMIT#1:vless=443 ss=0 ss_aes=0 hy2=0" in out, out
assert "COMMIT#2:vless=443 ss=1 ss_aes=1 hy2=0" in out, out
assert "FINAL:commits=2 vless=1 ss=1 hy2=0 crypto=1 has_ss=1 has_hy2=0" in out, out

# 3. Interactive Hy2 only (n / y) -> VLESS first, then Hy2 added on 2nd commit.
out, sent = run_pty_case([], [b"n\n", b"y\n"])
assert sent == 2, out
assert "COMMIT#1:vless=443 ss=0 ss_aes=0 hy2=0" in out, out
assert "COMMIT#2:vless=443 ss=0 ss_aes=0 hy2=1" in out, out
assert "FINAL:commits=2 vless=1 ss=0 hy2=1 crypto=1 has_ss=0 has_hy2=1" in out, out

# 4. Interactive both (  YES  / Y) -> VLESS first, then SS + Hy2 added together on 2nd commit.
out, sent = run_pty_case([], [b"  YES \n", b"Y\n"])
assert sent == 2, out
assert "COMMIT#1:vless=443 ss=0 ss_aes=0 hy2=0" in out, out
assert "COMMIT#2:vless=443 ss=1 ss_aes=1 hy2=1" in out, out
assert "FINAL:commits=2 vless=1 ss=1 hy2=1 crypto=1 has_ss=1 has_hy2=1" in out, out

# 5. Flag --vless on a real PTY -> zero prompts, single commit with VLESS only.
out, sent = run_pty_case(["--vless"], [])
assert sent == 0 and "[y/N]: " not in out, out
assert "COMMIT#1:vless=443 ss=0 ss_aes=0 hy2=0" in out, out
assert "FINAL:commits=1 vless=1 ss=0 hy2=0 crypto=1 has_ss=0 has_hy2=0" in out, out

# 6. Flag --ss on a real PTY -> zero prompts, single commit with SS only (no VLESS, no crypto).
out, sent = run_pty_case(["--ss"], [])
assert sent == 0 and "[y/N]: " not in out, out
assert "COMMIT#1:vless=0 ss=1 ss_aes=1 hy2=0" in out, out
assert "FINAL:commits=1 vless=0 ss=1 hy2=0 crypto=0 has_ss=1 has_hy2=0" in out, out

# 7. Flag --hy2 on a real PTY -> zero prompts, single commit with Hy2 only (no VLESS, no crypto).
out, sent = run_pty_case(["--hy2"], [])
assert sent == 0 and "[y/N]: " not in out, out
assert "COMMIT#1:vless=0 ss=0 ss_aes=0 hy2=1" in out, out
assert "FINAL:commits=1 vless=0 ss=0 hy2=1 crypto=0 has_ss=0 has_hy2=1" in out, out

# 8. Flags --ss --hy2 on a real PTY -> zero prompts, single commit with SS + Hy2 (no VLESS).
out, sent = run_pty_case(["--ss", "--hy2"], [])
assert sent == 0 and "[y/N]: " not in out, out
assert "COMMIT#1:vless=0 ss=1 ss_aes=1 hy2=1" in out, out
assert "FINAL:commits=1 vless=0 ss=1 hy2=1 crypto=0 has_ss=1 has_hy2=1" in out, out

# 9. Flags --vless --ss --hy2 on a real PTY -> zero prompts, single commit with all three.
out, sent = run_pty_case(["--vless", "--ss", "--hy2"], [])
assert sent == 0 and "[y/N]: " not in out, out
assert "COMMIT#1:vless=443 ss=1 ss_aes=1 hy2=1" in out, out
assert "FINAL:commits=1 vless=1 ss=1 hy2=1 crypto=1 has_ss=1 has_hy2=1" in out, out

# 10. Detached non-TTY (no /dev/tty) with no flags -> no prompt, defaults to VLESS-only in 1 commit.
with tempfile.TemporaryDirectory() as tmpdir:
    harness = Path(tmpdir) / "harness.sh"
    harness.write_text(HARNESS_TEMPLATE)
    proc = subprocess.run(
        ["/bin/bash", str(harness), f"{REPO}/nokey.sh", tmpdir],
        cwd=tmpdir,
        stdin=subprocess.DEVNULL,
        stdout=subprocess.PIPE,
        stderr=subprocess.PIPE,
        text=True,
        start_new_session=True,
        timeout=10,
        check=True,
    )
    assert "[y/N]: " not in proc.stderr and "[y/N]: " not in proc.stdout, proc.stdout + proc.stderr
    assert "COMMIT#1:vless=443 ss=0 ss_aes=0 hy2=0" in proc.stdout, proc.stdout
    assert "FINAL:commits=1 vless=1 ss=0 hy2=0 crypto=1 has_ss=0 has_hy2=0" in proc.stdout, proc.stdout

print("PASS: real PTY and non-TTY --vless/--ss/--hy2 prompts and flags")

# 9. Non-interactive flags (-y, --yes, --non-interactive) inside a REAL controlling PTY
# must skip protocol prompts, node-name prompt, and quota prompt (with --yes forwarded).
FULL_NONINTERACTIVE_HARNESS = r'''
source "$1"
work_dir="$2"
xray_config_path="$work_dir/nokey.yaml"
commit_count=0
commit_summary=""
egress_ipv4_available=1
egress_ipv6_available=0
default_route_choice=4
IPv4="198.51.100.10"
IPv6=""
current_hostname="tty-host"
initialize_variables() {
    netstack=4
    ip="198.51.100.10"
    port=443
    domain="example.com"
}
generate_crypto() {
    uuid="test-uuid"
    private_key="test-private"
    public_key="test-public"
    shortid="abcd1234"
}
is_tcp_port_unused() { return 0; }
is_udp_port_unused() { return 0; }
curl() { printf '{"country":"SG"}'; }
xray() {
    if [[ "${1:-}" == "tls" && "${2:-}" == "cert" ]]; then
        printf '%s\n' '{"certificate":["-----BEGIN CERTIFICATE-----","ZmFrZS1jZXJ0","-----END CERTIFICATE-----"],"key":["-----BEGIN RSA PRIVATE KEY-----","ZmFrZS1rZXk=","-----END RSA PRIVATE KEY-----"]}'
    elif [[ "${1:-}" == "tls" && "${2:-}" == "hash" ]]; then
        printf '%s\n' 'Leaf SHA256:  0123456789abcdef0123456789abcdef0123456789abcdef0123456789abcdef'
    else
        return 0
    fi
}
build_xray_config() {
    pending_xray_config="$(mktemp "$work_dir/stage.XXXXXX")"
    printf 'vless=%s ss=%s ss_aes=%s hy2=%s\n' \
        "$([[ "${vless_enabled:-1}" -eq 1 ]] && printf '%s' "${port:-1}" || printf 0)" \
        "$([[ -n "$ss_inbound_json" ]] && printf 1 || printf 0)" \
        "$([[ -n "$ss_aes_inbound_json" ]] && printf 1 || printf 0)" \
        "$([[ -n "$hy2_inbound_json" ]] && printf 1 || printf 0)" > "$pending_xray_config"
}
commit_xray_config() {
    commit_count=$((commit_count + 1))
    commit_summary="$(cat "$1")"
    mv -f "$1" "$xray_config_path"
    printf 'COMMIT#%s:%s\n' "$commit_count" "$commit_summary"
}
shift 2
parse_args "$@"
configure_xray
if [[ "$non_interactive" -eq 1 ]]; then
    bash "$REPO_DIR/nokey-quota.sh" enable "--config=$xray_config_path" --skip-if-unlimited --yes
fi
prepare_node_identity
printf 'NONINT:commits=%s vless=%s ss=%s hy2=%s node=%s\n' \
    "$commit_count" "$vless_enabled" "$ss_enabled" "$hy2_enabled" "$(format_node_name VR 4)"
'''


def run_raw_pty(script_text, args, expect_nonzero=False):
    with tempfile.TemporaryDirectory() as tmpdir:
        harness = Path(tmpdir) / "harness.sh"
        harness.write_text(script_text)
        pid, master = pty.fork()
        if pid == 0:
            os.chdir(tmpdir)
            os.environ["REPO_DIR"] = REPO
            os.execv("/bin/bash", ["bash", str(harness), f"{REPO}/nokey.sh", tmpdir, *args])
        output = bytearray()
        deadline = time.monotonic() + 10
        try:
            while time.monotonic() < deadline:
                if not select.select([master], [], [], 0.2)[0]:
                    continue
                try:
                    chunk = os.read(master, 65536)
                except OSError as exc:
                    if exc.errno == errno.EIO:
                        break
                    raise
                if not chunk:
                    break
                output.extend(chunk)
            else:
                os.kill(pid, 9)
                raise AssertionError(f"PTY non-interactive test hung for args={args}: {output.decode(errors='replace')}")
        finally:
            os.close(master)
            _, status = os.waitpid(pid, 0)
        text = output.decode(errors="replace")
        if expect_nonzero:
            assert status != 0, f"expected non-zero exit for args={args}, got 0:\n{text}"
        else:
            assert status == 0, f"non-zero exit {status} for args={args}:\n{text}"
        return text


for flag in ("-y", "--yes", "--non-interactive"):
    out = run_raw_pty(FULL_NONINTERACTIVE_HARNESS, [flag])
    assert "[y/N]: " not in out and "Node name" not in out and "Monthly limit" not in out, out
    assert "COMMIT#1:vless=443 ss=0 ss_aes=0 hy2=0" in out, out
    assert "NONINT:commits=1 vless=1 ss=0 hy2=0 node=🇸🇬SG.tty-host.VR" in out, out

out = run_raw_pty(FULL_NONINTERACTIVE_HARNESS, ["--ss", "--non-interactive"])
assert "[y/N]: " not in out and "Node name" not in out and "Monthly limit" not in out, out
assert "COMMIT#1:vless=0 ss=1 ss_aes=1 hy2=0" in out, out
assert "NONINT:commits=1 vless=0 ss=1 hy2=0 node=🇸🇬SG.tty-host.VR" in out, out

out = run_raw_pty(FULL_NONINTERACTIVE_HARNESS, ["--vless", "--ss", "--non-interactive"])
assert "[y/N]: " not in out and "Node name" not in out and "Monthly limit" not in out, out
assert "COMMIT#1:vless=443 ss=1 ss_aes=1 hy2=0" in out, out
assert "NONINT:commits=1 vless=1 ss=1 hy2=0 node=🇸🇬SG.tty-host.VR" in out, out

# Interactive-only flows (--default-route without value, --menu) must fail fast when --yes/--non-interactive is set.
FAIL_FAST_HARNESS = r'''
source "$1"
work_dir="$2"
egress_ipv4_available=1
egress_ipv6_available=1
xray_config_path="$work_dir/nokey.yaml"
shift 2
main "$@"
'''

out = run_raw_pty(FAIL_FAST_HARNESS, ["--default-route", "--yes"], expect_nonzero=True)
assert "--default-route=4|6" in out and "Select:" not in out, out

out = run_raw_pty(FAIL_FAST_HARNESS, ["--menu", "--non-interactive"], expect_nonzero=True)
assert "--menu requires an interactive terminal" in out and "Select an option:" not in out, out

print("PASS: real PTY -y/--yes/--non-interactive skips all prompts and fails fast on menu modes")
