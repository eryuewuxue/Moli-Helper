// Batch45: 选区优化——拖手柄放大镜、跨页续选（边缘停留翻页）、
// 手柄竖线按行高对齐；菜单第一行复制/笔记/朗读/搜本书/字典
// 横向可滑；朗读只读选中文字、色块标进度、不进朗读页，
// 点停止/取消选区停止。
import 'dart:convert';
import 'dart:io';
import 'dart:ui' as ui;

import 'package:drift/native.dart';
import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:moli_reader/app.dart';
import 'package:moli_reader/data/database.dart';
import 'package:moli_reader/data/library_repository.dart';
import 'package:moli_reader/features/library/library_controller.dart';
import 'package:moli_reader/features/reader/reader_screen.dart';
import 'package:moli_reader/features/reader/text_selection.dart';
import 'package:moli_reader/features/reader/tts_engine.dart';
import 'package:moli_reader/import/import_service.dart';
import 'package:moli_reader/widgets/book_cover.dart';
import 'package:provider/provider.dart';

const _outDir = '/home/hatch/workspace/your_files/screenshots';

Future<void> _shot(WidgetTester tester, String name) async {
  final boundary = tester.renderObject<RenderRepaintBoundary>(
    find.byKey(const ValueKey('shot')),
  );
  await tester.runAsync(() async {
    final image = await boundary.toImage(pixelRatio: 2);
    final bytes = await image.toByteData(format: ui.ImageByteFormat.png);
    final dir = Directory(_outDir);
    await dir.create(recursive: true);
    await File('${dir.path}/$name').writeAsBytes(bytes!.buffer.asUint8List());
  });
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  test('speech chunks keep offsets; offset maps back to anchors', () {
    const text = '茉莉在窗边读书。雨声很轻，她慢慢翻页！\n\n第二段开始，继续读下去。';
    final chunks = splitSelectionSpeechChunks(text, limit: 12);
    expect(chunks.length, greaterThan(2));
    for (final chunk in chunks) {
      expect(text.substring(chunk.start, chunk.end), chunk.text);
    }
    final span = SelectionSpan(
      const SelectionAnchor(0, 2),
      const SelectionAnchor(1, 4),
    );
    const blocks = ['甲乙丙丁戊', '己庚辛壬癸'];
    // textOf = '丙丁戊\n\n己庚辛壬'
    expect(span.textOf(blocks), '丙丁戊\n\n己庚辛壬');
    expect(
      anchorForSelectionTextOffset(span, blocks, 0),
      const SelectionAnchor(0, 2),
    );
    expect(
      anchorForSelectionTextOffset(span, blocks, 3),
      const SelectionAnchor(0, 5),
    );
    expect(
      anchorForSelectionTextOffset(span, blocks, 5),
      const SelectionAnchor(1, 0),
    );
    expect(
      anchorForSelectionTextOffset(span, blocks, 8),
      const SelectionAnchor(1, 3),
    );
  });

  testWidgets(
    'menu order+scroll, magnifier, cross-page drag, selection speech',
    (tester) async {
      tester.view.physicalSize = const Size(412 * 2, 915 * 2);
      tester.view.devicePixelRatio = 2;
      addTearDown(tester.view.reset);

      // Mock system TTS channel.
      final ttsCalls = <String>[];
      List<String> spokenChunks = const [];
      var speaking = false;
      tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(
        const MethodChannel('com.moli.reader/tts'),
        (call) async {
          ttsCalls.add(call.method);
          switch (call.method) {
            case 'play':
              spokenChunks = [
                for (final c in (call.arguments as Map)['chunks'] as List) '$c',
              ];
              speaking = true;
              return null;
            case 'stop':
              speaking = false;
              return null;
            case 'status':
              return {
                'state': speaking ? 'speaking' : 'idle',
                'chunkIndex': 0,
                'chunkCount': spokenChunks.length,
                'error': '',
                'voices': const [],
              };
            default:
              return null;
          }
        },
      );
      addTearDown(() async {
        tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(
          const MethodChannel('com.moli.reader/tts'),
          null,
        );
      });

      final db = AppDatabase(NativeDatabase.memory());
      final repo = LibraryRepository(db);
      final controller = LibraryController(
        repository: repo,
        importService: ImportService(repo),
      );
      addTearDown(() async {
        controller.dispose();
        await db.close();
      });

      final text = StringBuffer('第一章 风从海上来\n');
      for (var i = 0; i < 120; i++) {
        text.writeln(
          '第${i + 1}段。茉莉在窗边慢慢翻着旧书，纸页间有淡淡的香气，'
          '窗外的雨声一阵一阵，像谁在远处轻轻敲着门。她把这一页读完，'
          '又忍不住再读一遍，心里十分安静。',
        );
        text.writeln();
      }
      await tester.runAsync(() async {
        await controller.importData([
          ImportFileData(
            name: '选文朗读.txt',
            bytes: Uint8List.fromList(utf8.encode(text.toString())),
          ),
        ]);
      });
      await tester.pumpWidget(
        ChangeNotifierProvider<LibraryController>.value(
          value: controller,
          child: const RepaintBoundary(key: ValueKey('shot'), child: MoliApp()),
        ),
      );
      await tester.pump();
      await tester.pumpAndSettle(const Duration(milliseconds: 80));
      await tester.tap(find.byType(BookCover).first);
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 450));
      await tester.pumpAndSettle(const Duration(milliseconds: 80));
      expect(find.byType(ReaderScreen), findsOneWidget);
      double page() =>
          tester.widget<PageView>(find.byType(PageView)).controller!.page!;
      expect(page(), 0);

      // Long-press select: menu row order + handle height.
      await tester.longPressAt(const Offset(160, 340));
      await tester.pumpAndSettle(const Duration(milliseconds: 80));
      expect(find.byKey(const ValueKey('selection-overlay')), findsOneWidget);
      Finder toolbarText(String label) => find.descendant(
        of: find.byKey(const ValueKey('selection-toolbar-actions')),
        matching: find.text(label),
      );
      for (final label in ['复制', '笔记', '朗读', '搜本书', '字典']) {
        expect(toolbarText(label), findsOneWidget, reason: label);
      }
      double dxOf(String label) => tester.getCenter(toolbarText(label)).dx;
      expect(dxOf('复制') < dxOf('笔记'), isTrue);
      expect(dxOf('笔记') < dxOf('朗读'), isTrue);
      expect(dxOf('朗读') < dxOf('搜本书'), isTrue);
      expect(dxOf('搜本书') < dxOf('字典'), isTrue);
      final handleSize = tester.getSize(
        find.byKey(const ValueKey('selection-handle-end')),
      );
      expect(
        handleSize.height,
        greaterThan(48),
        reason: 'handle box covers line height + knob',
      );
      await _shot(tester, 'batch45-selection-menu.png');

      // First row scrolls horizontally to reveal 字典 fully.
      final actions = find.byKey(const ValueKey('selection-toolbar-actions'));
      await tester.drag(actions, const Offset(-160, 0));
      await tester.pumpAndSettle(const Duration(milliseconds: 80));
      expect(tester.getCenter(toolbarText('字典')).dx, lessThan(412));

      // Drag end handle: magnifier shows while dragging.
      final endCentre = tester.getCenter(
        find.byKey(const ValueKey('selection-handle-end')),
      );
      final gesture = await tester.startGesture(endCentre);
      await gesture.moveBy(const Offset(40, 70));
      await tester.pump();
      expect(find.byKey(const ValueKey('selection-magnifier')), findsOneWidget);
      await _shot(tester, 'batch45-selection-magnifier.png');

      // Hold at bottom edge: dwell flips to next page, selection
      // keeps growing across pages without releasing.
      await gesture.moveTo(const Offset(300, 862));
      await tester.pump();
      for (var i = 0; i < 30 && page() < 1; i++) {
        await tester.pump(const Duration(milliseconds: 120));
      }
      expect(page(), 1, reason: 'edge dwell turned the page');
      await gesture.moveTo(const Offset(300, 520));
      await tester.pump();
      await gesture.up();
      await tester.pumpAndSettle(const Duration(milliseconds: 80));
      expect(find.byKey(const ValueKey('selection-magnifier')), findsNothing);
      expect(toolbarText('朗读'), findsOneWidget);

      // Selection really spans pages: copied text is long.
      String? copied;
      tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(
        SystemChannels.platform,
        (call) async {
          if (call.method == 'Clipboard.setData') {
            copied = (call.arguments as Map)['text'] as String?;
          }
          return null;
        },
      );

      // Read aloud: only selected text, in place, progress block.
      await tester.tap(toolbarText('朗读'));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 600));
      expect(ttsCalls, contains('play'));
      expect(spokenChunks, isNotEmpty);
      expect(spokenChunks.join().length, greaterThan(300));
      expect(TtsReadingController.instance.isSelectionSpeech, isTrue);
      expect(TtsReadingController.instance.miniPlayerHidden, isTrue);
      expect(find.byType(ReaderScreen), findsOneWidget);
      expect(
        find.byKey(const ValueKey('selection-speech-progress')),
        findsOneWidget,
      );
      expect(toolbarText('停止'), findsOneWidget);
      await _shot(tester, 'batch45-selection-reading.png');

      // Tap stop: speech stops, selection stays.
      await tester.tap(toolbarText('停止'));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 300));
      expect(speaking, isFalse);
      expect(toolbarText('朗读'), findsOneWidget);
      expect(find.byKey(const ValueKey('selection-overlay')), findsOneWidget);

      // Start again, then cancel selection: speech stops too.
      await tester.tap(toolbarText('朗读'));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 600));
      expect(speaking, isTrue);
      await tester.tap(find.byTooltip('取消选文'));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 300));
      expect(speaking, isFalse);
      expect(find.byKey(const ValueKey('selection-overlay')), findsNothing);
      expect(copied, isNull);
      await tester.pump(const Duration(milliseconds: 1400));
    },
  );
}
