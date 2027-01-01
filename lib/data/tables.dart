import 'package:drift/drift.dart';

class Books extends Table {
  @override
  String get tableName => 'books';

  TextColumn get id => text()();
  TextColumn get title => text()();
  TextColumn get author => text().withDefault(const Constant('佚名'))();
  TextColumn get format => text()();
  TextColumn get fileName => text()();
  IntColumn get coverAssetId => integer().nullable()();
  IntColumn get totalWords => integer().withDefault(const Constant(0))();
  IntColumn get addedAt => integer()();
  IntColumn get lastOpenedAt => integer().nullable()();

  /// Original-file path for lazily indexed large EPUBs. Null for fully parsed
  /// TXT / small-EPUB books whose text lives in `chapters`.
  TextColumn get sourcePath => text().nullable()();
  IntColumn get sourceBytes => integer().withDefault(const Constant(0))();

  @override
  Set<Column> get primaryKey => {id};
}

class Chapters extends Table {
  @override
  String get tableName => 'chapters';

  IntColumn get id => integer().autoIncrement()();
  TextColumn get bookId =>
      text().references(Books, #id, onDelete: KeyAction.cascade)();
  IntColumn get idx => integer()();
  TextColumn get title => text()();
  TextColumn get blocksJson => text()();
  IntColumn get wordCount => integer().withDefault(const Constant(0))();

  /// Zip entry path (EPUB) for lazy chapters; null for eagerly parsed rows.
  TextColumn get locator => text().nullable()();

  /// 'chapter' for a normal chapter, 'volume' for a volume title page
  /// （卷扉页： one centred page, no body, not counted as a chapter).
  TextColumn get kind => text().withDefault(const Constant('chapter'))();

  /// 目录小字（batch244）：扩展章节声明的 subtitle，或软件按
  /// 字数/更新时间/时长拼出的小字；本地书为空，目录不显示。
  TextColumn get subtitle => text().nullable()();

  @override
  List<Set<Column>> get uniqueKeys => [
    {bookId, idx},
  ];
}

class BookAssets extends Table {
  @override
  String get tableName => 'book_assets';

  IntColumn get id => integer().autoIncrement()();
  TextColumn get bookId =>
      text().references(Books, #id, onDelete: KeyAction.cascade)();
  TextColumn get mimeType => text()();
  BlobColumn get bytes => blob()();
}

class ReadingProgresses extends Table {
  @override
  String get tableName => 'reading_progress';

  TextColumn get bookId =>
      text().references(Books, #id, onDelete: KeyAction.cascade)();
  IntColumn get chapterIndex => integer().withDefault(const Constant(0))();
  IntColumn get blockIndex => integer().withDefault(const Constant(0))();
  IntColumn get charOffset => integer().withDefault(const Constant(0))();
  RealColumn get percent => real().withDefault(const Constant(0))();
  BoolColumn get finished => boolean().withDefault(const Constant(false))();
  IntColumn get updatedAt => integer()();

  @override
  Set<Column> get primaryKey => {bookId};
}

class Bookmarks extends Table {
  @override
  String get tableName => 'bookmarks';

  IntColumn get id => integer().autoIncrement()();
  TextColumn get bookId =>
      text().references(Books, #id, onDelete: KeyAction.cascade)();
  IntColumn get chapterIndex => integer()();
  IntColumn get blockIndex => integer()();
  IntColumn get charOffset => integer()();
  TextColumn get chapterTitle => text()();
  TextColumn get excerpt => text()();
  IntColumn get createdAt => integer()();
}

/// A persisted text highlight （划线） created from long-press selection.
/// Anchored by chapter + block + UTF-16 offsets into [ContentBlock.text]
/// (the same anchor space as reading progress), plus an excerpt snapshot
/// so the mark can be listed/repaired even if offsets drift. [colorArgb]
/// is the chosen highlight colour; [note] is an optional user note.
class Highlights extends Table {
  @override
  String get tableName => 'highlights';

  IntColumn get id => integer().autoIncrement()();
  TextColumn get bookId =>
      text().references(Books, #id, onDelete: KeyAction.cascade)();
  IntColumn get chapterIndex => integer()();
  IntColumn get blockIndex => integer()();
  IntColumn get startOffset => integer()();

  /// Block containing [endOffset] for a cross-block highlight (1.0.4
  /// drag-handle selection). Null means the same block as [blockIndex]
  /// (every pre-1.0.4 row).
  IntColumn get endBlockIndex => integer().nullable()();
  IntColumn get endOffset => integer()();
  TextColumn get excerpt => text()();
  IntColumn get colorArgb => integer()();
  TextColumn get note => text().nullable()();
  IntColumn get createdAt => integer()();
}

class AppSettings extends Table {
  @override
  String get tableName => 'app_settings';

  TextColumn get key => text()();
  TextColumn get value => text()();

  @override
  Set<Column> get primaryKey => {key};
}
