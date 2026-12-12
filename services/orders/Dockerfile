# syntax=docker/dockerfile:1.7
ARG GO_VERSION=1.23

# ---- build stage -------------------------------------------------------------
# --platform=$BUILDPLATFORM: the compiler runs natively on the build machine and
# cross-compiles for the target arch. No slow QEMU emulation for arm64 builds.
FROM --platform=$BUILDPLATFORM golang:${GO_VERSION}-alpine AS build
WORKDIR /src

# Dependency manifests first: this layer stays cached until go.mod/go.sum change.
COPY go.mod go.sum ./
RUN --mount=type=cache,target=/go/pkg/mod \
    go mod download

COPY . .
ARG TARGETOS TARGETARCH
ARG VERSION=dev
RUN --mount=type=cache,target=/go/pkg/mod \
    --mount=type=cache,target=/root/.cache/go-build \
    CGO_ENABLED=0 GOOS=$TARGETOS GOARCH=$TARGETARCH \
    go build -trimpath -ldflags="-s -w -X main.version=${VERSION}" -o /out/orders .

# ---- runtime stage -----------------------------------------------------------
# distroless/static: CA certs + tzdata + a nonroot user, and nothing else.
# No shell, no package manager, so almost nothing for an attacker (or a CVE scanner) to find.
FROM gcr.io/distroless/static-debian12:nonroot AS runtime
COPY --from=build /out/orders /orders
USER nonroot:nonroot
EXPOSE 8080
ENTRYPOINT ["/orders"]
CMD ["api"]
