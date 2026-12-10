# Local shortcuts. CI uses the same scripts, so "works on my machine" == "works in CI".
ENV ?= dev
REGION ?= ap-southeast-2
export AWS_REGION := $(REGION)
STATE_BUCKET ?= $(shell cd bootstrap && terraform output -raw state_bucket 2>/dev/null)

.PHONY: install test lint build bootstrap init plan apply deploy url destroy

install:
	python3 -m venv .venv && .venv/bin/pip install -r requirements-dev.txt

test:
	.venv/bin/pytest -q

lint:
	.venv/bin/ruff check . && .venv/bin/ruff format --check . && terraform fmt -check -recursive

build:
	scripts/build.sh

bootstrap:   ## one-time: state bucket, GitHub OIDC, deploy role, budget
	cd bootstrap && terraform init && terraform apply -var budget_email=$(BUDGET_EMAIL)

init:
	cd infra && terraform init -reconfigure \
	  -backend-config="bucket=$(STATE_BUCKET)" \
	  -backend-config="key=launchpad/$(ENV).tfstate" \
	  -backend-config="region=$(REGION)"

plan: build init
	cd infra && terraform plan -var-file=envs/$(ENV).tfvars

apply: build init
	cd infra && terraform apply -var-file=envs/$(ENV).tfvars

deploy: build
	scripts/deploy.sh $$(cd infra && terraform output -raw function_name) dist/package.zip \
	  $$(cd infra && terraform output -raw api_url) $$(cd infra && terraform output -raw errors_alarm_name)

url:
	@cd infra && terraform output -raw api_url

destroy: init
	cd infra && terraform destroy -var-file=envs/$(ENV).tfvars
