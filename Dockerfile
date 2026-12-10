# TODO: We should eventually switch to the same multi stage + cross compilation build as in the other
# Dockerfile since it means much faster build times and much smaller Docker image
FROM --platform=$BUILDPLATFORM golang:1.21 as builder

ARG TARGETARCH

# Needed since otel relies on ca-certs.crt bundle for cert validation
RUN apt-get update && apt-get install -y ca-certificates && update-ca-certificates

# install builder
RUN go install go.opentelemetry.io/collector/cmd/builder@v0.106.1

# The sources were vendored here as git subtrees until they were removed; they
# are now fetched at the same commits, so the image content is unchanged. Bump a
# SHA to build from newer sources.
ARG DATASET_GO_SHA=085966209641356e493495613153a16ce86c9930
# datasetexporter-latest of https://github.com/scalyr/opentelemetry-collector-contrib
ARG CONTRIB_FORK_SHA=5f4d1981242dc4a2888fa8d6f9a9da700bd01357
RUN git init -q dataset-go \
 && git -C dataset-go fetch -q --depth 1 https://github.com/scalyr/dataset-go.git "${DATASET_GO_SHA}" \
 && git -C dataset-go checkout -q FETCH_HEAD
# Only the exporter: Go ignores the replaces in its go.mod, so the other contrib
# modules come from the module proxy at the versions the builder config pins.
RUN git init -q scalyr-opentelemetry-collector-contrib \
 && cd scalyr-opentelemetry-collector-contrib \
 && git sparse-checkout set exporter/datasetexporter \
 && git fetch -q --depth 1 --filter=blob:none https://github.com/scalyr/opentelemetry-collector-contrib.git "${CONTRIB_FORK_SHA}" \
 && git checkout -q FETCH_HEAD

# copy build configuration
COPY otelcol-builder.yaml .

# build it
RUN CGO_ENABLED=0 GOOS=linux GOARCH=${TARGETARCH} $GOPATH/bin/builder --config=otelcol-builder.yaml

##
## Runtime image
##
# NOTE: For tests, etc. we need access to various tools so we can't use small scratch image
FROM debian:bullseye-slim

WORKDIR /

COPY --from=builder /go/otelcol-dataset/otelcol-dataset /otelcol-dataset/otelcol-dataset
COPY --from=builder /etc/ssl/certs/ca-certificates.crt /etc/ssl/certs/ca-certificates.crt

ENTRYPOINT ["otelcol-dataset/otelcol-dataset"]
