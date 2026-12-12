// Command orders is one binary with several roles, selected by the first argument:
//
//	orders api          HTTP API (default)
//	orders relay        transactional-outbox relay: Postgres -> RabbitMQ
//	orders migrate      apply embedded SQL migrations, then exit
//	orders healthcheck  probe the local API (used by the Docker HEALTHCHECK, no curl needed)
//
// One image, many roles: the same tested artifact runs everywhere.
package main

import (
	"context"
	"fmt"
	"log/slog"
	"os"
	"os/signal"
	"strings"
	"syscall"
)

// version is stamped at build time: go build -ldflags "-X main.version=v2"
var version = "dev"

func main() {
	slog.SetDefault(slog.New(slog.NewJSONHandler(os.Stdout, nil)))

	cmd := "api"
	if len(os.Args) > 1 {
		cmd = os.Args[1]
	}

	// SIGTERM is what `docker stop` sends. Cancelling ctx starts a graceful shutdown.
	ctx, stop := signal.NotifyContext(context.Background(), syscall.SIGTERM, os.Interrupt)
	defer stop()

	var err error
	switch cmd {
	case "api":
		err = runAPI(ctx)
	case "relay":
		err = runRelay(ctx)
	case "migrate":
		err = runMigrate(ctx)
	case "healthcheck":
		err = runHealthcheck()
	default:
		err = fmt.Errorf("unknown command %q (want api|relay|migrate|healthcheck)", cmd)
	}
	if err != nil {
		slog.Error("exiting with error", "cmd", cmd, "err", err)
		os.Exit(1)
	}
}

func env(key, def string) string {
	if v := os.Getenv(key); v != "" {
		return v
	}
	return def
}

// secret prefers KEY_FILE (a Docker secret mounted at /run/secrets/...) over KEY,
// so passwords never have to live in environment variables.
func secret(key string) (string, error) {
	if path := os.Getenv(key + "_FILE"); path != "" {
		b, err := os.ReadFile(path)
		if err != nil {
			return "", fmt.Errorf("read secret %s: %w", path, err)
		}
		return strings.TrimSpace(string(b)), nil
	}
	if v := os.Getenv(key); v != "" {
		return v, nil
	}
	return "", fmt.Errorf("%s or %s_FILE must be set", key, key)
}
