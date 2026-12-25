// Best-effort copy of the database file before a schema migration runs
// (1.0.5, item 12), so a failed upgrade never leaves the user with only
// a half-migrated library. Conditional import: real file copy where
// `dart:io` exists (Android), no-op on web where there is no file.
export 'db_file_backup_stub.dart' if (dart.library.io) 'db_file_backup_io.dart';
