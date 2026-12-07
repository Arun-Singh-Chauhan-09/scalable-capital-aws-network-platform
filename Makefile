.PHONY: test lint validate matrix fmt tf-validate check

test:
	pytest -q

lint:
	ruff check .

validate:
	python -m netcheck validate network.yaml

matrix:
	python -m netcheck matrix network.yaml

fmt:
	terraform fmt -recursive terraform

tf-validate:
	for d in terraform/live terraform/modules/*; do \
	  terraform -chdir=$$d init -backend=false -input=false >/dev/null && terraform -chdir=$$d validate || exit 1; \
	done

check: lint test validate tf-validate
