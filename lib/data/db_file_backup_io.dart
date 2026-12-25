import 'dart:io';

import 'package:drift/drift.dart';

import '../import/diagnostic_log.dart';

/// Copies the SQLite file to `<file>.pre-migration-v<from>.bak` before
/// any migration DDL runs. Called at the very start of `onUpgrade`,
/// while the migration transaction has not written anything yet, so the
/// copy is the pre-migration state. Best-effort: any failure (in-memory
/// database, read-only path, …) is swallowed — a missing safety copy
/// must never block the upgrade itself. An existing copy for the same
/// source version is kept (it is the oldest, pre-first-attempt state);
/// copies for older versions are pruned so disk use stays bounded by
/// roughly one extra database file.
Future<void> backupDatabaseFileBeforeMigration(
  GeneratedDatabase db, {
  required int fromVersion,
}) async {
  try {
    final rows = await db.customSelect('PRAGMA database_list').get();
    String? path;
    for (final row in rows) {
      final file = row.data['file'];
      if (row.data['name'] == 'main' && file is String && file.isNotEmpty) {
        path = file;
        break;
      }
    }
    if (path == null) return; // In-memory database: nothing to copy.
    final source = File(path);
    if (!await source.exists()) return;
    final backup = File('$path.pre-migration-v$fromVersion.bak');
    if (!await backup.exists()) {
      await source.copy(backup.path);
      // WAL sidecars, if the database ever runs in WAL mode: without
      // them the main file alone may miss the newest committed pages.
      for (final suffix in const ['-wal', '-shm']) {
        final sidecar = File('$path$suffix');
        if (await sidecar.exists()) {
          await sidecar.copy('${backup.path}$suffix');
        }
      }
    }
    // Prune safety copies from older migrations.
    final dir = source.parent;
    final prefix = '${source.uri.pathSegments.last}.pre-migration-v';
    await for (final entity in dir.list()) {
      final name = entity.uri.pathSegments.last;
      if (entity is File &&
          name.startsWith(prefix) &&
          !name.startsWith('$prefix$fromVersion.bak')) {
        try {
          await entity.delete();
        } catch (error) {
          // Pruning is housekeeping only.
          logMoliDegradation(
            'pre-migration backup prune failed',
            error,
            name: 'moli.data',
            level: 500,
          );
        }
      }
    }
  } catch (error) {
    // Best-effort safety copy; never block opening the library.
    logMoliDegradation(
      'pre-migration database copy failed (from v$fromVersion)',
      error,
      name: 'moli.data',
    );
  }
}
