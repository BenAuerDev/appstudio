import 'dart:io';

import 'package:path/path.dart' as p;

// The project's own Postgres — the bundled one the Serverpod CLI runs on the
// server's `.serverpod\<mode>\pgdata` — where App Studio has to step in: one
// a Windows runner stop left running, and one a crash left unable to start.

/// Windows only: stops the project's own Postgres when the runner App Studio
/// just stopped left it running.
///
/// On Windows the Serverpod 4.1 CLI's runner stop ends the runner, its Dart
/// processes and the Flutter web server, but the bundled Postgres it started
/// (`postgres.exe` from the CLI's `pg-binaries` cache, on the server's
/// `.serverpod\development\pgdata`) keeps running with nobody left to stop it
/// (Phase 0,
/// specs/windows_port.md; reported to Serverpod). This waits [settle] for the
/// runner to have done it after all, then asks that Postgres's own `pg_ctl`
/// for a fast shutdown — a graceful stop over Postgres's signal pipe, not a
/// kill.
///
/// Only ever for a runner App Studio itself stopped: a runner someone else
/// owns may still be using its database. Best effort; never throws.
Future<void> stopOrphanedPostgres(
  String serverDir, {
  required Future<bool> Function(int pid) isAlive,
  Future<ProcessResult> Function(String executable, List<String> arguments)?
      run,
  Duration settle = const Duration(seconds: 3),
  Duration poll = const Duration(milliseconds: 250),
}) async {
  final runner = run ?? (exe, args) => Process.run(exe, args);
  try {
    for (final dataDir in await _dataDirectories(serverDir, running: true)) {
      final pid = await _postmasterPid(dataDir);
      if (pid == null) continue;
      final waited = Stopwatch()..start();
      var alive = await isAlive(pid);
      while (alive && waited.elapsed < settle) {
        await Future<void>.delayed(poll);
        alive = await isAlive(pid);
      }
      if (!alive) continue;
      final pgCtl = await _pgCtlFor(dataDir);
      if (pgCtl == null) continue;
      await runner(pgCtl, ['stop', '-D', dataDir, '-m', 'fast', '-w', '-t', '10']);
    }
  } catch (_) {
    // A Postgres left running is what happened before this existed.
  }
}

/// The project's local databases that a crash left unable to start: every
/// data directory holding a text file with NUL bytes in it.
///
/// Serverpod creates the cluster with `initdb --no-sync` and then rewrites
/// `postgresql.conf` without flushing it. A computer that crashes or loses
/// power before the OS has written those files out comes back with them at
/// their full length and filled with zeros. Postgres then refuses the
/// configuration on every start — `syntax error in file "…/postgresql.conf"
/// line 1, near token ""` — so trying again cannot help: the cluster has to
/// be created again ([resetDamagedDatabases]). Seen on Windows after the
/// first start of a new project; specs/embedded_postgres_zeroed_conf_report.md.
///
/// Only files that are text, and so never hold a NUL while intact, are read.
/// Never throws: a directory that cannot be read is not reported.
Future<List<String>> findDamagedDatabases(String serverDir) async {
  final damaged = <String>[];
  try {
    for (final dataDir in await _dataDirectories(serverDir)) {
      for (final name in _clusterTextFiles) {
        if (await _holdsNul(File(p.join(dataDir, name)))) {
          damaged.add(dataDir);
          break;
        }
      }
    }
  } on FileSystemException {
    // Whatever was found before the listing failed still stands.
  }
  return damaged;
}

/// Deletes every damaged local database of [serverDir] and returns their data
/// directories. The next start creates each one again, empty, and applies the
/// project's migrations to it.
///
/// Removes what `EmbeddedPostgres.reset()` in `serverpod_embedded_postgres`
/// removes — the data directory, the `run` directory beside it, and the
/// cluster's pid, log, state and password files — and nothing else of the
/// mode's folder. An intact database is never touched: the damage is looked
/// for again here, not taken from an earlier look.
///
/// Call with the server stopped. Throws a [FileSystemException] when
/// something cannot be deleted.
Future<List<String>> resetDamagedDatabases(String serverDir) async {
  final damaged = await findDamagedDatabases(serverDir);
  for (final dataDir in damaged) {
    final root = p.dirname(dataDir);
    for (final path in [dataDir, p.join(root, 'run')]) {
      final directory = Directory(path);
      if (await directory.exists()) await directory.delete(recursive: true);
    }
    for (final name in _clusterSidecarFiles) {
      final file = File(p.join(root, name));
      if (await file.exists()) await file.delete();
    }
  }
  return damaged;
}

/// Files of a cluster that are plain text.
const _clusterTextFiles = [
  'PG_VERSION',
  'postgresql.conf',
  'pg_hba.conf',
  'pg_ident.conf',
];

/// What `serverpod_embedded_postgres` keeps beside the data directory.
const _clusterSidecarFiles = [
  'postgres.pid',
  'postgres.log',
  'postgres.log.1',
  'embedded_postgres_state.json',
  'postgres.password',
];

Future<bool> _holdsNul(File file) async {
  try {
    return (await file.readAsBytes()).contains(0);
  } on FileSystemException {
    return false;
  }
}

/// `<server>\.serverpod\<mode>\pgdata` for every mode a runner has used —
/// `development` in today's template, `dev` in older ones. With [running],
/// only those a postmaster has left its pid file in.
Future<List<String>> _dataDirectories(
  String serverDir, {
  bool running = false,
}) async {
  final root = Directory(p.join(serverDir, '.serverpod'));
  if (!await root.exists()) return const [];
  final found = <String>[];
  await for (final mode in root.list()) {
    if (mode is! Directory) continue;
    final data = p.join(mode.path, 'pgdata');
    final exists = running
        ? File(p.join(data, 'postmaster.pid')).exists()
        : Directory(data).exists();
    if (await exists) found.add(data);
  }
  return found;
}

/// The first line of `postmaster.pid` is the postmaster's pid.
Future<int?> _postmasterPid(String dataDir) async {
  try {
    final lines =
        await File(p.join(dataDir, 'postmaster.pid')).readAsLines();
    return lines.isEmpty ? null : int.tryParse(lines.first.trim());
  } on FileSystemException {
    return null;
  }
}

/// `pg_ctl` beside the `postgres` that is running, which `postmaster.opts`
/// names: `C:/…/bin/postgres.exe "-D" "…"`. The same binaries, so the same
/// version, whatever the CLI's cache holds.
Future<String?> _pgCtlFor(String dataDir) async {
  try {
    final opts =
        await File(p.join(dataDir, 'postmaster.opts')).readAsString();
    final match = RegExp(r'^"?(.+?postgres(?:\.exe)?)"?(?:\s|$)',
            caseSensitive: false)
        .firstMatch(opts.trim());
    final postgres = match?.group(1);
    if (postgres == null) return null;
    final pgCtl = p.join(
      p.dirname(postgres),
      postgres.toLowerCase().endsWith('.exe') ? 'pg_ctl.exe' : 'pg_ctl',
    );
    return await File(pgCtl).exists() ? pgCtl : null;
  } on FileSystemException {
    return null;
  }
}
