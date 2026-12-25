import 'package:drift/drift.dart' show InsertMode, Value;
import 'package:drift/native.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:moli_reader/core/content_block.dart';
import 'package:moli_reader/core/reader_settings.dart';
import 'package:moli_reader/data/database.dart';
import 'package:moli_reader/data/library_repository.dart';
import 'package:moli_reader/data/reading_stats.dart';
import 'package:moli_reader/features/reader/reader_menu_preferences.dart';
import 'package:moli_reader/widgets/moli_color_panel.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  group('v2 阅读等级与单书时长', () {
    test('1000 级，每 6 小时升一级，封顶 1000', () {
      expect(statsMaxLevel, 1000);
      expect(statsSecondsPerLevel, 21600);
      expect(statsLevelFor(0), 1);
      expect(statsLevelFor(21599), 1);
      expect(statsLevelFor(21600), 2);
      expect(statsLevelFor(21600 * 999), 1000);
      expect(statsLevelFor(1 << 40), 1000);
      expect(statsLevelProgress(21600 * 1000), 1.0);
      expect(statsSecondsToNextLevel(21600 * 1000), 0);
    });

    test('单书时长键与无效数据被安全过滤', () {
      expect(statsBookSecondsKey('book-a'), 'stats_book_seconds_book-a');
      final parsed = parseStatsBookEntries({
        'stats_book_seconds_book-a': '3600',
        'stats_book_seconds_book-b': '-2',
        'stats_book_seconds_': '7',
        'stats_total_seconds': '9999',
        'other': '12',
      });
      expect(parsed, {'book-a': 3600});
      const snapshot = ReadingStatsSnapshot(
        byDay: {},
        totalSeconds: 3600,
        finishedBooks: 0,
        highlightCount: 0,
        noteCount: 0,
        bookmarkCount: 0,
        byBook: {'book-a': 3600},
      );
      expect(snapshot.secondsForBook('book-a'), 3600);
      expect(snapshot.secondsForBook('missing'), 0);
      expect(snapshot.isEmpty, isFalse);
    });
  });

  group('v2 阅读设置与持久化迁移', () {
    test('默认开启常亮，旧版睡眠定时被丢弃', () {
      expect(const ReaderSettings().keepScreenOn, isTrue);
      final old = ReaderSettings.fromJson({
        'keepScreenOn': false,
        'sleepTimerMinutes': 90,
      });
      expect(old.sleepTimerMinutes, 0);
      expect(old.copyWith(sleepTimerMinutes: 40).sleepTimerMinutes, 0);
      expect(old.toJson()['sleepTimerMinutes'], 0);
    });
    test('菜单栏颜色持久化并且可以恢复跟随背景', () {
      const pref = ReaderMenuPrefs(menuColorArgb: 0xff123456);
      final json = pref.toJson();
      final decoded = ReaderMenuPrefs.fromJson(json);
      expect(decoded.menuColorArgb, 0xff123456);
      expect(decoded.copyWith(clearMenuColor: true).menuColorArgb, isNull);
    });
  });

  group('v2 共享颜色面板', () {
    test('十六进制输入与输出', () {
      expect(parseMoliHexColor('#000000'), const Color(0xff000000));
      expect(parseMoliHexColor('2a7f7f'), const Color(0xff2a7f7f));
      expect(parseMoliHexColor(' #FFFFFF '), const Color(0xffffffff));
      expect(moliColorHex(const Color(0xff123456)), '#123456');
      expect(parseMoliHexColor('#12'), isNull);
      expect(parseMoliHexColor('#GGGGGG'), isNull);
      expect(parseMoliHexColor(''), isNull);
      expect(parseMoliHexColor('#12345678'), isNull);
    });
  });

  group('v2 数据存储兼容', () {
    late AppDatabase db;
    late LibraryRepository repo;
    setUp(() {
      db = AppDatabase(NativeDatabase.memory());
      repo = LibraryRepository(db);
    });
    tearDown(() => db.close());

    test('旧库新加设置不破坏已有阅读统计，单书计数独立', () async {
      await db
          .into(db.appSettings)
          .insert(
            AppSettingsCompanion.insert(
              key: 'stats_total_seconds',
              value: '60',
            ),
            mode: InsertMode.insertOrIgnore,
          );
      await db
          .into(db.appSettings)
          .insert(
            AppSettingsCompanion.insert(
              key: 'stats_today_seconds_2026-12-24',
              value: '60',
            ),
            mode: InsertMode.insertOrIgnore,
          );
      await repo.incrementSettings({
        'stats_total_seconds': 5,
        statsBookSecondsKey('book-a'): 3,
      });
      final stats = await repo.readingStats();
      expect(stats.totalSeconds, 65);
      expect(stats.byBook['book-a'], 3);
      expect(stats.byDay[DateTime(2026, 12, 24)], 60);
    });

    test('新旧章节内容可直接替换且字数随内容更新', () async {
      await db
          .into(db.books)
          .insert(
            BooksCompanion.insert(
              id: 'b1',
              title: '书',
              format: 'txt',
              fileName: 'a.txt',
              addedAt: 1,
            ),
          );
      await db
          .into(db.chapters)
          .insert(
            ChaptersCompanion.insert(
              bookId: 'b1',
              idx: 0,
              title: '第一章',
              blocksJson: '[]',
              wordCount: const Value(0),
            ),
          );
      await repo.replaceChapterContent('b1', 0, [
        ContentBlock.paragraph('改过的正文'),
      ]);
      final chapter = await repo.getChapter('b1', 0);
      expect(chapter!.wordCount, 5);
      expect(chapter.blocksJson, isNot('[]'));
      expect(
        () => repo.replaceChapterContent('b1', 99, const []),
        throwsStateError,
      );
    });
  });
}
