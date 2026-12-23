package supervisor

import (
	"reflect"
	"testing"
)

func TestDefaultPrograms_Default(t *testing.T) {
	t.Setenv("OCIGER_SUPERVISOR_PROFILE", "")
	want := []Program{
		{Name: "postgres", Path: "/usr/local/bin/ociger-pg-launcher"},
		{Name: "nats", Path: "/usr/local/bin/nats-server", Args: []string{"--config", "/etc/nats/nats-server.conf"}},
	}

	if programs := DefaultPrograms(); !reflect.DeepEqual(programs, want) {
		t.Fatalf("DefaultPrograms() = %#v, want %#v", programs, want)
	}
}

func TestDefaultPrograms_StaticProfile(t *testing.T) {
	t.Setenv("OCIGER_SUPERVISOR_PROFILE", "static")
	want := []Program{
		{Name: "postgres", Path: "/usr/local/bin/ociger-pg-launcher"},
		{Name: "nats", Path: "/usr/local/bin/nats-server", Args: []string{"--config", "/etc/nats/nats-server.conf"}},
		{Name: "static", Path: "/usr/local/bin/ociger-static-server", Args: []string{"-root", "/app", "-addr", ":8000"}},
	}

	if programs := DefaultPrograms(); !reflect.DeepEqual(programs, want) {
		t.Fatalf("DefaultPrograms(static) = %#v, want %#v", programs, want)
	}
}

// fastapi profile removed. Unknown profile values must fall back to defaultProfile.
func TestDefaultPrograms_UnknownProfile_FallsBackToDefault(t *testing.T) {
	t.Setenv("OCIGER_SUPERVISOR_PROFILE", "fastapi")
	want := []Program{
		{Name: "postgres", Path: "/usr/local/bin/ociger-pg-launcher"},
		{Name: "nats", Path: "/usr/local/bin/nats-server", Args: []string{"--config", "/etc/nats/nats-server.conf"}},
	}

	if programs := DefaultPrograms(); !reflect.DeepEqual(programs, want) {
		t.Fatalf("DefaultPrograms(unknown=fastapi) = %#v, want default %#v", programs, want)
	}
}

// The pgRDF console bundle: PostgreSQL plus the console, and no NATS. The
// console must not run as root, and must get its own HOME.
func TestDefaultPrograms_PgrdfConsoleProfile(t *testing.T) {
	t.Setenv("OCIGER_SUPERVISOR_PROFILE", "pgrdf-console")
	want := []Program{
		{Name: "postgres", Path: "/usr/local/bin/ociger-pg-launcher"},
		{
			Name: "console",
			Path: "/usr/local/bin/pgrdf-console",
			UID:  65532,
			GID:  65532,
			Env:  []string{"HOME=/home/nonroot"},
		},
	}

	programs := DefaultPrograms()
	if !reflect.DeepEqual(programs, want) {
		t.Fatalf("DefaultPrograms(pgrdf-console) = %#v, want %#v", programs, want)
	}
	for _, p := range programs {
		if p.Name == "nats" {
			t.Fatalf("pgrdf-console profile must not start NATS: %#v", programs)
		}
	}
}
