# serverledge-deploy

Ansible playbooks that provision hosts and deploy [Serverledge](https://github.com/serverledge-faas/serverledge)
from a pinned commit. Deployment only: experiments live in the projects that run them.

Each host gets a **fingerprint**, `/etc/serverledge-testbed.json`, that records what a measurement depends on:
Serverledge commit and binary hashes, etcd and Docker versions, runtime image IDs, kernel, CPU model and governor,
swap, and this repository's commit. `playbooks/facts.yml`, or an experiment runner over SSH, compares it with the
live values before using the host.

## Quick start

On the controller you need `ansible-core` (≥ 2.16), `git` and `go`; Serverledge is built here, not on the hosts.
The managed hosts are Debian or Ubuntu with `python3` and passwordless `sudo`.

```sh
make deps                                  # pinned roles and collections -> .galaxy/
make lint                                  # syntax check, yamllint, ansible-lint

cp inventories/example/hosts.yml ~/testbed.yml   # edit: addresses, groups, serverledge_ref
make site INVENTORY=~/testbed.yml          # provision + deploy
make facts INVENTORY=~/testbed.yml         # every host still matches its fingerprint?
make teardown INVENTORY=~/testbed.yml      # stop services, remove containers, wipe etcd data
```

Without `INVENTORY`, the targets use `inventories/local/hosts.yml`: a throwaway VM that `make vm-up` starts with plain
QEMU/KVM (no libvirt) from the Ubuntu 24.04 cloud image. `make test-vm` runs the whole cycle on a fresh VM:
provision, a second run that must change nothing, a function call, the fingerprint check, the runner mode and teardown.

Real inventories hold addresses: keep them outside the repository, or in `inventories/private/` (gitignored).

## Layout

```
ansible.cfg, Makefile, requirements.yml (pinned: geerlingguy.docker, community.docker, ansible.posix)
inventories/example/   documented example (groups and the runner-mode variables)
inventories/local/     the local test VM
playbooks/
  provision.yml   host tuning, Docker, runtime images, etcd, controller access, fingerprint (rare, idempotent)
  controller.yml  SSH access from the `controller` group to every host (imported by provision.yml)
  deploy.yml      Serverledge on the nodes; optional load balancer and monitoring; fingerprint
  site.yml        provision + deploy
  facts.yml       compare every host with its fingerprint; changes nothing
  teardown.yml    stop services, remove Serverledge's containers, wipe etcd data
roles/            host_tuning, etcd, serverledge, serverledge_lb, monitoring, testbed_fingerprint
scripts/          build-serverledge.sh (controller build), local-vm.sh, test-vm.sh
```

## Groups

| Group | Hosts | Gets |
|---|---|---|
| `nodes` | Serverledge nodes | Docker, pinned runtime images, etcd binaries, Serverledge |
| `etcd` | etcd server(s) | an etcd service (the first one is the nodes' etcd endpoint) |
| `loadgen` | load-generator hosts | host tuning and fingerprint only |
| `controller` | optional: where an experiment runner runs | its own SSH key, authorized on every host; every host's key in its `known_hosts` (`playbooks/controller.yml`) |
| `lb`, `monitoring` | optional | load balancer; Prometheus + Pushgateway |

Every host gets `host_tuning` and the fingerprint.

## Service modes

* `serverledge_service: enabled` (default): a `serverledge` systemd unit runs the node with `serverledge_config`.
  It stops with **SIGINT**, the only signal on which Serverledge removes its containers.
* `serverledge_service: installed`: binaries and images only, and no unit. Use this for experiment runners that
  start a fresh node per run with their own configuration. Switching to it stops and removes an existing unit.

`etcd_service` works the same way. It defaults to `enabled` on the `etcd` group and `installed` (binaries only)
elsewhere.

## Main variables

| Variable | Default | Meaning |
|---|---|---|
| `serverledge_repo` | upstream GitHub | Git URL or local clone, read on the controller |
| `serverledge_ref` | (required) | Commit, tag or branch. It is resolved to a commit, which is what gets recorded. Pin a commit for measurements |
| `serverledge_prebuilt_dir` | — | Use prebuilt binaries instead (the layout of `scripts/build-serverledge.sh`) |
| `serverledge_config` | pool = 75 % of memory, all CPUs, queue 0 | Flat Serverledge keys for the service |
| `serverledge_runtime_images` | python314 by digest | Pulled by digest, tagged `:latest`. Serverledge pulls only missing images, so the tag stays pinned |
| `etcd_version` | 3.5.16 | Needs an entry in `etcd_sha256`: downloads are checksummed |
| `etcd_max_request_bytes` | 10 MiB | Function code is stored in etcd |
| `host_tuning_cpu_governor` | `performance` | Applied at boot where cpufreq exists |
| `host_tuning_smt` | `null` (left alone) | `"on"` or `"off"` (quoted): the kernel's SMT switch, now and at every boot before Docker. `"off"` takes every core's sibling threads offline (one CPU per core); in a VM, the guest's view of its topology. See [CPU profiles](#cpu-profiles) |
| `host_tuning_swap_off` | `true` | |
| `host_tuning_time_sync` | `chrony` | Client and server timestamps are compared |
| `host_tuning_auto_updates_off` | `true` | Debian/Ubuntu: apt periodic updates and upgrades off, apt-daily timers disabled |
| `host_tuning_docker_daemon` | `local` log driver, 10 MB | `/etc/docker/daemon.json` |
| `testbed_docker_users` | `[ansible_user]` | Users added to the `docker` group |

Serverledge binaries are static (`CGO_ENABLED=0`), so they run whatever the hosts' glibc. They are built with
`-trimpath` and checked to carry the requested commit and an unmodified tree. They are cached in
`~/.cache/serverledge-deploy/serverledge/<commit>/` and installed in `/opt/serverledge/<commit>/`, with
`/opt/serverledge/current` and `/usr/local/bin` links.

## CPU profiles

With `host_tuning_smt` a node runs in one of two profiles: SMT on (every hardware thread is a CPU) or off (one
CPU per core, the siblings offline). Function containers interfere much more when they share a core, so
measurements on the two are not comparable. To switch a node, set the variable for it in the inventory and
provision again; no reboot is needed:

```
# inventory: nodes: vars: host_tuning_smt: "off"
make provision INVENTORY=~/testbed.yml ANSIBLE_ARGS="--limit nodes"
```

Serverledge's `container.pool.cpus` defaults to the number of CPUs online when Serverledge starts, so a node
started after the switch sees the new count. The fingerprint records the switch (`smt`) and the topology, so a
host that changes profile no longer matches its file until it is provisioned again.

## Fingerprint

`/usr/local/sbin/serverledge-testbed-facts` (Python, standard library only) prints the live values.
`--write` updates the file (only if something changed), and `--check` compares the two and exits 3 on any
difference. The file:

```json
{
 "schema": 3,
 "host": "edge1",
 "deploy": {"repo": "serverledge-deploy", "commit": "…", "dirty": false},
 "live": {
  "os": "Ubuntu 24.04.5 LTS", "kernel": "6.8.0-155-generic", "virtualization": "kvm", "cpu_model": "…", "cpus": 4,
  "cpu_topology": {"sockets": 1, "cores": 2, "threads_per_core": 2, "siblings": ["0-1", "2-3"]}, "smt": "on",
  "mem_total_gib": 4, "swap_total_gib": 0, "cpu_governor": null, "cpu_epp": null, "clocksource": "kvm-clock",
  "docker": "29.10.2", "docker_daemon": {"log-driver": "local", "log-opts": {"max-size": "10m"}},
  "etcd": "3.5.16",
  "serverledge": {"commit": "8e7f796…", "go": "go1.26…", "sha256": {"serverledge": "…", "serverledge-cli": "…", "serverledge-lb": "…"}},
  "images": {"grussorusso/serverledge-python314": "sha256:…"},
  "units": {"serverledge": "not-found", "etcd": "not-found", "docker": "enabled", "apt-daily.timer": "disabled",
           "apt-daily-upgrade.timer": "disabled"}
 }
}
```

`deploy.dirty` is true when the playbooks ran from a checkout with uncommitted changes.
