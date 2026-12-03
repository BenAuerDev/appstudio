import 'package:flutter/foundation.dart';

/// What the toolbar needs to offer a way out of a local database that can no
/// longer start, and nothing that touches a file.
///
/// `ServerpodProcessController` implements this directly, like
/// `FullRestartView`; the status bar imports only this file, so the offer can
/// be drawn and tested without a damaged database on disk.
abstract interface class DatabaseRepairView implements Listenable {
  /// The server is stopped and the project's local database is why: its files
  /// came back from a crash filled with zeros, so no retry can start it.
  bool get databaseIsDamaged;

  /// Deletes the damaged local database and starts the server, which creates
  /// a new, empty one. Whatever the database held is lost — ask first.
  Future<void> resetDatabase();
}

/// Why the database cannot start and what a reset costs, for the status
/// tooltip, the server log and the confirmation.
const kDatabaseDamagedExplanation =
    "This project's local database is damaged and cannot start. Its files "
    'were not fully saved to disk, which happens when the computer crashes or '
    'loses power while the database is being set up.';
