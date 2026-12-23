package launcher

import (
	"strings"
	"testing"
)

// Unset keeps the behaviour every existing bundle was cut with: trust.
func TestRemoteHBALineDefaultsToTrustWhenUnset(t *testing.T) {
	got, err := RemoteHBALine("")
	if err != nil {
		t.Fatalf("RemoteHBALine(\"\") returned error: %v", err)
	}
	if got != "host all all all trust\n" {
		t.Fatalf("RemoteHBALine(\"\") = %q, want the historic trust catch-all", got)
	}
}

func TestRemoteHBALineNamedModes(t *testing.T) {
	cases := map[string]string{
		"trust":         "host all all all trust\n",
		"scram-sha-256": "host all all all scram-sha-256\n",
		"reject":        "host all all all reject\n",
	}
	for mode, want := range cases {
		got, err := RemoteHBALine(mode)
		if err != nil {
			t.Fatalf("RemoteHBALine(%q) returned error: %v", mode, err)
		}
		if got != want {
			t.Fatalf("RemoteHBALine(%q) = %q, want %q", mode, got, want)
		}
	}
}

// A value that is not one of the three must stop the boot. Falling back to
// trust would turn a typo ("scram") into an open database.
func TestRemoteHBALineRefusesAnUnknownModeNamingTheVariable(t *testing.T) {
	for _, mode := range []string{"scram", "md5", "password", "TRUST", " trust", "trust\nhost all all all trust"} {
		got, err := RemoteHBALine(mode)
		if err == nil {
			t.Fatalf("RemoteHBALine(%q) = %q, want an error", mode, got)
		}
		if !strings.Contains(err.Error(), "OCIGER_PG_HBA_REMOTE") {
			t.Fatalf("the error must name the variable, got: %v", err)
		}
	}
}

func TestSuperuserPasswordSQLIsEmptyWhenNoPasswordIsGiven(t *testing.T) {
	got, err := SuperuserPasswordSQL("")
	if err != nil || got != "" {
		t.Fatalf("SuperuserPasswordSQL(\"\") = %q, %v; want no statement and no error", got, err)
	}
}

func TestSuperuserPasswordSQLQuotesThePassword(t *testing.T) {
	got, err := SuperuserPasswordSQL("it's a 'secret'")
	if err != nil {
		t.Fatalf("returned error: %v", err)
	}
	want := "ALTER ROLE postgres WITH PASSWORD 'it''s a ''secret''';\n"
	if got != want {
		t.Fatalf("SuperuserPasswordSQL = %q, want %q", got, want)
	}
}

// `postgres --single` ends a command at every newline, so a password holding
// one would be cut in two: the first half becomes the password and the rest
// runs as SQL.
func TestSuperuserPasswordSQLRefusesALineBreak(t *testing.T) {
	for _, pwd := range []string{"a\nb", "a\rb", "x'; \nDROP ROLE postgres; --"} {
		got, err := SuperuserPasswordSQL(pwd)
		if err == nil {
			t.Fatalf("SuperuserPasswordSQL(%q) = %q, want an error", pwd, got)
		}
		if !strings.Contains(err.Error(), "OCIGER_POSTGRES_PASSWORD") {
			t.Fatalf("the error must name the variable, got: %v", err)
		}
		if strings.Contains(err.Error(), pwd) {
			t.Fatalf("the error must not repeat the password: %v", err)
		}
	}
}
