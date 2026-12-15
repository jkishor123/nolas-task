# Local checks for the Nolas homework. Activate the venv first: source .venv/bin/activate
export TF_PLUGIN_CACHE_DIR := $(HOME)/.cache/nolas-tf-plugins
$(shell mkdir -p $(TF_PLUGIN_CACHE_DIR))

TOOLS   := terraform kind kubectl helm docker tflint checkov trivy kubeconform gitleaks
# Optional: no make target needs them (shellcheck runs in a container; CI runs actionlint). Handy for editing.
OPTIONAL_TOOLS := shellcheck actionlint
MODULES := $(notdir $(wildcard terraform/modules/*))
ENVS    := cloud
ENV_VARS := dev prod

.PHONY: help test-host doctor test test-modules test-envs guard-no-ssh-key check-eks-order emulator-up emulator-down state state-list check-state test-app test-chart image cluster-up deploy verify drill down

help:
	@echo "make doctor        which tools are missing"
	@echo "make test          every offline check (activate the venv first)"
	@echo "make cluster-up    create the kind cluster and platform   (terraform apply, asks to confirm)"
	@echo "make deploy        build the image and install the chart"
	@echo "make verify        end-to-end mail check through the ingress"
	@echo "make drill         break the SMTP sink, watch alert and logs, recover"
	@echo "make down          remove the app and destroy the cluster (terraform destroy)"
	@echo "make state         regenerate the emulator state file (Moto)"

doctor:
	@missing=0; \
	for t in $(TOOLS); do \
	  if command -v $$t >/dev/null 2>&1; then printf "%-12s ok\n" $$t; \
	  else printf "%-12s MISSING\n" $$t; missing=1; fi; \
	done; \
	docker info >/dev/null 2>&1 || { echo "docker daemon not running"; missing=1; }; \
	for t in $(OPTIONAL_TOOLS); do \
	  if command -v $$t >/dev/null 2>&1; then printf "%-12s ok (optional)\n" $$t; \
	  else printf "%-12s not installed (optional)\n" $$t; fi; \
	done; \
	command -v checkov >/dev/null 2>&1 || echo "hint: checkov lives in the venv: source .venv/bin/activate && pip install checkov"; \
	exit $$missing

test: test-modules test-envs guard-no-ssh-key check-eks-order test-app test-chart test-host

test-modules:
	@set -e; for m in $(MODULES); do \
	  echo "=== $$m ==="; \
	  cd terraform/modules/$$m; \
	  terraform fmt -check -recursive; \
	  terraform init -backend=false -input=false >/dev/null; \
	  terraform validate; \
	  terraform test; \
	  tflint; \
	  checkov -d . --framework terraform --quiet --compact; \
	  cd ../../..; \
	done

# An environment is tested once per variable file, because a test file cannot read tfvars itself.
test-envs:
	@set -e; for e in $(ENVS); do \
	  echo "=== envs/$$e ==="; \
	  cd terraform/envs/$$e; \
	  terraform fmt -check -recursive; \
	  terraform init -backend=false -input=false >/dev/null; \
	  terraform validate; \
	  for v in $(ENV_VARS); do echo "-- $$v.tfvars"; terraform test -var-file=$$v.tfvars; done; \
	  tflint; \
	  checkov -d . --framework terraform --quiet --compact; \
	  cd ../../..; \
	done

# The runner host is managed through Session Manager only: no SSH key pair.
guard-no-ssh-key:
	@if grep -rn --include='*.tf' key_name terraform/modules/runner-host 2>/dev/null; then \
	  echo "key_name found in runner-host: use Session Manager only"; exit 1; fi

# Creation order of the EKS module (a wrong order makes a real apply hang; mocks cannot see it).
check-eks-order:
	@python3 -I scripts/check_eks_order.py

# ── Local emulator (Moto) and the committed state file ─────────────────────
# `make state` applies the dev environment to a throwaway Moto server, never to real AWS,
# and writes terraform/envs/emulator/terraform.tfstate. Needs the venv (moto_server).
EMU_PORT := 5555
EMU_URL  := http://127.0.0.1:$(EMU_PORT)

emulator-up:
	@if curl -fs $(EMU_URL)/moto-api/ >/dev/null 2>&1; then echo "moto already running"; \
	else MOTO_IAM_LOAD_MANAGED_POLICIES=true moto_server -H 127.0.0.1 -p $(EMU_PORT) >/dev/null 2>&1 & echo $$! > .moto.pid; sleep 3; echo "moto started (pid $$(cat .moto.pid))"; fi

emulator-down:
	@if [ -f .moto.pid ]; then kill $$(cat .moto.pid) 2>/dev/null; rm -f .moto.pid; echo "moto stopped"; else echo "no moto started by make"; fi

state: emulator-up
	@curl -fs -X POST $(EMU_URL)/moto-api/reset >/dev/null
	@cd terraform/envs/emulator && rm -f terraform.tfstate terraform.tfstate.backup && \
	  terraform init -input=false >/dev/null && \
	  terraform apply -auto-approve -input=false -var-file=../cloud/dev.tfvars -var emulator_url=$(EMU_URL) -var runner_detailed_monitoring=false -var enable_eks=false
	@echo "wrote terraform/envs/emulator/terraform.tfstate"

state-list:
	@terraform -chdir=terraform/envs/emulator state list

# Checks security rules and wiring against what Terraform recorded in the generated state.
check-state:
	@python3 -I scripts/check_state.py terraform/envs/emulator/terraform.tfstate

# ── App and chart ──────────────────────────────────────────────────────────
test-app:
	@cd app && ../.venv/bin/python -I -m unittest discover -s tests && rm -rf __pycache__ tests/__pycache__

test-chart:
	@helm lint charts/mailer
	@helm template mailer charts/mailer -n mailer | kubeconform -strict -summary -ignore-missing-schemas

# ── Runner host bootstrap: static checks, then the script run twice in an Amazon Linux 2023 container ──
test-host:
	@./host/test-static.sh
	@./host/test-bootstrap.sh

# ── Local cluster (kind). Run these yourself; `cluster-up` applies Terraform to your machine. ──
CLUSTER := nolas
IMAGE   := mailer:0.1.2

image:
	docker build -t $(IMAGE) app

cluster-up:
	cd terraform/envs/local && terraform init -input=false && terraform apply

deploy: image
	kind load docker-image $(IMAGE) --name $(CLUSTER)
	kubectl apply -f deploy/clusterissuer.yaml
	helm upgrade --install mailer charts/mailer -n mailer --create-namespace --wait --timeout 3m

verify:
	@./scripts/verify.sh

drill:
	@./scripts/drill.sh

down:
	-helm uninstall mailer -n mailer
	cd terraform/envs/local && terraform destroy
