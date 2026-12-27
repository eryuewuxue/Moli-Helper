import 'dart:async';

import 'package:flutter_test/flutter_test.dart';
import 'package:moli_reader/data/library_repository.dart';
import 'package:moli_reader/features/reader/tts_engine.dart';

class _StallingTtsBridge extends SystemTtsBridge {
  final statusCompleter = Completer<SystemTtsStatus>();

  @override
  Future<SystemTtsStatus> status() => statusCompleter.future;

  @override
  Future<void> stop() async {}
}

class _RecordingRepository implements LibraryRepository {
  final reads = <int>[];

  @override
  Future<Chapter?> getChapter(String bookId, int index) async {
    reads.add(index);
    return null;
  }

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

const _book = Book(
  id: 'tts-epoch-book',
  title: '旧状态回归',
  author: 'test',
  format: 'txt',
  fileName: 'tts-epoch.txt',
  totalWords: 12,
  addedAt: 0,
  sourceBytes: 12,
);

final _chapters = [
  ChapterMeta(index: 0, title: '第一章', wordCount: 6),
  ChapterMeta(index: 1, title: '第二章', wordCount: 6),
];

TtsReadingController _controller(
  _StallingTtsBridge bridge,
  _RecordingRepository repository,
) => TtsReadingController.testing(
  bridge: bridge,
  repository: repository,
  book: _book,
  chapters: _chapters,
  chunks: const ['第一句。', '第二句。'],
  initialState: 'speaking',
);

void main() {
  test(
    'stop invalidates an in-flight completed status and suppresses auto-next',
    () async {
      final bridge = _StallingTtsBridge();
      final repository = _RecordingRepository();
      final controller = _controller(bridge, repository);

      final inFlight = controller.debugRefreshStatus();
      await controller.stop();
      bridge.statusCompleter.complete(
        const SystemTtsStatus(state: 'completed', chunkIndex: 0, chunkCount: 2),
      );
      await inFlight;

      expect(controller.state, 'idle');
      expect(controller.chunkIndex, 0);
      expect(repository.reads, isEmpty);
      controller.dispose();
    },
  );

  test('dispose invalidates an in-flight status without notifying', () async {
    final bridge = _StallingTtsBridge();
    final controller = _controller(bridge, _RecordingRepository());

    final inFlight = controller.debugRefreshStatus();
    controller.dispose();
    bridge.statusCompleter.complete(
      const SystemTtsStatus(
        state: 'error',
        error: 'old engine failure',
        chunkIndex: 0,
        chunkCount: 2,
      ),
    );
    await inFlight;

    expect(controller.state, 'speaking');
    expect(controller.error, isEmpty);
  });
}
