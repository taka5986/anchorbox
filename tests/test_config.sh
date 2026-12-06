#!/usr/bin/env bash
set -euo pipefail
# shellcheck source=helpers.sh
source "$(dirname "$0")/helpers.sh"
ab_test_isolation

"$CLI" init dev >/dev/null
ab_load_profile dev
assert_eq "$(ab_cfg PROXY_PORT)" "18080"
assert_eq "$(ab_cfg PROXY_SCHEME)" "http"
assert_eq "$(ab_cfg EGRESS_MODE)" "explicit"
assert_eq "$(ab_cfg VM_TYPE)" "vz"
assert_eq "$(ab_cfg ARCH)" "aarch64"
assert_eq "$(ab_cfg PROXY_HOST)" "192.168.5.2"
assert_eq "$(ab_cfg HOST_PROXY_ADDR)" "127.0.0.1"
assert_eq "$(ab_cfg INSTANCE_NAME)" "anchorbox-dev"
assert_eq "$(ab_cfg DATA_DISK_NAME)" "anchorbox-dev-data"
assert_eq "$(ab_cfg TIMEZONE)" "UTC"
assert_contains "$(ab_cfg IMAGE_URL)" "arm64"
assert_eq "$(ab_cfg LIMA_HOME)" "$HOME/.lima"

# Profile overrides defaults.env, which overrides built-ins.
mkdir -p "$(ab_config_dir)"
cat >"$(ab_defaults_file)" <<'EOF'
CPUS=2
MEMORY=4GiB
ARCH=x86_64
EOF
cat >"$(ab_profile_file dev)" <<'EOF'
CPUS=8
# comment
TIMEZONE="America/New_York" # trailing comment
LOCALE='en_US.UTF-8'
HOST_DEV_DIR=~/src
EXPECTED_EXIT_IP=203.0.113.10
EOF
ab_load_profile dev
assert_eq "$(ab_cfg CPUS)" "8"
assert_eq "$(ab_cfg MEMORY)" "4GiB"
assert_eq "$(ab_cfg ARCH)" "x86_64"
assert_contains "$(ab_cfg IMAGE_URL)" "amd64"
assert_eq "$(ab_cfg TIMEZONE)" "America/New_York"
assert_eq "$(ab_cfg LOCALE)" "en_US.UTF-8"
assert_eq "$(ab_cfg HOST_DEV_DIR)" "$HOME/src"
assert_eq "$(ab_cfg EXPECTED_EXIT_IP)" "203.0.113.10"

printf 'PROXY_PORT=18080\r\n' >"$(ab_profile_file dev)"
ab_load_profile dev
assert_eq "$(ab_cfg PROXY_PORT)" "18080"

assert_fail ab_load_profile 'Not_A_Name'
assert_fail ab_load_profile missing

cat >"$(ab_profile_file dev)" <<'EOF'
PROXY_PORT=18080; echo pwned
EOF
assert_fail ab_load_profile dev

cat >"$(ab_profile_file dev)" <<'EOF'
PROXY_HOST=$(echo bad)
EOF
assert_fail ab_load_profile dev

cat >"$(ab_profile_file dev)" <<'EOF'
NOT_A_KEY=1
EOF
assert_fail ab_load_profile dev

cat >"$(ab_profile_file dev)" <<'EOF'
PROXY_HOST=127.0.0.1
EOF
assert_fail ab_load_profile dev

cat >"$(ab_profile_file dev)" <<'EOF'
PROXY_PORT=22
EOF
assert_fail ab_load_profile dev

cat >"$(ab_profile_file dev)" <<'EOF'
VM_TYPE=qemu
EOF
# Valid, but not the supported host. Loading must succeed.
ab_load_profile dev >/dev/null
assert_eq "$(ab_cfg VM_TYPE)" "qemu"

assert_eq "$(ab_version_cmp 2.3.0 2.3.0)" "0"
assert_eq "$(ab_version_cmp 2.2.9 2.3.0)" "-1"
assert_eq "$(ab_version_cmp 2.4.0 2.3.0)" "1"
assert_eq "$(ab_extract_version 'limactl version 2.3.1')" "2.3.1"

printf 'ok config\n'
