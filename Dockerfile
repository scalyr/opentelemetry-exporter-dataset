# TODO: We should eventually switch to the same multi stage + cross compilation build as in the other
# Dockerfile since it means much faster build times and much smaller Docker image
FROM --platform=$BUILDPLATFORM golang:1.26@sha256:6e59e17a20f13c102e49d82dffab66d41cffe6c266b225d82794328aea859ab5 AS builder

# Needed since otel relies on ca-certs.crt bundle for cert validation
RUN apt-get update && apt-get install -y ca-certificates && update-ca-certificates

# install builder
RUN go install go.opentelemetry.io/collector/cmd/builder@v0.166.0

# copy source files, so we rebuild images when something changes
COPY dataset-go/ ./dataset-go/
COPY scalyr-opentelemetry-collector-contrib/ ./scalyr-opentelemetry-collector-contrib/

# copy build configuration
COPY otelcol-builder.yaml .

# build it
RUN CGO_ENABLED=0 GOOS=linux GOARCH=${TARGETARCH} $GOPATH/bin/builder --config=otelcol-builder.yaml

##
## Runtime image
##
# NOTE: For tests, etc. we need access to various tools so we can't use small scratch image
FROM --platform=$BUILDPLATFORM debian:13-slim@sha256:8aa5a7bf5a1955bddbe7d74fcdd0b91ab30e74362a8b73af672b0481b35b44a0

WORKDIR /

COPY --from=builder /go/otelcol-dataset/otelcol-dataset /otelcol-dataset/otelcol-dataset
COPY --from=builder /etc/ssl/certs/ca-certificates.crt /etc/ssl/certs/ca-certificates.crt

ENTRYPOINT ["otelcol-dataset/otelcol-dataset"]
