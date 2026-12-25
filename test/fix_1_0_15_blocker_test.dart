// 1.0.15 blocker fix, dead-code half: every deleted symbol
// stays deleted (source negative assertions over lib/ and
// android/), retained test seams carry @visibleForTesting,
// and the 翻页动画 chips Wrap instead of overflowing.
import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:moli_reader/core/reader_settings.dart';
import 'package:moli_reader/features/reader/interface_panel.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  test('deleted dead code does not come back', () {
    expect(File('lib/import/reader_native_channel.dart').existsSync(), isFalse);
    const dead = [
      'ReaderNativeChannel',
      'setVolumeKeyEnabled',
      'remainingChapterLabel',
      'estimateRemainingMinutes',
      'seekTargetForPercent',
      'readerCharsPerMinute',
      'nudgeRange',
      'stepWordRange',
      'displayText',
      'withAssetId',
      'rowY',
      'hasBook',
      'showReaderInterfacePanel',
      'MoliDrawerConstraints',
      'sanitiseSvgMarkup',
      'extraLineSpacing',
    ];
    final sources = <File>[
      for (final root in ['lib', 'android'])
        for (final entity in Directory(root).listSync(recursive: true))
          if (entity is File &&
              (entity.path.endsWith('.dart') || entity.path.endsWith('.kt')))
            entity,
    ];
    expect(sources, isNotEmpty);
    for (final file in sources) {
      final source = file.readAsStringSync();
      for (final name in dead) {
        expect(
          source,
          isNot(contains(name)),
          reason: '${file.path} still contains dead $name',
        );
      }
      // Word-boundary forms that share prefixes with live code:
      // readLazyEpubChapter( vs ...Cached(, getAssetBytes( vs
      // getAssetBytesForIds(.
      expect(
        RegExp(r'\breadLazyEpubChapter\(').hasMatch(source),
        isFalse,
        reason: '${file.path} still contains readLazyEpubChapter(',
      );
      expect(
        RegExp(r'\bgetAssetBytes\(').hasMatch(source),
        isFalse,
        reason: '${file.path} still contains getAssetBytes(',
      );
    }
  });

  test('retained test seams are marked @visibleForTesting', () {
    final seams = {
      'lib/data/library_repository.dart': 'getBookAssets',
      'lib/features/library/library_controller.dart': 'importData',
      'lib/data/storage_migration.dart': 'storedChapterBytesForBook',
    };
    for (final entry in seams.entries) {
      final source = File(entry.key).readAsStringSync();
      final at = source.indexOf(entry.value);
      expect(at, greaterThan(0), reason: entry.key);
      expect(
        source.substring(0, at),
        contains('@visibleForTesting'),
        reason: '${entry.key} ${entry.value} seam unmarked',
      );
      // The annotation directly precedes the declaration.
      final before = source.substring(0, at);
      expect(
        before.lastIndexOf('@visibleForTesting'),
        greaterThan(before.length - 400),
        reason: '${entry.key} ${entry.value} annotation not adjacent',
      );
    }
  });

  testWidgets('翻页动画 chips wrap: narrow width + large text, no overflow', (
    tester,
  ) async {
    tester.view.physicalSize = const Size(320, 900);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    await tester.pumpWidget(
      MaterialApp(
        builder: (context, child) => MediaQuery(
          data: MediaQuery.of(context)
              .copyWith(textScaler: const TextScaler.linear(1.3)),
          child: child!,
        ),
        home: Scaffold(
          body: ReaderInterfacePanel(
            settings: const ReaderSettings(),
            onChanged: (_) {},
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();
    await tester.scrollUntilVisible(
      find.text('翻页动画'),
      200,
      scrollable: find.byType(Scrollable).first,
    );
    await tester.pumpAndSettle();
    expect(find.text('滑动'), findsOneWidget);
    expect(tester.takeException(), isNull);
    // Source guard: the chips live in a Wrap with panel spacing.
    final source = File('lib/features/reader/interface_panel.dart')
        .readAsStringSync();
    final section = source.substring(
      source.indexOf("const _SectionLabel('翻页动画')"),
    );
    expect(section, contains('Wrap('));
    expect(section, contains('spacing: MoliSpace.sm'));
    expect(section, contains('runSpacing: MoliSpace.sm'));
  });
}
