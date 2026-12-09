#!/usr/bin/env bash
set -Eeuo pipefail
repo="$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")/../.." && pwd)"
source "$repo/deepseek-harness/deploy/common.sh"
deploy_is_macos() { return 1; }
host_ipv4_addresses() { printf '%s\n' 127.0.0.1 192.168.1.23 10.10.30.12 192.168.1.23; }
ip() { printf '%s\n' '1.1.1.1 via 10.10.30.1 dev eth0 src 10.10.30.12'; }
for value in 0.0.0.0 127.0.0.1 255.255.255.255; do valid_ip "$value"; done
for value in '' 256.0.0.0 1.2.3 01.2.3.4 1.2.3.4/24 '1.2.3.4:80'; do
  if valid_ip "$value"; then echo '无效 IPv4 被接受' >&2; exit 1; fi
done
DSH_BIND_IP=0.0.0.0 DSH_PORT=3080
prepare_access_authorities
[[ "$DSH_PUBLIC_AUTHORITY" == 10.10.30.12:3080 ]]
[[ "$DSH_TRUSTED_AUTHORITIES" == 127.0.0.1:3080,192.168.1.23:3080,10.10.30.12:3080 ]]
DSH_PORT=80
prepare_access_authorities
[[ "$DSH_PUBLIC_AUTHORITY" == 10.10.30.12 ]]
[[ "$DSH_TRUSTED_AUTHORITIES" == 127.0.0.1,192.168.1.23,10.10.30.12 ]]
DSH_BIND_IP=127.0.0.1 DSH_PORT=3080
prepare_access_authorities
[[ "$DSH_PUBLIC_AUTHORITY" == 127.0.0.1:3080 && "$DSH_TRUSTED_AUTHORITIES" == "$DSH_PUBLIC_AUTHORITY" ]]
echo 'IPv4 绑定与访问地址回归通过'
