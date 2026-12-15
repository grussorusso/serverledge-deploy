#!/usr/bin/env bash
# End-to-end test on a fresh local VM (WP9.5): provision and deploy from scratch, a second run that must change
# nothing, a function call through the service, the fingerprint check (and that it catches a change), then the
# runner mode (no services) and teardown. Leaves the VM running for inspection; `make vm-down` removes it.
set -euo pipefail
cd "$(dirname "$0")/.."
vm=scripts/local-vm.sh
log=${TEST_VM_LOG:-$HOME/.cache/serverledge-deploy/test-vm}
mkdir -p "$log"
step() { printf '\n=== %s\n' "$*"; }
recap() { grep -E '^\S+ +: ok=' "$1"; }
changed() { recap "$1" | sed -n 's/.*changed=\([0-9]*\).*/\1/p' | paste -sd+ | bc; }

step "fresh VM"
$vm down >/dev/null
$vm up

step "site (provision + deploy, service mode)"
ansible-playbook playbooks/site.yml | tee "$log/site1.log" | recap /dev/stdin

step "site again: must change nothing"
ansible-playbook playbooks/site.yml >"$log/site2.log"
recap "$log/site2.log"
n=$(changed "$log/site2.log")
[ "$n" = 0 ] || { grep -B2 -A8 '^changed:' "$log/site2.log" | head -60; echo "not idempotent: $n changes" >&2; exit 1; }

step "Serverledge answers, a function runs"
$vm ssh 'set -e
  for i in $(seq 30); do curl -fs localhost:1323/status >/dev/null && break; sleep 1; done
  curl -fs localhost:1323/status; echo
  printf "def handler(params, context):\n    return {\"hello\": params.get(\"name\")}\n" > /tmp/hello.py
  serverledge-cli -H localhost -P 1323 create -f hello --memory 128 --src /tmp/hello.py --runtime python314 --handler hello.handler
  serverledge-cli -H localhost -P 1323 invoke -f hello -p name:vm'

step "fingerprint records the pinned build and images"
$vm ssh 'set -e; f=/etc/serverledge-testbed.json
  python3 -c "import json,sys; l=json.load(open(sys.argv[1]))[\"live\"]; assert l[\"images\"] and all(l[\"images\"].values()), l[\"images\"]; assert l[\"serverledge\"][\"commit\"]; print(l[\"serverledge\"][\"commit\"], list(l[\"images\"]))" $f'

step "fingerprint check passes"
ansible-playbook playbooks/facts.yml | recap /dev/stdin

step "fingerprint check catches a change (fingerprint file edited by hand)"
$vm ssh 'sudo python3 -c "import json;p=\"/etc/serverledge-testbed.json\";d=json.load(open(p));d[\"live\"][\"cpus\"]=999;json.dump(d,open(p,\"w\"))"'
if ansible-playbook playbooks/facts.yml >"$log/facts-bad.log"; then echo "facts did not fail" >&2; exit 1; fi
grep -o '"cpus": \[[^]]*\]' "$log/facts-bad.log" | head -1 || grep -A3 differs "$log/facts-bad.log" | head
ansible-playbook playbooks/provision.yml >/dev/null  # rewrites the fingerprint
ansible-playbook playbooks/facts.yml | recap /dev/stdin

step "runner mode: binaries only, no services"
ansible-playbook playbooks/site.yml -e serverledge_service=installed -e etcd_service=installed | tee "$log/installed.log" | recap /dev/stdin
$vm ssh 'set -e
  for u in serverledge etcd; do s=$(systemctl is-active $u || true); echo "$u: $s"; [ "$s" != active ]; done
  test ! -e /etc/systemd/system/serverledge.service
  [ -z "$(sudo docker ps -aq)" ] && echo "no containers"
  serverledge-cli --help >/dev/null && etcd --version | head -1
  sudo serverledge-testbed-facts --check >/dev/null && echo "fingerprint ok"'

step "teardown"
ansible-playbook playbooks/site.yml >/dev/null  # back to services, then tear them down
ansible-playbook playbooks/teardown.yml | tee "$log/teardown.log" | recap /dev/stdin
$vm ssh 'set -e
  for u in serverledge etcd; do s=$(systemctl is-active $u || true); echo "$u: $s"; [ "$s" != active ]; done
  test ! -e /var/lib/etcd && echo "etcd data wiped"
  [ -z "$(sudo docker ps -aq)" ] && echo "no containers"'

step "all checks passed (logs in $log)"
