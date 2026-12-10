# Copyright 2023 SentinelOne, Inc.
#
# Licensed under the Apache License, Version 2.0 (the "License");
# you may not use this file except in compliance with the License.
# You may obtain a copy of the License at
#
#      http://www.apache.org/licenses/LICENSE-2.0
#
# Unless required by applicable law or agreed to in writing, software
# distributed under the License is distributed on an "AS IS" BASIS,
# WITHOUT WARRANTIES OR CONDITIONS OF ANY KIND, either express or implied.
# See the License for the specific language governing permissions and
# limitations under the License.

# build options are from https://github.com/open-telemetry/opentelemetry-collector-contrib/blob/main/Makefile.Common
# to make out library compatible with open telemetry

SHELL = /bin/bash
ifeq ($(shell uname -s),Windows)
	.SHELLFLAGS = /e /o pipefile /c
else
	.SHELLFLAGS = -e -o pipefail -c
endif

.PHONY: docker-build
docker-build: exporter-docker-build

.PHONY: exporter-docker-build
exporter-docker-build:
	docker build -t otelcol-dataset -f Dockerfile.contrib_datasetexporter_latest .

.PHONY: exporter-docker-run
exporter-docker-run:
	docker run \
      -v $$( pwd )/config.yaml:/config.yaml \
      -p 4318:4318 \
      -it \
      --rm \
      --env DATASET_URL \
      --env DATASET_API_KEY \
      --name otelcol-dataset \
      otelcol-dataset --config /config.yaml

.PHONY: exporter-docker-official-run
exporter-docker-official-run:
	VERSION=$$(go -C versions list -m -f '{{.Version}}' go.opentelemetry.io/collector/cmd/builder | cut -c2-); \
	test -n "$${VERSION}" || { echo "cannot read the OTel version from versions/go.mod"; exit 1; }; \
	docker pull otel/opentelemetry-collector-contrib:$${VERSION}; \
	docker run \
      -v $$( pwd )/config.yaml:/config.yaml \
       -p 4318:4318 \
       -it \
       --rm \
       --env DATASET_URL \
       --env DATASET_API_KEY \
       --name otelcol-dataset-official \
       otel/opentelemetry-collector-contrib:$${VERSION} --config /config.yaml

.PHONY: push-log
# NOTE: BSD date on OSX doesn't support %N modified so we fall back to gnu date (if available)
push-log:
	command -v gdate >/dev/null || [ "$$(uname -s)" != Darwin ] || { echo "Install GNU coreutils (gdate): brew install coreutils"; exit 1; }; \
     if [ "x$(MSG)" = "x" ]; then                            \
      echo "Use make push-log MSG='some msg'";               \
      exit 1;                                                \
    fi;                                                      \
    if [ "x$(TS)" = "x" ]; then                              \
      TS=`gdate "+%s%N" 2> /dev/null || date "+%s%N"`;       \
    else                                                     \
      TS="$(TS)";                                            \
    fi;                                                      \
    S=`date "+%S"`;                                          \
    echo "Using: MSG=$(MSG); TS: $${TS}; S: $${S}";          \
    curl -i http://127.0.0.1:4318/v1/logs -H                 \
      'Content-Type: application/json'                       \
      -d '                                                   \
    {                                                        \
    "resourceLogs": [                                        \
      {                                                      \
        "resource": {                                        \
            "attributes": [                                  \
              {                                              \
                "key": "dummy",                              \
                "value": {                                   \
                  "stringValue": "foo"                       \
                }                                            \
              }                                              \
            ]                                                \
        },                                                   \
        "scopeLogs": [                                       \
          {                                                  \
            "logRecords": [                                  \
              {                                              \
                "timeUnixNano": "'$${TS}'",                  \
                "body": {                                    \
                  "stringValue": "$(MSG) - '$${TS}'"         \
                },                                           \
                "attributes": [                              \
                  {                                          \
                    "key": "app",                            \
                    "value": {                               \
                      "stringValue": "server"                \
                    }                                        \
                  },                                         \
                  {                                          \
                    "key": "instance_num",                   \
                    "value": {                               \
                      "intValue": "1"                        \
                    }                                        \
                  },                                         \
                  {                                          \
                    "key": "container_id",                   \
                    "value": {                               \
                      "stringValue": "cont_'$${S}'"          \
                    }                                        \
                  }                                          \
                ]                                            \
              }                                              \
            ]                                                \
          }                                                  \
        ]                                                    \
      }                                                      \
    ]                                                        \
    }'

.PHONY: push-logs
push-logs:
	echo "Use make push-logs MSG='message' SLEEP=4 COUNT=10 for better control"
	if [ "x$(MSG)" = "x" ]; then                             \
      echo "Use make push-logs MSG='some msg'";               \
      exit 1;                                                \
    fi; \
	if [ "x$(COUNT)" == "x" ]; then \
		COUNT=30; \
	else \
		COUNT=$(COUNT); \
	fi; \
	if [ "x$(SLEEP)" == "x" ]; then \
		SLEEP=10; \
	else \
		SLEEP=$(SLEEP); \
	fi; \
	for i in `seq 1 $${COUNT}`; do              \
	  make push-log MSG="$(MSG) - $${i}"; \
	  sleep "$${SLEEP}";                   \
	done;

.PHONY: push-linked-trace-with-logs
push-linked-trace-with-logs:
	command -v gdate >/dev/null || [ "$$(uname -s)" != Darwin ] || { echo "Install GNU coreutils (gdate): brew install coreutils"; exit 1; }; \
	TS=`gdate "+%s%N" 2> /dev/null || date "+%s%N"`; \
	REP=`echo $${TS} | cut -c 1-9`; \
	sed -r "s/111111111/$${REP}/" data/logs.json > logs.json; \
	sed -r "s/111111111/$${REP}/" data/traces.json > traces.json; \
	curl -X POST -H "Content-Type: application/json" -d @logs.json -i localhost:4318/v1/logs; \
	curl -X POST -H "Content-Type: application/json" -d @traces.json -i localhost:4318/v1/traces; \
	echo; \
	echo "Search for traceId: "; \
	grep -H traceId logs.json traces.json; \
	echo "Search for spanId: "; \
	grep -H spanId logs.json traces.json; \
	echo "Search for : $${REP}";
