#!/usr/bin/env bash
# A throwaway Ubuntu 24.04 VM for testing the playbooks (inventories/local): plain QEMU/KVM as the current user,
# no libvirt. Every `up` starts from the pristine cloud image, so provisioning is always tested from scratch.
#
#   scripts/local-vm.sh up | down | ssh [CMD...] | status
#
# SSH: 127.0.0.1:2222, user ubuntu, key ~/.cache/serverledge-deploy/vm/id_ed25519. Size: VM_CPUS (4), VM_MEM (4096 MB),
# VM_DISK (20G).
set -euo pipefail

cache=${XDG_CACHE_HOME:-$HOME/.cache}/serverledge-deploy
images=$cache/images
vm=$cache/vm
base_url=https://cloud-images.ubuntu.com/releases/noble/release
image=ubuntu-24.04-server-cloudimg-amd64.img
port=${VM_SSH_PORT:-2222}
key=$vm/id_ed25519
ssh_opts=(-i "$key" -p "$port" -o StrictHostKeyChecking=no -o UserKnownHostsFile=/dev/null -o LogLevel=ERROR
          -o ConnectTimeout=5)

running() { [ -f "$vm/qemu.pid" ] && kill -0 "$(cat "$vm/qemu.pid")" 2>/dev/null; }

fetch_image() {
    mkdir -p "$images"
    [ -f "$images/$image" ] && return
    curl -fsSL -o "$images/SHA256SUMS" "$base_url/SHA256SUMS"
    curl -fL -o "$images/$image.part" "$base_url/$image"
    (cd "$images" && mv "$image.part" "$image" && grep " \*\?$image\$" SHA256SUMS | sha256sum -c --quiet)
}

up() {
    if running; then echo "already running (pid $(cat "$vm/qemu.pid"))"; return; fi
    fetch_image
    mkdir -p "$vm"
    [ -f "$key" ] || ssh-keygen -q -t ed25519 -N "" -C serverledge-deploy-vm -f "$key"
    rm -f "$vm/disk.qcow2" "$vm/seed.iso"
    qemu-img create -q -f qcow2 -F qcow2 -b "$images/$image" "$vm/disk.qcow2" "${VM_DISK:-20G}"
    seed=$(mktemp -d)
    cat >"$seed/user-data" <<UD
#cloud-config
hostname: sld-vm1
users:
  - name: ubuntu
    sudo: ALL=(ALL) NOPASSWD:ALL
    shell: /bin/bash
    ssh_authorized_keys:
      - $(cat "$key.pub")
UD
    printf 'instance-id: sld-vm1-%s\nlocal-hostname: sld-vm1\n' "$(date +%s)" >"$seed/meta-data"
    genisoimage -quiet -output "$vm/seed.iso" -volid cidata -joliet -rock "$seed/user-data" "$seed/meta-data"
    rm -rf "$seed"
    qemu-system-x86_64 -name sld-vm1 -machine q35,accel=kvm -cpu host \
        -smp "${VM_CPUS:-4}" -m "${VM_MEM:-4096}" \
        -drive file="$vm/disk.qcow2",if=virtio -drive file="$vm/seed.iso",if=virtio,media=cdrom \
        -netdev user,id=n0,hostfwd=tcp:127.0.0.1:"$port"-:22 -device virtio-net-pci,netdev=n0 \
        -display none -serial file:"$vm/console.log" -daemonize -pidfile "$vm/qemu.pid"
    echo -n "booting"
    for _ in $(seq 120); do
        if ssh "${ssh_opts[@]}" ubuntu@127.0.0.1 'cloud-init status --wait >/dev/null 2>&1; true' 2>/dev/null; then
            echo " up: ssh -p $port ubuntu@127.0.0.1 (key $key)"
            return
        fi
        echo -n .
        sleep 2
    done
    echo " no SSH after 4 minutes; see $vm/console.log" >&2
    exit 1
}

down() {
    if running; then
        kill "$(cat "$vm/qemu.pid")"
        for _ in $(seq 20); do running || break; sleep 0.5; done
    fi
    rm -f "$vm/qemu.pid" "$vm/disk.qcow2" "$vm/seed.iso"
    echo down
}

case ${1:-} in
    up) up ;;
    down) down ;;
    ssh) shift; exec ssh "${ssh_opts[@]}" ubuntu@127.0.0.1 "$@" ;;
    status) if running; then echo "running (pid $(cat "$vm/qemu.pid"))"; else echo stopped; fi ;;
    *) sed -n '2,9p' "$0" >&2; exit 2 ;;
esac
