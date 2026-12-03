import 'dart:io';

import 'package:appstudio/preview/preview_phase.dart';
import 'package:appstudio/process/database_repair_view.dart';
import 'package:appstudio/process/serverpod_process.dart';
import 'package:appstudio/runner/runner_ownership.dart';
import 'package:appstudio/runner/runner_protocol.dart';
import 'package:appstudio/runner/server_status.dart';
import 'package:appstudio/session/project_session.dart';
import 'package:appstudio/toolchain/toolchain.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:path/path.dart' as p;
import 'package:shared_preferences/shared_preferences.dart';

import '../support/fake_runner.dart';
import '../support/toolchain_support.dart';

/// The controller's side of a local database a crash left unable to start:
/// noticing it after a failure, saying so, and resetting it.
///
/// Not tagged `process`, unlike the rest of the controller's tests: every
/// start here fails before a runner exists, so no process is started and no
/// socket is opened — only files in a scratch project.
void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  late ProjectSession session;
  late ServerpodProcessController process;
  late Directory scratch;
  late Directory project;
  var launches = 0;

  /// `serverpod runner start` failing the way it does when the server cannot
  /// come up: a non-zero exit and no runner answering.
  Future<RunnerLaunch> launcher({
    required Toolchain toolchain,
    required String serverDir,
  }) async {
    launches++;
    return RunnerLaunch(
      output: Stream.fromIterable(['The local database did not start.']),
      exitCode: Future.value(1),
      kill: () {},
    );
  }

  Future<void> until(bool Function() condition, {String? reason}) async {
    final deadline = DateTime.now().add(const Duration(seconds: 5));
    while (!condition()) {
      if (DateTime.now().isAfter(deadline)) {
        fail('Timed out waiting for ${reason ?? 'condition'}');
      }
      await Future<void>.delayed(const Duration(milliseconds: 10));
    }
  }

  String dataDir() => p.join(
        FakeRunner.serverDirOf(project),
        '.serverpod',
        'development',
        'pgdata',
      );

  /// The project's cluster, with its configuration zero-filled if [damaged].
  void seedDatabase({required bool damaged}) {
    Directory(dataDir()).createSync(recursive: true);
    File(p.join(dataDir(), 'PG_VERSION')).writeAsStringSync('16\n');
    File(p.join(dataDir(), 'postgresql.conf')).writeAsBytesSync(
      damaged ? List.filled(4096, 0) : 'port = 8090\n'.codeUnits,
    );
  }

  Iterable<String> logged() => process.log.serverItems
      .whereType<RunnerLogRecord>()
      .map((record) => record.message);

  setUp(() async {
    SharedPreferences.setMockInitialValues({});
    scratch = await Directory.systemTemp.createTemp('appstudio_database');
    ownedRunnerRecordPathOverride = p.join(scratch.path, 'runner.json');
    project = await FakeRunner.createProject();
    launches = 0;
    session = ProjectSession();
    process = ServerpodProcessController(
      toolchains: await emptyToolchainController(),
      session: session,
      launcher: launcher,
      dependencies: (_, _, _) async {},
      // Nothing comes up for it to find; kept slow so it stays out of the way.
      runnerWatchInterval: const Duration(minutes: 1),
    );
  });

  tearDown(() async {
    await process.stop();
    process.dispose();
    ownedRunnerRecordPathOverride = null;
    await project.delete(recursive: true);
    await scratch.delete(recursive: true);
  });

  test('a failure over a damaged database says so, in place of "Stopped"',
      () async {
    seedDatabase(damaged: true);

    await session.openPath(project.path);
    await until(() => process.databaseIsDamaged, reason: 'the damage');

    final status = process.serverStatus();
    expect(status.kind, ServerStatusKind.stopped);
    expect(status.message, 'Database error');
    expect(status.detail, kDatabaseDamagedExplanation);
    expect(logged(), contains(startsWith(kDatabaseDamagedExplanation)));
    // Still a failed start as far as everything else is concerned.
    expect(process.phase, PreviewPhase.failed);
    expect(process.canRestart, isTrue);
  });

  test('a failure with an intact database is an ordinary one', () async {
    seedDatabase(damaged: false);

    await session.openPath(project.path);
    await until(() => process.phase == PreviewPhase.failed);
    await Future<void>.delayed(const Duration(milliseconds: 100));

    expect(process.databaseIsDamaged, isFalse);
    expect(process.serverStatus().message, 'Stopped');
  });

  test('a reset deletes the database and starts the server again', () async {
    seedDatabase(damaged: true);
    await session.openPath(project.path);
    await until(() => process.databaseIsDamaged, reason: 'the damage');
    expect(launches, 1);

    await process.resetDatabase();

    expect(Directory(dataDir()).existsSync(), isFalse);
    expect(launches, 2);
    // The start it led to fails here too, but no longer over the database.
    await Future<void>.delayed(const Duration(milliseconds: 100));
    expect(process.databaseIsDamaged, isFalse);
    expect(process.isRestarting, isFalse);
    expect(process.serverStatus().message, 'Stopped');
  });

  test('a reset is refused while the database is intact', () async {
    seedDatabase(damaged: false);
    await session.openPath(project.path);
    await until(() => process.phase == PreviewPhase.failed);

    await process.resetDatabase();

    expect(Directory(dataDir()).existsSync(), isTrue);
    expect(launches, 1);
  });

  test('another start forgets the damage until it fails again', () async {
    seedDatabase(damaged: true);
    await session.openPath(project.path);
    await until(() => process.databaseIsDamaged, reason: 'the damage');

    final restart = process.restart();
    expect(process.databaseIsDamaged, isFalse);
    await restart;

    await until(() => process.databaseIsDamaged, reason: 'the damage, again');
    // Said once per failure, not once per look.
    expect(
      logged().where((m) => m.startsWith(kDatabaseDamagedExplanation)),
      hasLength(1),
    );
  });
}
