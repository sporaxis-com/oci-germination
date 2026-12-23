package main

import (
	"fmt"
	"log"
	"os"
	"os/exec"
	"path/filepath"
	"strings"
	"syscall"

	"github.com/sporaxis-com/oci-germination/internal/launcher"
)

const (
	pgMajor     = "18"
	postgresUID = 999
	postgresGID = 999
)

func main() {
	pgData := getenv("PGDATA", "/var/lib/postgresql/data")
	socketDir := "/var/run/postgresql"

	must(os.MkdirAll(filepath.Dir(pgData), 0o755))
	must(os.MkdirAll(pgData, 0o700))
	must(os.MkdirAll(socketDir, 0o775))
	must(os.Chmod(pgData, 0o700))
	must(os.Chmod(socketDir, 0o775))

	stat, err := os.Stat(pgData)
	must(err)
	sysStat, ok := stat.Sys().(*syscall.Stat_t)
	if !ok {
		log.Fatal("pgdata stat did not expose unix ownership")
	}

	runUID, runGID, err := launcher.SelectIdentity(
		postgresUID,
		postgresGID,
		int(sysStat.Uid),
		int(sysStat.Gid),
		os.Chown(pgData, postgresUID, postgresGID),
	)
	must(err)
	must(os.Chown(socketDir, runUID, runGID))
	must(launcher.EnsureIdentityFiles("/etc/passwd", "/etc/group", runUID, runGID))

	// Hand the boot-provisioned pgck.conf to the identity postgres will ACTUALLY
	// run as. ociger-ck-identity writes it 0640 owned by postgres(999) so the
	// dropped-to-non-root nats/httpd users cannot read the NATS account seed
	// (v0.7.31 hardening) — but when PGDATA is a bind mount we cannot chown, so
	// SelectIdentity drops us to the mount's owner instead of 999. Postgres then
	// cannot read its own include, `include_if_exists` skips it in SILENCE, and
	// EVERY pgck GUC falls back to a default: no account seed (the auth-callout
	// responder never starts), no oidc_* (token verify off), and pgck.kernels
	// reverts to the upstream default while seals still land in ckp.project's —
	// the exact wire/seal split that burned v0.7.33, arrived at by a different
	// road. Measured 2026-08-20: bind-mounted PGDATA owned by 501, conf owned by
	// 999, every pgck.* row reading source=default.
	//
	// Only the launcher can fix this: it is the one component that knows runUID,
	// and it runs after the ck-identity oneshot and before postgres. Mode stays
	// 0640 — this widens the reader to postgres, never to nats/httpd.
	if pgckConf := getenv("OCIGER_PGCK_CONF", "/run/ck-identity/pgck.conf"); pgckConf != "" {
		if _, err := os.Stat(pgckConf); err == nil {
			must(os.Chown(pgckConf, runUID, runGID))
		}
	}

	if _, err := os.Stat(filepath.Join(pgData, "PG_VERSION")); os.IsNotExist(err) {
		// Settings consulted only at first boot are checked BEFORE initdb. A bad
		// value found after it would leave an initialised PGDATA behind, and the
		// next boot (PG_VERSION present) would skip this whole branch and start
		// a database that was never given its access rules.
		//
		// OCIGER_PG_HBA_REMOTE: how clients that are not on the container's own
		// loopback authenticate (trust | scram-sha-256 | reject). Unset keeps
		// the historic `trust` every existing bundle was cut with.
		remoteHBA, err := launcher.RemoteHBALine(os.Getenv("OCIGER_PG_HBA_REMOTE"))
		if err != nil {
			log.Fatalf("ociger-pg-launcher: refusing to initialise: %v", err)
		}
		// OCIGER_POSTGRES_PASSWORD: a password for the postgres role, set once
		// at first boot. Never baked into an image; changing it later has no
		// effect on an initialised volume (ALTER ROLE it yourself).
		superuserSQL, err := launcher.SuperuserPasswordSQL(os.Getenv("OCIGER_POSTGRES_PASSWORD"))
		if err != nil {
			log.Fatalf("ociger-pg-launcher: refusing to initialise: %v", err)
		}

		runAsPostgres(
			runUID,
			runGID,
			bin("initdb"),
			"-D", pgData,
			"--username=postgres",
			"--auth=trust",
			"--locale=C",
			"--encoding=UTF8",
		)
		appendFile(filepath.Join(pgData, "postgresql.conf"), "listen_addresses='*'\nunix_socket_directories='/var/run/postgresql'\n")
		// OCIGER_CK_PARTICIPANT_HBA: when set to a non-empty value, prepend a
		// per-role pg_hba.conf line for ck_participant requiring scram-sha-256
		// BEFORE the catch-all `host all all all trust`. pg_hba is first-match
		// wins, so the order matters: ck_participant must be matched by the
		// scram rule, not the trust catch-all. Without this env, the launcher
		// behaves exactly as v0.1.7 (trust everyone — dev-mode).
		if os.Getenv("OCIGER_CK_PARTICIPANT_HBA") != "" {
			appendFile(filepath.Join(pgData, "pg_hba.conf"), "host all ck_participant 0.0.0.0/0 scram-sha-256\n")
		}
		appendFile(filepath.Join(pgData, "pg_hba.conf"), remoteHBA)
		// OCIGER_POSTGRES_CONF_EXTRA: any extra postgresql.conf lines a bundle
		// wants baked in at first initdb. ck-allinone uses this to set
		// pgck.nats_url BEFORE postgres starts (pgCK's bgworker only reads
		// the GUC once on first tick — SIGHUP after-the-fact doesn't wake it).
		if extra := os.Getenv("OCIGER_POSTGRES_CONF_EXTRA"); extra != "" {
			if !strings.HasSuffix(extra, "\n") {
				extra += "\n"
			}
			appendFile(filepath.Join(pgData, "postgresql.conf"), extra)
		}
		// OCIGER_INITDB_SQL_FILE: a SQL script piped through postgres single-user
		// mode immediately after initdb, before the normal server starts. Lets
		// a bundle issue CREATE EXTENSION + similar bootstrap statements without
		// shipping a postgres client (psql) in the final image. Idempotent by
		// virtue of the surrounding "PG_VERSION absent → first-boot" gate.
		sqlStr := ""
		if sqlFile := os.Getenv("OCIGER_INITDB_SQL_FILE"); sqlFile != "" {
			sql, err := os.ReadFile(sqlFile)
			if err != nil {
				log.Fatalf("OCIGER_INITDB_SQL_FILE %q: %v", sqlFile, err)
			}
			sqlStr = string(sql)
			// OCIGER_CK_PARTICIPANT_PASSWORD: when set, append an ALTER ROLE
			// statement to the bootstrap SQL so ck_participant becomes a login
			// role with a scram-sha-256 password. Required for the v3.9 Critical
			// Isolation Alpha; without it, ck_participant exists but cannot log
			// in. The password is single-quote-escaped before embedding. If
			// unset, we log a warning (the bundle README says deploys MUST set
			// it before external exposure).
			if pwd := os.Getenv("OCIGER_CK_PARTICIPANT_PASSWORD"); pwd != "" {
				quoted := strings.ReplaceAll(pwd, "'", "''")
				sqlStr += fmt.Sprintf("\nALTER ROLE ck_participant WITH LOGIN PASSWORD '%s';\n", quoted)
				log.Println("ociger-pg-launcher: ck_participant configured with deploy-supplied password")
			} else if os.Getenv("OCIGER_CK_PARTICIPANT_HBA") != "" {
				log.Println("ociger-pg-launcher: WARNING — OCIGER_CK_PARTICIPANT_HBA set but OCIGER_CK_PARTICIPANT_PASSWORD unset; ck_participant cannot log in until you set it")
			}
		}
		if superuserSQL != "" {
			// After the bundle's own SQL, so a bootstrap script cannot undo it.
			if sqlStr != "" && !strings.HasSuffix(sqlStr, "\n") {
				sqlStr += "\n"
			}
			sqlStr += superuserSQL
			log.Println("ociger-pg-launcher: postgres role configured with the deploy-supplied password")
		}
		if sqlStr != "" {
			// Preload the same libraries in --single as the postmaster does:
			// pgCK's -nats build registers PGC_POSTMASTER GUCs (pgck.nats_url,
			// worker_database, oidc_*) in _PG_init, which must run at backend
			// startup — otherwise CREATE EXTENSION pgck aborts with
			// "cannot create PGC_POSTMASTER variables after startup".
			singleArgs := []string{"--single", "-D", pgData}
			if pl := os.Getenv("OCIGER_SHARED_PRELOAD_LIBRARIES"); pl != "" {
				singleArgs = append(singleArgs, "-c", "shared_preload_libraries="+pl)
			}
			singleArgs = append(singleArgs, "postgres")
			runAsPostgresStdin(runUID, runGID, sqlStr, bin("postgres"), singleArgs...)
		}
	}

	args := launcher.PostgresArgs(pgData, os.Getenv("OCIGER_SHARED_PRELOAD_LIBRARIES"))
	dropPrivilegesAndExec(runUID, runGID, args[0], args[1:]...)
}

func bin(name string) string {
	return filepath.Join("/usr/lib/postgresql", pgMajor, "bin", name)
}

func runAsPostgres(uid int, gid int, name string, args ...string) {
	cmd := exec.Command(name, args...)
	cmd.Stdout = os.Stdout
	cmd.Stderr = os.Stderr
	cmd.Stdin = os.Stdin
	cmd.SysProcAttr = &syscall.SysProcAttr{
		Credential: &syscall.Credential{
			Uid: uint32(uid),
			Gid: uint32(gid),
		},
	}
	if err := cmd.Run(); err != nil {
		log.Fatalf("%s failed: %v", name, err)
	}
}

func runAsPostgresStdin(uid int, gid int, stdin string, name string, args ...string) {
	cmd := exec.Command(name, args...)
	cmd.Stdout = os.Stdout
	cmd.Stderr = os.Stderr
	cmd.Stdin = strings.NewReader(stdin)
	cmd.SysProcAttr = &syscall.SysProcAttr{
		Credential: &syscall.Credential{
			Uid: uint32(uid),
			Gid: uint32(gid),
		},
	}
	if err := cmd.Run(); err != nil {
		log.Fatalf("%s failed: %v", name, err)
	}
}

func dropPrivilegesAndExec(uid int, gid int, name string, args ...string) {
	must(syscall.Setgroups([]int{gid}))
	must(syscall.Setgid(gid))
	must(syscall.Setuid(uid))
	must(syscall.Exec(name, append([]string{name}, args...), os.Environ()))
}

func appendFile(path string, contents string) {
	file, err := os.OpenFile(path, os.O_APPEND|os.O_WRONLY, 0o600)
	if err != nil {
		log.Fatal(err)
	}
	defer file.Close()

	if _, err := fmt.Fprint(file, contents); err != nil {
		log.Fatal(err)
	}
}

func getenv(key string, fallback string) string {
	if value := os.Getenv(key); value != "" {
		return value
	}
	return fallback
}

func must(err error) {
	if err != nil {
		log.Fatal(err)
	}
}
