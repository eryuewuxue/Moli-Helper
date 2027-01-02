import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:moli_reader/core/content_block.dart';
import 'package:moli_reader/data/library_repository.dart';
import 'package:moli_reader/features/reader/tts_engine.dart';

class _FakeTtsBridge extends SystemTtsBridge {
  final List<String> played = <String>[];

  @override
  Future<void> prepare() async {}

  @override
  Future<void> play({
    required String title,
    required String bookTitle,
    required List<String> chunks,
    required int index,
    required double speed,
    required String voice,
    List<String> voices = const [],
    Uint8List? coverBytes,
  }) async {
    played.addAll(chunks);
  }

  @override
  Future<SystemTtsStatus> status() async => SystemTtsStatus(
    state: 'speaking',
    chunkIndex: 0,
    chunkCount: played.length,
  );

  @override
  Future<void> stop() async {}
}

class _FakeRepository implements LibraryRepository {
  final Map<String, String> settings = <String, String>{};
  int metaReads = 0;

  @override
  Future<String?> getSetting(String key) async => settings[key];

  @override
  Future<void> setSetting(String key, String value) async {
    settings[key] = value;
  }

  @override
  Future<List<ChapterMeta>> getChapterMetas(
    String bookId, {
    bool forceRefresh = false,
  }) async {
    metaReads++;
    return const <ChapterMeta>[];
  }

  @override
  Future<Chapter?> getChapter(String bookId, int index) async {
    throw StateError('reader-provided chapters must not read the local table');
  }

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

const _book = Book(
  id: 'preview_local_book',
  title: '本地书',
  author: '作者',
  format: 'txt',
  fileName: '测试书.txt',
  totalWords: 0,
  addedAt: 0,
  sourcePath: '/tmp/test.txt',
  sourceBytes: 0,
);

final _chapters = <ChapterMeta>[
  ChapterMeta(index: 0, title: '第一章', wordCount: 0),
  ChapterMeta(index: 1, title: '第二章', wordCount: 0),
];

void main() {
  test(
    'reader-provided chapter source starts TTS without db/network',
    () async {
      final bridge = _FakeTtsBridge();
      final repository = _FakeRepository();
      final controller = TtsReadingController.testing(
        bridge: bridge,
        repository: repository,
        book: _book,
      );
      addTearDown(controller.dispose);
      final loads = <int>[];
      final source = TtsChapterSource(
        chapters: _chapters,
        load: (meta) async {
          loads.add(meta.index);
          return LoadedChapterContent(
            blocks: [ContentBlock.paragraph('第${meta.index + 1}章网络正文。下一句。')],
            assets: const {},
          );
        },
      );

      await controller.start(
        repository: repository,
        book: _book,
        chapterIndex: 0,
        chapterSource: source,
      );

      expect(controller.state, 'speaking');
      expect(controller.loading, isFalse);
      expect(controller.error, isEmpty);
      expect(controller.chunkCount, greaterThan(0));
      expect(controller.chunks.join(''), contains('第1章网络正文'));
      expect(bridge.played.join(''), contains('第1章网络正文'));
      expect(loads, [0]);
      // Preview/online books have no chapter table rows at all; the supplied
      // source must bypass both metas and local chapter reads.
      expect(repository.metaReads, 0);

      await controller.nextChapter();
      expect(loads, [0, 1]);
      expect(controller.chapters[controller.chapterPosition].index, 1);
      expect(controller.chunks.join(''), contains('第2章网络正文'));
    },
  );

  test(
    'empty chapter list ends in error instead of an endless loading state',
    () async {
      final repository = _FakeRepository();
      final controller = TtsReadingController.testing(
        bridge: _FakeTtsBridge(),
        repository: repository,
        book: _book,
      );
      addTearDown(controller.dispose);

      await controller.start(
        repository: repository,
        book: _book,
        chapterIndex: 0,
      );

      expect(repository.metaReads, 1);
      expect(controller.loading, isFalse);
      expect(controller.state, 'error');
      expect(controller.error, contains('没有可朗读'));
    },
  );
}
