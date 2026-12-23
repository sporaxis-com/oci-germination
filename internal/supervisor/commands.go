package supervisor

import "os"

type Program struct {
	Name string
	Path string
	Args []string
	// UID and GID the program runs as. Zero means "as the supervisor itself"
	// (root, PID 1). Any other value drops privileges before exec, so a
	// network-facing process never holds root.
	UID int
	GID int
	// Env holds KEY=VALUE entries added to the supervisor's own environment
	// for this program only.
	Env []string
}

// DefaultPrograms returns the program list for the current supervisor profile.
// Selected via OCIGER_SUPERVISOR_PROFILE env (default: postgres + nats only).
//
// The legacy "fastapi" profile has been removed: ck-allinone moved to s6-overlay
// for supervision (no longer uses ociger-supervisor at all), and prod ck-allinone
// no longer bundles a Python/FastAPI runtime. Any Python-bearing benchmark
// container lives as a separate bundle (e.g. ociger-pgck-bench) and uses its
// own supervision, not this binary.
func DefaultPrograms() []Program {
	switch os.Getenv("OCIGER_SUPERVISOR_PROFILE") {
	case "static":
		return staticProfile()
	case "pgrdf-console":
		return pgrdfConsoleProfile()
	default:
		return defaultProfile()
	}
}

func defaultProfile() []Program {
	return []Program{
		{Name: "postgres", Path: "/usr/local/bin/ociger-pg-launcher"},
		{Name: "nats", Path: "/usr/local/bin/nats-server", Args: []string{"--config", "/etc/nats/nats-server.conf"}},
	}
}

// staticProfile adds ociger-static-server alongside postgres + nats.
// Used by bundle-pg17-pgrdf-pgck-static-cklib (which still uses ociger-supervisor).
// Going forward, prod bundles should prefer s6-overlay + busybox httpd; this
// profile stays for the static-cklib bundle until it migrates to the same shape.
func staticProfile() []Program {
	return []Program{
		{Name: "postgres", Path: "/usr/local/bin/ociger-pg-launcher"},
		{Name: "nats", Path: "/usr/local/bin/nats-server", Args: []string{"--config", "/etc/nats/nats-server.conf"}},
		{Name: "static", Path: "/usr/local/bin/ociger-static-server", Args: []string{"-root", "/app", "-addr", ":8000"}},
	}
}

// ConsoleUID is the uid and gid the pgRDF console runs as: the same
// unprivileged id its own published image uses.
const ConsoleUID = 65532

// pgrdfConsoleProfile runs PostgreSQL and the pgRDF console side by side.
// Used by bundle-pg18-pgrdf-console. No NATS.
//
// The console is started at once, not after PostgreSQL is ready: it keeps
// serving while the database is still starting and connects when it can
// (measured: with no database it stays up, /api/health answers, /api/door
// reports the fault). It runs as an unprivileged user; only its HOME is set
// here, because HOME is the one setting that must differ from the rest of the
// container. Everything else it reads (PGRDF_*, CONSOLE_*, HOST, PORT) comes
// from the image's ENV, where `docker inspect` shows it.
func pgrdfConsoleProfile() []Program {
	return []Program{
		{Name: "postgres", Path: "/usr/local/bin/ociger-pg-launcher"},
		{
			Name: "console",
			Path: "/usr/local/bin/pgrdf-console",
			UID:  ConsoleUID,
			GID:  ConsoleUID,
			Env:  []string{"HOME=/home/nonroot"},
		},
	}
}
