# Build every image in parallel with one command:   docker buildx bake
# Build one:                                        docker buildx bake orders
# Show the resolved plan without building:          docker buildx bake --print

variable "TAG" {
  default = "v1"
}

variable "ORDERS_VERSION" {
  default = "v1"
}

group "default" {
  targets = ["orders", "inventory", "payment", "notifier", "dashboard"]
}

# Shared settings, inherited by every image.
target "_common" {
  labels = {
    "org.opencontainers.image.source"  = "https://example.com/orderflow"
    "org.opencontainers.image.vendor"  = "OrderFlow"
  }
}

target "orders" {
  inherits = ["_common"]
  context  = "services/orders"
  args     = { VERSION = ORDERS_VERSION }
  tags     = ["orderflow/orders:${ORDERS_VERSION}"]
}

target "inventory" {
  inherits = ["_common"]
  context  = "services/inventory"
  contexts = { common = "services/common-py" }
  tags     = ["orderflow/inventory:${TAG}"]
}

target "notifier" {
  inherits = ["_common"]
  context  = "services/notifier"
  contexts = { common = "services/common-py" }
  tags     = ["orderflow/notifier:${TAG}"]
}

target "payment" {
  inherits = ["_common"]
  context  = "services/payment"
  tags     = ["orderflow/payment:${TAG}"]
}

target "dashboard" {
  inherits = ["_common"]
  context  = "services/dashboard"
  tags     = ["orderflow/dashboard:${TAG}"]
}

# The "before" image, kept only for the size and CVE comparison.
target "orders-naive" {
  context    = "services/orders"
  dockerfile = "Dockerfile.naive"
  tags       = ["orderflow/orders:naive"]
}

# Cross-compile for Intel and ARM (Apple Silicon, Graviton) in one build.
# Output is cache-only, so it works with the default image store too.
target "orders-multiarch" {
  inherits  = ["orders"]
  platforms = ["linux/amd64", "linux/arm64"]
  output    = ["type=cacheonly"]
}
