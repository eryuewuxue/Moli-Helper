// batch203：阅读器默认无分割线、导入背景默认不透明、
// 「页面与背景」导入/导出排版背景 ZIP（边距/上下信息栏/分割线/
// 背景图/透明度/字体；亮度、翻页不打包）。
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';
import 'dart:ui' as ui;

import 'package:archive/archive.dart';
import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:moli_reader/core/app_theme.dart';
import 'package:moli_reader/core/reader_settings.dart';
import 'package:moli_reader/features/reader/custom_background.dart';
import 'package:moli_reader/features/reader/interface_panel.dart';
import 'package:moli_reader/features/reader/reader_layout_pack.dart';

const _outDir = '/home/hatch/workspace/your_files/screenshots';

Uint8List _pngBytes(int seed) => Uint8List.fromList([
  0x89, 0x50, 0x4E, 0x47, 0x0D, 0x0A, 0x1A, 0x0A, //
  ...List.filled(64, seed),
]);

void main() {
  group('defaults', () {
    test('reader defaults to no divider lines', () {
      const settings = ReaderSettings();
      expect(settings.showDividers, isFalse);
      expect(settings.showHeaderDivider, isFalse);
      expect(settings.showFooterDivider, isFalse);
      // Absent keys (fresh / old backup) also default off.
      final restored = ReaderSettings.fromJson(const {});
      expect(restored.showHeaderDivider, isFalse);
      expect(restored.showFooterDivider, isFalse);
    });

    test('explicit divider choices are never overwritten', () {
      final on = ReaderSettings.fromJson(const {
        'showDividers': true,
        'showHeaderDivider': true,
        'showFooterDivider': false,
      });
      expect(on.showHeaderDivider, isTrue);
      expect(on.showFooterDivider, isFalse);
      // Legacy combined switch still seeds both sides.
      final legacy = ReaderSettings.fromJson(const {'showDividers': true});
      expect(legacy.showHeaderDivider, isTrue);
      expect(legacy.showFooterDivider, isTrue);
    });

    test('imported background defaults to fully opaque', () async {
      const background = CustomReaderBackground(
        id: 'a',
        name: '山水',
        fileName: 'a.png',
      );
      expect(background.opacity, 1.0);
      final restored = CustomReaderBackground.fromJson(const {
        'id': 'a',
        'name': '山水',
        'fileName': 'a.png',
      });
      expect(restored!.opacity, 1.0);
      // A stored opacity is respected.
      final stored = CustomReaderBackground.fromJson(const {
        'id': 'a',
        'name': '山水',
        'fileName': 'a.png',
        'opacity': 0.5,
      });
      expect(stored!.opacity, 0.5);

      final dir = await Directory.systemTemp.createTemp('moli_bg203_');
      addTearDown(() => dir.delete(recursive: true));
      final saved = await saveCustomBackgroundBytes(
        dir: dir,
        sourceName: '山水.png',
        bytes: _pngBytes(7),
      );
      expect(saved.opacity, 1.0);
    });
  });

  group('layout pack', () {
    late Directory bgDir;
    late Directory fontDir;
    late Directory bgDir2;
    late Directory fontDir2;

    setUp(() async {
      bgDir = await Directory.systemTemp.createTemp('moli_pack_bg_');
      fontDir = await Directory.systemTemp.createTemp('moli_pack_font_');
      bgDir2 = await Directory.systemTemp.createTemp('moli_pack_bg2_');
      fontDir2 = await Directory.systemTemp.createTemp('moli_pack_font2_');
    });
    tearDown(() async {
      for (final dir in [bgDir, fontDir, bgDir2, fontDir2]) {
        await dir.delete(recursive: true);
      }
    });

    Future<ReaderSettings> sourceSettings() async {
      final background = await saveCustomBackgroundBytes(
        dir: bgDir,
        sourceName: '山水.png',
        bytes: _pngBytes(9),
        averageLuminance: 0.8,
      );
      return const ReaderSettings().copyWith(
        paletteId: 'paper',
        fontSize: 22,
        lineHeight: 2.1,
        paragraphSpacing: 0.4,
        firstLineIndent: 0,
        justify: true,
        fontWeightMode: ReaderFontWeightMode.bold,
        marginLeft: 30,
        marginTop: 18,
        headerMarginTop: 8,
        footerMarginBottom: 9,
        showHeaderDivider: true,
        showFooterDivider: false,
        headerLeft: '{书名}',
        headerRight: '{时间}',
        footerCenter: '{页码}/{总页数}',
        headerFontSize: 13,
        infoTextColorArgb: 0xFF334455,
        pageTurnMode: PageTurnMode.cover,
        brightnessMode: ReaderBrightnessMode.manual,
        brightnessValue: 0.3,
        customBackgrounds: [
          CustomReaderBackground(
            id: background.id,
            name: '山水',
            fileName: background.fileName,
            opacity: 0.6,
            textColorArgb: 0xFF26241F,
            averageLuminance: 0.8,
          ),
        ],
        customBackgroundId: background.id,
      );
    }

    test('export names the pack after the background', () async {
      final settings = await sourceSettings();
      expect(readerLayoutPackFileName(settings), '茉莉-山水.zip');
      final pack = await buildReaderLayoutPack(
        settings,
        backgroundsDirectory: bgDir,
        fontsDirectory: fontDir,
      );
      expect(pack.fileName, '茉莉-山水.zip');
      final archive = ZipDecoder().decodeBytes(pack.bytes);
      final names = archive.files.map((f) => f.name).toSet();
      expect(names, contains('manifest.json'));
      expect(names, contains('settings.json'));
      expect(names.any((n) => n.startsWith('backgrounds/')), isTrue);
      // 亮度、翻页不打包。
      final payload = jsonDecode(
        utf8.decode(
          archive.files.firstWhere((f) => f.name == 'settings.json').content
              as List<int>,
        ),
      ) as Map<String, dynamic>;
      final exported = payload['settings'] as Map<String, dynamic>;
      expect(exported.containsKey('brightnessValue'), isFalse);
      expect(exported.containsKey('brightnessMode'), isFalse);
      expect(exported.containsKey('pageTurnMode'), isFalse);
      expect(exported.containsKey('autoTurnSeconds'), isFalse);
      // 边距/上下信息栏/分割线在包里。
      expect(exported['marginLeft'], 30);
      expect(exported['headerLeft'], '{书名}');
      expect(exported['footerCenter'], '{页码}/{总页数}');
      expect(exported['showHeaderDivider'], isTrue);
    });

    test('builtin palette pack is named after the palette', () async {
      const settings = ReaderSettings();
      expect(readerLayoutPackFileName(settings), '茉莉-素白.zip');
      final pack = await buildReaderLayoutPack(
        settings,
        backgroundsDirectory: bgDir,
        fontsDirectory: fontDir,
      );
      final archive = ZipDecoder().decodeBytes(pack.bytes);
      expect(
        archive.files.any((f) => f.name.startsWith('backgrounds/')),
        isFalse,
      );
    });

    test(
      'round trip restores layout, margins, info bars, background',
      () async {
        final source = await sourceSettings();
        final pack = await buildReaderLayoutPack(
          source,
          backgroundsDirectory: bgDir,
          fontsDirectory: fontDir,
        );
        // Target device: different layout, own session choices, and an
        // unrelated imported background that must survive the import.
        final other = await saveCustomBackgroundBytes(
          dir: bgDir2,
          sourceName: '海边.png',
          bytes: _pngBytes(3),
        );
        final current = const ReaderSettings().copyWith(
          fontSize: 16,
          pageTurnMode: PageTurnMode.vertical,
          brightnessMode: ReaderBrightnessMode.manual,
          brightnessValue: 0.7,
          customBackgrounds: [other],
        );
        final next = await importReaderLayoutPack(
          current,
          pack.bytes,
          backgroundsDirectory: bgDir2,
          fontsDirectory: fontDir2,
        );
        expect(next.paletteId, 'paper');
        expect(next.fontSize, 22);
        expect(next.lineHeight, 2.1);
        expect(next.justify, isTrue);
        expect(next.fontWeightMode, ReaderFontWeightMode.bold);
        expect(next.marginLeft, 30);
        expect(next.marginTop, 18);
        expect(next.headerMarginTop, 8);
        expect(next.footerMarginBottom, 9);
        expect(next.showHeaderDivider, isTrue);
        expect(next.showFooterDivider, isFalse);
        expect(next.headerLeft, '{书名}');
        expect(next.footerCenter, '{页码}/{总页数}');
        expect(next.headerFontSize, 13);
        expect(next.infoTextColorArgb, 0xFF334455);
        // 亮度、翻页保持本机现状，不被包覆盖。
        expect(next.pageTurnMode, PageTurnMode.vertical);
        expect(next.brightnessValue, 0.7);
        // 背景图恢复并选中，透明度/字色随包；本机其它背景保留。
        expect(next.customBackground?.name, '山水');
        expect(next.customBackground?.opacity, 0.6);
        expect(next.customBackground?.textColorArgb, 0xFF26241F);
        expect(
          next.customBackgrounds.map((b) => b.name),
          containsAll(['山水', '海边']),
        );
        final restoredFile = await resolveCustomBackgroundFile(
          next.customBackground!,
          directory: bgDir2,
        );
        expect(restoredFile, isNotNull);
        expect(await restoredFile!.readAsBytes(), _pngBytes(9));
      },
    );

    test('bad packages error clearly and write nothing', () async {
      const current = ReaderSettings();
      Future<void> expectBad(Uint8List bytes, String needle) async {
        await expectLater(
          importReaderLayoutPack(
            current,
            bytes,
            backgroundsDirectory: bgDir2,
            fontsDirectory: fontDir2,
          ),
          throwsA(
            isA<ReaderLayoutPackException>().having(
              (e) => e.message,
              'message',
              contains(needle),
            ),
          ),
        );
        expect(await bgDir2.list().toList(), isEmpty);
        expect(await fontDir2.list().toList(), isEmpty);
      }

      await expectBad(Uint8List.fromList([1, 2, 3]), '不是茉莉排版背景压缩包');
      // A zip without the manifest is not a layout pack.
      final stray = Archive()
        ..addFile(ArchiveFile('hello.txt', 2, utf8.encode('hi')));
      await expectBad(ZipEncoder().encodeBytes(stray), '不是茉莉排版背景压缩包');
      // Path traversal entries are rejected outright.
      final evil = Archive()
        ..addFile(
          ArchiveFile(
            'manifest.json',
            2,
            utf8.encode(
              jsonEncode({'format': readerLayoutPackFormat, 'version': 1}),
            ),
          ),
        )
        ..addFile(
          ArchiveFile(
            'settings.json',
            2,
            utf8.encode(jsonEncode({'settings': {}})),
          ),
        )
        ..addFile(ArchiveFile('../evil.png', 2, [1, 2]));
      await expectBad(ZipEncoder().encodeBytes(evil), '结构不对');
    });

    test('export with a missing active background file errors', () async {
      final settings = const ReaderSettings().copyWith(
        customBackgrounds: const [
          CustomReaderBackground(
            id: 'gone',
            name: '丢失的背景',
            fileName: 'gone.png',
          ),
        ],
        customBackgroundId: 'gone',
      );
      await expectLater(
        buildReaderLayoutPack(
          settings,
          backgroundsDirectory: bgDir,
          fontsDirectory: fontDir,
        ),
        throwsA(
          isA<ReaderLayoutPackException>().having(
            (e) => e.message,
            'message',
            contains('文件缺失'),
          ),
        ),
      );
    });
  });

  testWidgets('页面与背景行导入导出按钮 + 导出文件名 + 导入生效', (tester) async {
    tester.view.physicalSize = const Size(412 * 2, 915 * 2);
    tester.view.devicePixelRatio = 2;
    addTearDown(tester.view.reset);
    var current = const ReaderSettings().copyWith(
      customBackgrounds: const [
        CustomReaderBackground(id: 'a', name: '山水', fileName: 'a.png'),
      ],
      customBackgroundId: 'a',
    );
    String? exportedName;
    await tester.pumpWidget(
      RepaintBoundary(
        key: const ValueKey('batch203-shot'),
        child: MaterialApp(
          theme: MoliTheme.light(),
          home: Scaffold(
            body: StatefulBuilder(
              builder: (context, setState) => ReaderInterfacePanel(
                settings: current,
                onChanged: (next) => setState(() => current = next),
                onExportLayoutPack: (settings) async {
                  exportedName = readerLayoutPackFileName(settings);
                  return '已保存 $exportedName';
                },
                onImportLayoutPack: (settings) async =>
                    settings.copyWith(paletteId: 'paper', fontSize: 24),
              ),
            ),
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();
    expect(find.text('页面与背景'), findsOneWidget);
    expect(find.byKey(const ValueKey('layout-pack-import')), findsOneWidget);
    expect(find.byKey(const ValueKey('layout-pack-export')), findsOneWidget);
    // 按钮在标题行右边。
    final labelX = tester.getTopLeft(find.text('页面与背景')).dx;
    final importX = tester
        .getTopLeft(find.byKey(const ValueKey('layout-pack-import')))
        .dx;
    expect(importX, greaterThan(labelX));

    Future<void> shot(String file) async {
      final boundary = tester.renderObject<RenderRepaintBoundary>(
        find.byKey(const ValueKey('batch203-shot')),
      );
      await tester.runAsync(() async {
        final image = await boundary.toImage(pixelRatio: 1);
        final bytes = await image.toByteData(format: ui.ImageByteFormat.png);
        final dir = Directory(_outDir);
        await dir.create(recursive: true);
        await File('${dir.path}/$file')
            .writeAsBytes(bytes!.buffer.asUint8List());
      });
    }

    await shot('batch203-layout-pack-buttons.png');
    await tester.tap(find.byKey(const ValueKey('layout-pack-export')));
    await tester.pumpAndSettle();
    expect(exportedName, '茉莉-山水.zip');
    expect(find.text('已保存 茉莉-山水.zip'), findsOneWidget);
    await shot('batch203-layout-pack-export.png');

    await tester.tap(find.byKey(const ValueKey('layout-pack-import')));
    await tester.pumpAndSettle();
    expect(current.paletteId, 'paper');
    expect(current.fontSize, 24);
  });

  testWidgets('信息抽屉：字体大小完整显示 + 模板编辑重设计', (tester) async {
    tester.view.physicalSize = const Size(412 * 2, 915 * 2);
    tester.view.devicePixelRatio = 2;
    addTearDown(tester.view.reset);
    var current = const ReaderSettings();
    await tester.pumpWidget(
      RepaintBoundary(
        key: const ValueKey('batch203-info-shot'),
        child: MaterialApp(
          theme: MoliTheme.light(),
          home: Scaffold(
            body: StatefulBuilder(
              builder: (context, setState) => ReaderInterfacePanel(
                settings: current,
                onChanged: (next) => setState(() => current = next),
              ),
            ),
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();
    await tester.ensureVisible(find.text('更多排版'));
    await tester.tap(find.text('更多排版'));
    await tester.pumpAndSettle();
    await tester.ensureVisible(find.text('信息'));
    await tester.tap(find.text('信息'));
    await tester.pumpAndSettle();
    // 「字体大小」完整显示，不再省略号截断。
    expect(find.text('字体大小'), findsWidgets);
    final labelSize = tester.getSize(find.text('字体大小').first);
    expect(labelSize.width, greaterThan(56));

    Future<void> shot(String file) async {
      final boundary = tester.renderObject<RenderRepaintBoundary>(
        find.byKey(const ValueKey('batch203-info-shot')),
      );
      await tester.runAsync(() async {
        final image = await boundary.toImage(pixelRatio: 1);
        final bytes = await image.toByteData(format: ui.ImageByteFormat.png);
        final dir = Directory(_outDir);
        await dir.create(recursive: true);
        await File('${dir.path}/$file')
            .writeAsBytes(bytes!.buffer.asUint8List());
      });
    }

    await shot('batch203-info-sheet.png');
    // 打开页眉左侧模板编辑，点选占位符后完成生效。
    await tester.tap(find.text('{章节}'));
    await tester.pumpAndSettle();
    expect(find.text('编辑左侧内容'), findsOneWidget);
    expect(find.text('预览'), findsOneWidget);
    expect(find.text('点选添加'), findsOneWidget);
    await shot('batch203-template-editor.png');
    await tester.tap(find.text('{书名}').last); // 占位符胶囊
    await tester.pumpAndSettle();
    await tester.tap(find.text('完成'));
    await tester.pumpAndSettle();
    expect(current.headerLeft, '{章节}{书名}');
  });
}
