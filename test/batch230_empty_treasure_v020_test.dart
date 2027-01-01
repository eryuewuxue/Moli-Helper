// batch230：空宝藏页定版文案、四类特色卡片（小说/漫画/音频/
// 视频，不再三本书、无试读示例），版本基线 0.2.0（后续 0.2.1、0.2.2 自动递增）。
import 'dart:io';
import 'dart:ui' as ui;

import 'package:drift/native.dart';
import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:provider/provider.dart';
import 'package:moli_reader/core/app_theme.dart';
import 'package:moli_reader/data/database.dart';
import 'package:moli_reader/data/library_repository.dart';
import 'package:moli_reader/features/library/library_controller.dart';
import 'package:moli_reader/features/library/library_screen.dart';
import 'package:moli_reader/import/import_service.dart';

void main() {
  test('版本基线 0.2.0+217，关于页同步', () {
    final pubspec = File('pubspec.yaml').readAsStringSync();
    expect(pubspec, contains('version: 0.2.0+217'));
    expect(MoliAppInfo.versionLabel, '0.2.0');
    final workflow = File('.github/workflows/build-apk.yml').readAsStringSync();
    expect(workflow, contains('0.2.1、0.2.2'));
    expect(workflow, isNot(contains('当前 0.1.0')));
  });

  testWidgets('空宝藏页文案与四类卡片', (tester) async {
    tester.view.physicalSize = const Size(412, 915);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);

    final db = AppDatabase(NativeDatabase.memory());
    final repo = LibraryRepository(db);
    addTearDown(db.close);
    final controller = LibraryController(
      repository: repo,
      importService: ImportService(repo),
    );
    addTearDown(controller.dispose);

    await tester.pumpWidget(
      ChangeNotifierProvider<LibraryController>.value(
        value: controller,
        child: MaterialApp(
          theme: MoliTheme.light(),
          home: const RepaintBoundary(
            key: ValueKey('empty-treasure-shot'),
            child: LibraryScreen(),
          ),
        ),
      ),
    );
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 800));

    expect(find.textContaining('宝藏还是空的'), findsOneWidget);
    expect(find.textContaining('先放点喜欢的进来'), findsOneWidget);
    expect(
      find.textContaining('小说、漫画、音频、视频，还有本地文件、在线链接、扩展和扩展+，都收在这里'),
      findsOneWidget,
    );
    for (final label in ['小说', '漫画', '音频', '视频']) {
      expect(find.text(label), findsWidgets, reason: label);
    }
    expect(find.textContaining('书架还是空的'), findsNothing);
    expect(find.textContaining('纯本地'), findsNothing);
    expect(find.textContaining('无网络权限'), findsNothing);
    expect(find.textContaining('夜航札记'), findsNothing);
    expect(find.textContaining('试读示例'), findsNothing);
    expect(find.textContaining('茉莉与旧书页'), findsNothing);
    expect(find.text('TXT'), findsNothing);
    expect(find.text('EPUB'), findsNothing);
    expect(find.textContaining('NOVEL'), findsNothing);
    expect(tester.takeException(), isNull);

    // 四项图案和名字整组居中：首尾名字中心对称于屏幕中心。
    final firstCenter = tester.getCenter(find.text('小说').first);
    final lastCenter = tester.getCenter(find.text('视频').first);
    expect((firstCenter.dx + lastCenter.dx) / 2, closeTo(206, 1));
    expect(firstCenter.dy, closeTo(lastCenter.dy, 1));
    // 整组明显收窄，不再撑满卡片宽度。
    expect(lastCenter.dx - firstCenter.dx, lessThan(170));

    // 整片空宝藏区域（图案+文案+按钮整组）在页面区域上下左右
    // 居中：左右对屏幕中心，上下对标题以下、底栏以上区域中心
    // （标题底约 134，底栏留白 104，区域中心约 (134+811)/2）。
    final groupTop = tester.getTopLeft(find.text('小说').first).dy - 44;
    final groupBottom = tester.getBottomRight(find.textContaining('导入本地文件')).dy;
    expect((groupTop + groupBottom) / 2, closeTo(472, 16));
    final headlineCenter = tester.getCenter(find.textContaining('宝藏还是空的'));
    expect(headlineCenter.dx, closeTo(206, 1));

    final boundary = tester.renderObject<RenderRepaintBoundary>(
      find.byKey(const ValueKey('empty-treasure-shot')),
    );
    await tester.runAsync(() async {
      final image = await boundary.toImage(pixelRatio: 2);
      final bytes = await image.toByteData(format: ui.ImageByteFormat.png);
      final dir = Directory('/home/hatch/workspace/your_files/screenshots');
      await dir.create(recursive: true);
      await File('${dir.path}/batch230-empty-treasure-region-centered.png')
          .writeAsBytes(bytes!.buffer.asUint8List());
    });
  });
}
