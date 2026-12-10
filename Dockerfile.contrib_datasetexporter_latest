# Builds an opentelemetry-collector-contrib compatible image: upstream's
# otelcol-contrib distribution with github.com/scalyr/dataset-go replaced by its
# latest release. Every version comes from versions/go.mod (bumped by Dependabot)
# or the base image below (also bumped by Dependabot); nothing here is pinned by
# hand.

##
## Builder image
##
# GOTOOLCHAIN=local: the published binary is compiled by this digest-pinned Go
# only. A collector release that needs a newer Go fails here until Dependabot
# bumps the image, instead of silently downloading another toolchain.
FROM --platform=$BUILDPLATFORM golang:1.27@sha256:a9a48511c94092783cd3f8021dc1588e1a8c38c7a1a1365dc14014785c9da7bc AS builder
ENV GOTOOLCHAIN=local

ARG TARGETARCH

WORKDIR /build

COPY versions/ versions/
COPY scripts/render-manifest.sh scripts/

# The builder and opentelemetry-collector-releases are tagged together, so the
# builder's version is also the releases tag to build.
RUN --mount=type=cache,target=/go/pkg/mod --mount=type=cache,target=/root/.cache/go-build \
    OTEL_VERSION=$(go -C versions list -m -f '{{.Version}}' go.opentelemetry.io/collector/cmd/builder) \
 && DATASET_GO_VERSION=$(go -C versions list -m -f '{{.Version}}' github.com/scalyr/dataset-go) \
 && echo "Building OTel ${OTEL_VERSION} with dataset-go ${DATASET_GO_VERSION}" \
 && git -c advice.detachedHead=false clone -q --depth 1 --branch "${OTEL_VERSION}" \
      https://github.com/open-telemetry/opentelemetry-collector-releases.git releases \
 && scripts/render-manifest.sh releases/distributions/otelcol-contrib/manifest.yaml \
      "${OTEL_VERSION}" "${DATASET_GO_VERSION}" > releases/distributions/otelcol-contrib/manifest.datasetexporter-latest.yaml \
 # The manifest replaces go.opentelemetry.io/obi with a local directory that
 # this upstream script downloads (checksum-verified) and unpacks.
 && releases/scripts/prepare-obi.sh otelcol-contrib

# Run from the distribution directory: the obi replace is relative to it.
WORKDIR /build/releases/distributions/otelcol-contrib
# The builder itself runs on the build platform; only the collector is cross-compiled.
# It downloads several hundred modules, and proxy.golang.org drops an HTTP/2
# stream now and then; the module cache keeps what was fetched, so a retry only
# fetches the rest.
RUN --mount=type=cache,target=/go/pkg/mod --mount=type=cache,target=/root/.cache/go-build \
    builder=$(go -C /build/versions tool -n builder) \
 && for attempt in 1 2 3; do \
      CGO_ENABLED=0 GOOS=linux GOARCH=${TARGETARCH} "${builder}" --config=manifest.datasetexporter-latest.yaml \
        && break; \
      [ "${attempt}" = 3 ] && exit 1; \
      echo "builder failed (attempt ${attempt}), retrying"; \
    done \
 && test -x _build/otelcol-contrib-datasetexporter-latest

##
## Runtime image
##
FROM scratch AS runtime

ARG USER_UID=10001
USER ${USER_UID}

WORKDIR /

COPY --from=builder /etc/ssl/certs/ca-certificates.crt /etc/ssl/certs/ca-certificates.crt
COPY --from=builder --chmod=755 /build/releases/distributions/otelcol-contrib/_build/otelcol-contrib-datasetexporter-latest /otelcol-contrib
COPY --from=builder /build/releases/distributions/otelcol-contrib/config.yaml /etc/otelcol-contrib/config.yaml

ENTRYPOINT ["/otelcol-contrib"]
CMD ["--config", "/etc/otelcol-contrib/config.yaml"]
EXPOSE 4317 4318 55679
