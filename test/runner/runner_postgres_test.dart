import 'dart:io';

import 'package:appstudio/runner/runner_postgres.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:path/path.dart' as p;

/// The Postgres a Windows runner stop leaves behind. Files only — no process
/// is started, signalled or stopped here.
void main() {
  late Directory serverDir;
  late String pgCtl;

  setUp(() async {
    serverDir = await Directory.systemTemp.createTemp('runner_postgres');
    final bin = Directory(p.join(serverDir.path, 'pg', 'bin'))
      ..createSync(recursive: true);
    pgCtl = p.join(bin.path, 'pg_ctl.exe');
    File(pgCtl).writeAsStringSync('');
    File(p.join(bin.path, 'postgres.exe')).writeAsStringSync('');
  });

  tearDown(() => serverDir.delete(recursive: true));

  String seedData(String mode, {int pid = 4242}) {
    final data = Directory(p.join(serverDir.path, '.serverpod', mode, 'pgdata'))
      ..createSync(recursive: true);
    File(p.join(data.path, 'postmaster.pid'))
        .writeAsStringSync('$pid\n${data.path}\n1760000000\n8090\n');
    final postgres = p.join(p.dirname(pgCtl), 'postgres.exe');
    File(p.join(data.path, 'postmaster.opts'))
        .writeAsStringSync('$postgres "-D" "${data.path}"\n');
    return data.path;
  }

  test('a Postgres still running after the stop gets a fast pg_ctl stop',
      () async {
    final data = seedData('development');
    final runs = <List<String>>[];

    await stopOrphanedPostgres(
      serverDir.path,
      isAlive: (pid) async => pid == 4242,
      run: (exe, args) async {
        runs.add([exe, ...args]);
        return ProcessResult(0, 0, '', '');
      },
      settle: Duration.zero,
    );

    expect(runs, [
      [pgCtl, 'stop', '-D', data, '-m', 'fast', '-w', '-t', '10'],
    ]);
  });

  test('one the runner stopped after all is left alone', () async {
    seedData('development');
    var checks = 0;
    final runs = <List<String>>[];

    await stopOrphanedPostgres(
      serverDir.path,
      // Gone on the second look.
      isAlive: (_) async => ++checks < 2,
      run: (exe, args) async {
        runs.add([exe, ...args]);
        return ProcessResult(0, 0, '', '');
      },
      settle: const Duration(seconds: 1),
      poll: const Duration(milliseconds: 1),
    );

    expect(runs, isEmpty);
  });

  test('an older template\'s data directory is found too', () async {
    final data = seedData('dev', pid: 7);
    final stopped = <String>[];

    await stopOrphanedPostgres(
      serverDir.path,
      isAlive: (_) async => true,
      run: (exe, args) async {
        stopped.add(args[2]);
        return ProcessResult(0, 0, '', '');
      },
      settle: Duration.zero,
    );

    expect(stopped, [data]);
  });

  test('a project without a database is a no-op', () async {
    final runs = <String>[];
    await stopOrphanedPostgres(
      serverDir.path,
      isAlive: (_) async => true,
      run: (exe, args) async {
        runs.add(exe);
        return ProcessResult(0, 0, '', '');
      },
      settle: Duration.zero,
    );
    expect(runs, isEmpty);
  });

  // What a crash or a power cut soon after the first start leaves on Windows:
  // files at their full length, filled with zeros.
  group('a database a crash left damaged', () {
    const managedBlock = '\n# >>> serverpod_embedded_postgres BEGIN - DO NOT '
        'EDIT\nport = 8090\n# <<< serverpod_embedded_postgres END\n';

    /// An initialised cluster for [mode], as `initdb` and the CLI leave it.
    String seedCluster(String mode) {
      final root = Directory(p.join(serverDir.path, '.serverpod', mode));
      final data = Directory(p.join(root.path, 'pgdata'))
        ..createSync(recursive: true);
      File(p.join(data.path, 'PG_VERSION')).writeAsStringSync('16\n');
      File(p.join(data.path, 'postgresql.conf'))
          .writeAsStringSync('# PostgreSQL configuration file\n$managedBlock');
      File(p.join(data.path, 'pg_hba.conf'))
          .writeAsStringSync('local all all trust\n');
      File(p.join(data.path, 'pg_ident.conf')).writeAsStringSync('# none\n');
      Directory(p.join(data.path, 'base')).createSync();
      Directory(p.join(root.path, 'run')).createSync();
      for (final name in const [
        'postgres.log',
        'postgres.password',
        'embedded_postgres_state.json',
      ]) {
        File(p.join(root.path, name)).writeAsStringSync('x');
      }
      return data.path;
    }

    /// [name] as the crash left it, with the block the CLI then appended on
    /// the next start — which is how the file reads when Postgres refuses it.
    void zeroFill(String data, String name) {
      File(p.join(data, name)).writeAsBytesSync([
        ...List.filled(4096, 0),
        ...managedBlock.codeUnits,
      ]);
    }

    test('is found by its zero-filled configuration', () async {
      final data = seedCluster('development');
      zeroFill(data, 'postgresql.conf');

      expect(await findDamagedDatabases(serverDir.path), [data]);
    });

    test('is found by any of its text files', () async {
      for (final name in const ['PG_VERSION', 'pg_hba.conf', 'pg_ident.conf']) {
        final data = seedCluster(name.replaceAll('.', '_'));
        zeroFill(data, name);
      }

      expect(await findDamagedDatabases(serverDir.path), hasLength(3));
    });

    test('an intact database is not damaged, nor is a project without one',
        () async {
      expect(await findDamagedDatabases(serverDir.path), isEmpty);

      seedCluster('development');
      expect(await findDamagedDatabases(serverDir.path), isEmpty);
    });

    test('a reset deletes it, with what the CLI keeps beside it', () async {
      final data = seedCluster('development');
      zeroFill(data, 'postgresql.conf');
      final root = p.dirname(data);
      // Not the cluster's, so not App Studio's to delete.
      final other = File(p.join(root, 'notes.txt'))..writeAsStringSync('mine');

      expect(await resetDamagedDatabases(serverDir.path), [data]);

      expect(Directory(data).existsSync(), isFalse);
      expect(Directory(p.join(root, 'run')).existsSync(), isFalse);
      expect(
        Directory(root).listSync().map((e) => p.basename(e.path)),
        ['notes.txt'],
      );
      expect(other.readAsStringSync(), 'mine');
      expect(await findDamagedDatabases(serverDir.path), isEmpty);
    });

    test('a reset leaves an intact database alone', () async {
      final damaged = seedCluster('development');
      zeroFill(damaged, 'postgresql.conf');
      final intact = seedCluster('dev');

      expect(await resetDamagedDatabases(serverDir.path), [damaged]);

      expect(Directory(damaged).existsSync(), isFalse);
      expect(File(p.join(intact, 'PG_VERSION')).readAsStringSync(), '16\n');
      expect(File(p.join(p.dirname(intact), 'postgres.log')).existsSync(),
          isTrue);
    });

    test('a reset with nothing damaged deletes nothing', () async {
      final data = seedCluster('development');

      expect(await resetDamagedDatabases(serverDir.path), isEmpty);
      expect(Directory(data).existsSync(), isTrue);
    });
  });
}
