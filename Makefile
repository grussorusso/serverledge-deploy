# serverledge-deploy. INVENTORY defaults to the local test VM (ansible.cfg); pass INVENTORY=path for a testbed.
INVENTORY ?=
ANSIBLE_ARGS ?=
inv := $(if $(INVENTORY),-i $(INVENTORY),)
playbook = ansible-playbook $(inv) $(ANSIBLE_ARGS)

.PHONY: help deps lint syntax provision deploy site facts teardown vm-up vm-down vm-ssh test-vm

help:
	@echo "deps       install pinned roles and collections into .galaxy/ (requirements.yml)"
	@echo "lint       yamllint, ansible-lint and syntax check"
	@echo "provision  playbooks/provision.yml   (host tuning, Docker, images, etcd, fingerprint)"
	@echo "deploy     playbooks/deploy.yml      (Serverledge at serverledge_ref, optional LB/monitoring)"
	@echo "site       provision + deploy"
	@echo "facts      compare every host with its fingerprint"
	@echo "teardown   stop services, remove Serverledge containers, wipe etcd data"
	@echo "vm-up / vm-down / vm-ssh   the throwaway local VM (scripts/local-vm.sh)"
	@echo "test-vm    fresh VM: site, idempotence check, facts, teardown (WP9.5)"

deps:
	ansible-galaxy role install -r requirements.yml -p .galaxy/roles
	ansible-galaxy collection install -r requirements.yml -p .galaxy/collections

syntax:
	for p in playbooks/*.yml; do ansible-playbook $(inv) --syntax-check $$p || exit 1; done

lint: syntax
	yamllint .
	ansible-lint

provision:
	$(playbook) playbooks/provision.yml
deploy:
	$(playbook) playbooks/deploy.yml
site:
	$(playbook) playbooks/site.yml
facts:
	$(playbook) playbooks/facts.yml
teardown:
	$(playbook) playbooks/teardown.yml

vm-up:
	scripts/local-vm.sh up
vm-down:
	scripts/local-vm.sh down
vm-ssh:
	scripts/local-vm.sh ssh

test-vm:
	scripts/test-vm.sh
