.PHONY: setup lint syntax secrets-edit secrets-rekey converge bootstrap converge-test converge-test-stack converge-push converge-local converge-stack validate-stack backup-test zot-warm _guard-no-converge

setup:                ## install hooks + ansible collections
	pre-commit install
	install -m 0755 scripts/git-hooks/pre-push .git/hooks/pre-push
	ansible-galaxy collection install -r requirements.yml

lint:                 ## run all pre-commit hooks on all files
	pre-commit run --all-files

syntax:               ## ansible syntax check
	ansible-playbook ansible/playbooks/site.yml --syntax-check
	ansible-playbook ansible/playbooks/bootstrap.yml --syntax-check

secrets-edit:         ## edit an encrypted secret: make secrets-edit FILE=secrets/x.sops.yaml
	sops $(FILE)

secrets-rekey:        ## re-encrypt all secrets to current .sops.yaml recipients
	@for f in secrets/*.sops.yaml; do [ -e "$$f" ] && sops updatekeys -y "$$f"; done

bootstrap:            ## one-time push bootstrap (Plan 3)
	ansible-playbook ansible/playbooks/bootstrap.yml

# Refuse to start a converge while another (manual OR the box's ansible-pull) is
# already running site.yml — concurrent converges fight over the rootless systemd
# managers + podman and wedge each other. The [a]nsible-playbook trick keeps this
# pgrep from matching its own shell.
_guard-no-converge:
	@if pgrep -f '[a]nsible-playbook.*site\.yml' >/dev/null 2>&1; then \
		echo "ERROR: a converge is already in flight (manual or ansible-pull) — refusing to start another:"; \
		pgrep -af '[a]nsible-playbook.*site\.yml' | sed 's/^/  /'; \
		echo "Wait for it to finish (or stop it) before running another converge."; \
		exit 1; \
	fi

converge: _guard-no-converge            ## full converge (expanded by later plans)
	ansible-playbook ansible/playbooks/site.yml

converge-push: _guard-no-converge       ## push converge to inventory target; override HOST/USER/PORT/KEY/EXTRA_VARS as needed
	ansible-playbook ansible/playbooks/site.yml -i ansible/inventory/hosts.yml -l $${HOST:-dedi} $${REMOTE_USER:+-u $$REMOTE_USER} $${PORT:+-e ansible_port=$$PORT} $${KEY:+--private-key $$KEY} $${EXTRA_VARS:+$$EXTRA_VARS}

converge-local: _guard-no-converge      ## push converge from the target host itself
	SOPS_AGE_KEY_FILE=$${SOPS_AGE_KEY_FILE:-/etc/ansible/age/box.key} ansible-playbook ansible/playbooks/site.yml -i ansible/inventory/hosts.yml -l $${HOST:-dedi} -e ansible_connection=local $${EXTRA_VARS:+$$EXTRA_VARS}

converge-stack: _guard-no-converge      ## fast scoped converge of ONE stack, skips base roles (iteration only): make converge-stack STACK=observ
	SOPS_AGE_KEY_FILE=$${SOPS_AGE_KEY_FILE:-/etc/ansible/age/box.key} ansible-playbook ansible/playbooks/site.yml -i ansible/inventory/hosts.yml -l $${HOST:-dedi} -e ansible_connection=local --tags $${STACK:?set STACK=<name> e.g. observ} $${EXTRA_VARS:+$$EXTRA_VARS}

validate-stack:       ## fast no-VM static check of ONE stack (lint+render+quadlet): make validate-stack STACK=dns
	bash scripts/validate-stack.sh $${STACK:?set STACK=<name> e.g. dns}

converge-test:        ## boot a VM, bootstrap+converge, assert, check idempotence (needs BASE_DISK)
	bash provisioning/test/converge-test.sh

converge-test-stack:  ## scoped VM converge of ONE stack vs the converged checkpoint: make converge-test-stack STACK=observ
	STACK=$${STACK:?set STACK=<name> e.g. observ} bash provisioning/test/converge-test-stack.sh

zot-warm:             ## sync the host zot cache to the repo's current image pins
	bash provisioning/test/warm-zot-cache.sh

backup-test:          ## run the restore drill on the box (restic + Litestream)
	sudo /usr/local/sbin/vps-backup-test
