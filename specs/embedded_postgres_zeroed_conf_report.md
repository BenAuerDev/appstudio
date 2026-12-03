# Embedded Postgres: a zero-filled `postgresql.conf` — report

Status: **filed 2026-12-03 as
[serverpod/serverpod#6081](https://github.com/serverpod/serverpod/issues/6081)**,
with the text below, laid out as the fields of Serverpod's bug report form.
App Studio's own mitigation is described at the end.

What is established and what is inferred:

- **Established:** the error text, from two photos of the failing machine
  (2026-12-01); that the bundled Postgres prints exactly that text for a
  configuration file whose first byte is NUL, and different text for a BOM or
  a UTF-16 file (run on the dev laptop, see *Reproducing the message*); and
  what `serverpod_embedded_postgres` 4.1.0 does when it creates and rewrites
  the file (read from the package source).
- **Inferred:** that the file was zero-filled by an unclean shutdown. Nobody
  has looked at the file's bytes on that machine or confirmed that it
  crashed. `Format-Hex -Path <pgdata>\postgresql.conf | Select-Object -First 4`
  there would settle it: leading `00` bytes.
- **It has happened before.** serverpod/serverpod#5996 (2026-11-11) is the
  same message: Windows, App Studio 0.3.0, a brand-new project on the
  Desktop. It was closed by its reporter with no root cause. The hex dump
  posted there afterwards starts with `max_connections = 100` and CRLF line
  ends, which is not what `initdb` writes (its file starts with a comment
  header), so the file had been replaced by then and says nothing about
  what was in it when it failed.
- **A suspect for the unclean shutdown: `afunix.sys`.** Two reports, both
  new projects on Windows, is a lot for coincidental power cuts. The embedded
  Postgres is reached over an AF_UNIX socket by default, on Windows too, and
  a process that exits holding a connected AF_UNIX socket can blue-screen
  Windows (`specs/windows_afunix_bsod_report.md`). A blue screen in the first
  minutes of a new project is exactly the window in which nothing `initdb`
  wrote has reached the disk. Unconfirmed: ask whether the machine restarted
  by itself or showed a blue screen.

---

## Serverpod — GitHub issue (Bug Report form)

**Title**

> Embedded Postgres never starts again once `postgresql.conf` holds NUL bytes (`syntax error … line 1, near token ""`)

**Describe the bug**

> On Windows, a new Serverpod 4.1 project can end up with a local (embedded)
> database that never starts again. Every start ends with:
>
> ```
> The local database did not start successfully.
>
> To use Docker instead, remove `database.dataPath` from the relevant file in `config/`, then try again.
>
> Yikes! It is possible that this error is caused by an internal issue with the Serverpod tooling. […]
>
> CrashedException: postgres exited with code 1 before becoming ready.
> --- postgres log tail (2 lines) ---
> 2026-12-01 13:25:03.042 GMT [9608] LOG:  syntax error in file "C:/Users/<user>/Desktop/testapp/testapp_server/.serverpod/development/pgdata/postgresql.conf" line 1, near token ""
> 2026-12-01 13:25:03.044 GMT [9608] FATAL:  configuration file "C:/Users/<user>/Desktop/testapp/testapp_server/.serverpod/development/pgdata/postgresql.conf" contains errors
> --- end log tail ---
> #0  _waitForReady (package:serverpod_embedded_postgres/src/supervisor/supervisor.dart:296:7)
> #1  Supervisor.start (package:serverpod_embedded_postgres/src/supervisor/supervisor.dart:180:7)
> #2  _startSupervisorWithPortRetry (package:serverpod_embedded_postgres/src/embedded_postgres_impl.dart:552:12)
> #3  EmbeddedPostgresImpl._startLocked (package:serverpod_embedded_postgres/src/embedded_postgres_impl.dart:327:22)
> ```
>
> Retrying never helps. The only way out is to delete
> `.serverpod/development/pgdata` by hand, which nothing in the message
> suggests. This is the second report of this message: #5996 was the same
> (Windows, a brand-new project) and was closed without a root cause.
>
> **What the message means**
>
> `near token ""` on line 1 is what Postgres's configuration lexer prints
> when the file starts with a NUL byte: the token it rejects is `\0`, which
> prints as an empty string. I checked this against the bundled binaries
> (`pg-binaries/16.13.0-r1/windows-x64`) with
> `postgres.exe -D <dir holding only a postgresql.conf> -C port`:
>
> | `postgresql.conf` | Output |
> |---|---|
> | 4096 NUL bytes | `syntax error … line 1, near token ""`, then `contains errors` — identical to the report |
> | 4096 NUL bytes, then a valid block of settings | the same two lines |
> | UTF-8 BOM, then valid text | `syntax error … line 1, near end of line` |
> | UTF-16 LE with BOM | `line 1, near end of line`, then `near token ""` for lines 2, 3, 4… |
> | valid text | prints the port |
>
> So it is not an encoding problem or a hand edit. The two-line log fits a
> file that is NUL bytes followed by valid settings — what
> `reconcilePostgresConf` produces when the file it reads is all zeros (see
> below). A file at its full length and filled with zeros is what NTFS gives
> back when the file's metadata reached the disk and its data did not: after
> a crash, a blue screen, a forced power-off.
>
> **What I could not establish**
>
> I have not seen the file's bytes from the affected machine, and nobody has
> confirmed that it crashed or lost power, so the zero-fill and its cause are
> inferred from the message. If there was no unclean shutdown, something else
> puts NUL bytes at the start of the file and I do not know what. (The hex
> dump posted in #5996 after it was closed starts with
> `max_connections = 100` and CRLF, which is not what `initdb` writes, so the
> file had been replaced by then.)
>
> One candidate for an unclean shutdown on Windows specifically: a process
> that exits while holding a connected AF_UNIX socket can bugcheck in
> `afunix.sys` (0xD1), and the embedded Postgres is reached over an AF_UNIX
> socket by default. A blue screen in the first minutes of a new project
> would leave exactly this state. Not confirmed on either machine.
>
> **Why the cluster is exposed, and why it never recovers**
>
> In `serverpod_embedded_postgres` 4.1.0:
>
> - `ClusterStore.ensureInitialized` runs `initdb` with `--no-sync`, so
>   nothing `initdb` writes is flushed.
> - `ClusterStore.reconcilePostgresConf` rewrites `postgresql.conf` with
>   `File.writeAsStringSync`, also unflushed, on every start. Postgres's own
>   `fsync = on` covers its data files and WAL, not these.
> - `isInitialized` only checks that `PG_VERSION` exists, so `initdb` is not
>   run again for a damaged cluster.
> - `reconcilePostgresConf` reads the zeros, finds no managed block and
>   appends one. The file is then zeros followed by a valid block, and
>   Postgres rejects it at line 1 on every start.

**To reproduce**

> Without waiting for a crash:
>
> 1. Create a project and start it once, so
>    `<server>/.serverpod/development/pgdata` exists. Stop it.
> 2. Overwrite `pgdata/postgresql.conf` with NUL bytes, e.g.
>    `head -c 30000 /dev/zero > postgresql.conf`.
> 3. Start again: the failure above, on this and every later start.

**Expected behavior**

> A cluster whose configuration is unreadable is repaired or recreated, or
> at least the error says how to get going again. Some options:
>
> 1. *Make creation durable.* Drop `--no-sync`, or run `initdb --sync-only`
>    once after it, and write `postgresql.conf` through a temporary file that
>    is flushed and renamed into place.
> 2. *Heal the configuration.* When the text outside the managed block holds
>    a NUL, `reconcilePostgresConf` could rebuild the file from the bundle's
>    `share/postgresql/postgresql.conf.sample` instead of appending to it.
> 3. *Recreate a cluster that has never worked.* When start fails on a
>    cluster that never became ready (no `embedded_postgres_state.json`), so
>    holds no data, `reset()` it and try once more.
> 4. *Say what to do.* For a failure whose log tail has
>    `postgresql.conf" contains errors`, the "Yikes! … internal issue" text
>    and the Docker hint point the wrong way. Naming the data directory and
>    saying that deleting it recreates the database would unblock the user.

**Library version**

> Serverpod 4.1.0 (`serverpod_embedded_postgres` 4.1.0, going by the line
> numbers in the stack trace), bundled PostgreSQL 16.13
> (`16.13.0-r1/windows-x64`). The Dart version on the affected machine is
> not known; the lexer check above ran with Dart 3.13.7.

**Platform information**

> Windows, x64. The project was created and started from Serverpod App
> Studio, as in #5996.

**Additional context**

> App Studio is getting a mitigation: after a failed start it looks for NUL
> bytes in the cluster's text files and offers to reset the local database
> (serverpod/appstudio, branch `fix/damaged-local-database`).

---

## Reproducing the message

Run on the dev laptop, 2026-12-03, with the bundled
`%LOCALAPPDATA%\serverpod\Cache\pg-binaries\16.13.0-r1\windows-x64\bin\postgres.exe`.
`-C port` only parses the configuration and prints one setting: no server is
started and no socket is opened, so it is safe there. The directory needs
nothing but the `postgresql.conf` under test. A directory named `nul` does
not work on Windows — it is a device name.

## What App Studio does about it

`lib/runner/runner_postgres.dart`, `ServerpodProcessController` and
`ui/server_status_bar.dart`:

- After any failed start or runner exit, `findDamagedDatabases` reads the
  cluster's text files (`PG_VERSION`, `postgresql.conf`, `pg_hba.conf`,
  `pg_ident.conf`) under `<server>/.serverpod/*/pgdata` and reports a data
  directory when one of them holds a NUL byte.
- The status then reads **Database error**, the log gets a plain
  explanation, and **Reset Database** takes Try Again's place. It asks first,
  then deletes what `EmbeddedPostgres.reset()` deletes and starts the server.
- Only `postgresql.conf` is covered by the test above. The other three files
  are included because a NUL in them is damage of the same kind, not because
  each failure was reproduced.
- A project whose `database.dataPath` points outside `.serverpod/<mode>` is
  not covered: App Studio does not read the project's config for it.
