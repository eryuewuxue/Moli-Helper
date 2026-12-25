import 'package:drift/drift.dart';

/// Web: the database lives in browser storage, there is no file to copy.
Future<void> backupDatabaseFileBeforeMigration(
  GeneratedDatabase db, {
  required int fromVersion,
}) async {}
