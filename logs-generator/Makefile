.PHONY: docker-build
docker-build:
	docker build -t logs-generator .

.PHONY: docker-run
docker-run:
	docker run \
      -it \
      --rm \
      --name logs-generator \
      logs-generator

.PHONY: docker-run
docker-run-with-args:
	docker run \
      -it \
      --rm \
      --name logs-generator \
      logs-generator \
      --lines=50 \
      --line-length-mu=30 \
      --line-length-sigma=1 \
      --seed=42


.PHONY: local-build
local-build:
	uv sync --frozen

.PHONY: local-run
local-run:
	uv run --frozen python generate.py

.PHONY: local-run-with-args
local-run-with-args:
	uv run --frozen python generate.py --lines=50 --line-length-mu=30 --line-length-sigma=1 --seed=42
