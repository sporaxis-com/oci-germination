package launcher

import (
	"fmt"
	"strings"
)

// RemoteHBALine returns the pg_hba.conf line the launcher appends at first
// initdb for clients that are NOT on the container's own loopback. (initdb
// already wrote the loopback and unix-socket lines; pg_hba is first-match, so
// they stay ahead of this one.)
//
//	""  or "trust"    host all all all trust          every existing bundle
//	"scram-sha-256"   host all all all scram-sha-256  a password is required
//	"reject"          host all all all reject         loopback only
//
// Any other value is an error. It must never fall back to trust: a typo would
// then open the database to every address that can reach the port.
func RemoteHBALine(mode string) (string, error) {
	switch mode {
	case "", "trust":
		return "host all all all trust\n", nil
	case "scram-sha-256", "reject":
		return "host all all all " + mode + "\n", nil
	default:
		return "", fmt.Errorf("OCIGER_PG_HBA_REMOTE must be trust, scram-sha-256 or reject, got %q", mode)
	}
}

// SuperuserPasswordSQL returns the statement that gives the postgres role a
// password at first boot, or "" when none was supplied. Without a password
// the role cannot log in over a scram-sha-256 line at all, which is the
// intended default: reachable from inside the container, closed from outside.
//
// The password is refused if it holds a line break. The statement is piped
// through `postgres --single`, which ends a command at every newline, so a
// line break would cut the password short and run the remainder as SQL.
func SuperuserPasswordSQL(password string) (string, error) {
	if password == "" {
		return "", nil
	}
	if strings.ContainsAny(password, "\n\r") {
		return "", fmt.Errorf("OCIGER_POSTGRES_PASSWORD must not contain a line break")
	}
	quoted := strings.ReplaceAll(password, "'", "''")
	return fmt.Sprintf("ALTER ROLE postgres WITH PASSWORD '%s';\n", quoted), nil
}
