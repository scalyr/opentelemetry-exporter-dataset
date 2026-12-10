//go:build tools

// Package versions pins, for Dependabot, the versions the contrib image is built
// from. Dockerfile.contrib_datasetexporter_latest reads them with `go list -m`.
package versions

// Without an import, `go mod tidy` (which Dependabot runs) drops the requirement.
import _ "github.com/scalyr/dataset-go/pkg/client"
