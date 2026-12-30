// Batch115 性能优化第二阶段：边缘模糊停稳降单层。
// 快照方案经探针否决（带单独捕获丢 backdrop、整页捕获无失效信号），
// 改为：停稳 650ms 后双层 morph 240ms 合并为单层全高 backdrop
// （sigma 28、tint=双层合并 alpha），静止局部重绘每带 1 pass
// （全屏 2 pass / 1.0 带面积，原 4 pass / 1.5 带面积）；
// resume/morph 进度量化 + ImageFilter/渐变预生成缓存，
// 120Hz 同步内帧渲染对象不变、不重跑 backdrop。
// 本测试钉住：状态机、失效条件、sigma/渐变缓存复用、
// 总色调恒定、视觉高度/渐变、像素差、内容变化即时反映、书架截图。
// 截图 412x915，云端字体为方块，以布局与模糊带为准。
import 'dart:io';
import 'dart:math' as math;
import 'dart:typed_data';
import 'dart:ui' as ui;

import 'package:drift/drift.dart' show Value;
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
import 'package:moli_reader/widgets/edge_blur_band.dart';

const _tint = Color(0xFFF4F8FF);

Widget _scene({
  bool blurEnabled = true,
  bool isDark = false,
  bool fromTop = true,
  Color tint = _tint,
  double height = 150,
  Color base = const Color(0xFF1565E8),
  Key? boundaryKey,
}) {
  return Directionality(
    textDirection: TextDirection.ltr,
    child: RepaintBoundary(
      key: boundaryKey,
      child: Stack(
        children: [
          CustomPaint(
            painter: _CheckerPainter(base),
            child: const SizedBox.expand(),
          ),
          Positioned(
            left: 0,
            right: 0,
            top: fromTop ? 0 : null,
            bottom: fromTop ? null : 0,
            height: height,
            child: EdgeBlurBand(
              fromTop: fromTop,
              tint: tint,
              isDark: isDark,
              blurEnabled: blurEnabled,
            ),
          ),
        ],
      ),
    ),
  );
}

class _CheckerPainter extends CustomPainter {
  _CheckerPainter(this.base);
  final Color base;
  @override
  void paint(Canvas canvas, Size size) {
    const cell = 18.0;
    final a = Paint()..color = base;
    final b = Paint()..color = const Color(0xFFFFC400);
    final c = Paint()..color = const Color(0xFF101418);
    for (var y = 0.0; y < size.height; y += cell) {
      for (var x = 0.0; x < size.width; x += cell) {
        final i = (x / cell).floor() + (y / cell).floor() * 3;
        canvas.drawRect(
          Rect.fromLTWH(x, y, cell, cell),
          i % 3 == 0 ? a : (i % 3 == 1 ? b : c),
        );
      }
    }
  }

  @override
  bool shouldRepaint(_CheckerPainter old) => old.base != base;
}

Future<void> _advance(WidgetTester tester, int ms) async {
  var left = ms;
  while (left > 0) {
    final step = math.min(50, left);
    await tester.pump(Duration(milliseconds: step));
    left -= step;
  }
}

int _layers(WidgetTester tester) =>
    find.byType(BackdropFilter).evaluate().length;

Future<Uint8List> _capture(WidgetTester tester, Key key) async {
  final boundary = tester.renderObject<RenderRepaintBoundary>(find.byKey(key));
  final bytes = await tester.runAsync<ByteData?>(() async {
    final image = await boundary.toImage(pixelRatio: 1);
    final data = await image.toByteData(format: ui.ImageByteFormat.rawRgba);
    image.dispose();
    return data;
  });
  return bytes!.buffer.asUint8List();
}

void main() {
  group('batch115 量化与缓存', () {
    test('resume/morph 量化档位', () {
      expect(EdgeBlurBand.quantizeResume(0), 0);
      expect(EdgeBlurBand.quantizeResume(0.001), 1 / 16);
      expect(EdgeBlurBand.quantizeResume(0.5), 0.5);
      expect(EdgeBlurBand.quantizeResume(1), 1);
      expect(EdgeBlurBand.quantizeMorph(0), 0);
      expect(EdgeBlurBand.quantizeMorph(0.5), 0.5);
      expect(EdgeBlurBand.quantizeMorph(1), 1);
      // 同一档内任意进度映射到同一步（120Hz 同步帧渲染不变）。
      expect(
        EdgeBlurBand.quantizeResume(0.501),
        EdgeBlurBand.quantizeResume(0.53),
      );
    });

    test('sigma 预生成缓存复用同一实例', () {
      expect(
        identical(
          EdgeBlurBand.debugFilterForSigma(28),
          EdgeBlurBand.debugFilterForSigma(28),
        ),
        isTrue,
      );
      expect(
        identical(
          EdgeBlurBand.debugFilterForSigma(16),
          EdgeBlurBand.debugFilterForSigma(40),
        ),
        isFalse,
      );
      // 预生成档：resume 双层 16+16 档 + morph 17..28，含重叠去重。
      expect(EdgeBlurBand.debugFilterCacheSize, greaterThanOrEqualTo(28));
    });

    test('总色调在 resume 与 morph 全程恒定（双亮度、多位置）', () {
      for (final isDark in [false, true]) {
        for (final y in [0.0, 0.25, 0.5, 0.75, 1.0]) {
          final rest = EdgeBlurBand.totalTintAlpha(
            progress: 1,
            isDark: isDark,
            bandFraction: y,
          );
          for (final t in [0.0, 0.25, 0.5, 0.75, 1.0]) {
            for (final m in [0.0, 0.25, 0.5, 0.75, 1.0]) {
              expect(
                EdgeBlurBand.totalTintAlpha(
                  progress: t,
                  isDark: isDark,
                  bandFraction: y,
                  morph: m,
                ),
                closeTo(rest, 1e-9),
                reason: 'dark=$isDark y=$y t=$t m=$m',
              );
            }
          }
        }
        // 停稳单层 tint = 双层合并；边缘 resident alpha 不变。
        expect(
          EdgeBlurBand.settledTintAlpha(isDark: isDark),
          closeTo(isDark ? 0.6246 : 0.5708, 1e-3),
        );
        expect(
          EdgeBlurBand.residentTintAlpha(progress: 1, isDark: isDark, morph: 1),
          closeTo(isDark ? 0.62 : 0.52, 1e-9),
        );
      }
    });
  });

  group('batch115 降层状态机', () {
    testWidgets('双层 -> 停稳单层 -> 挂起零层 -> 恢复双层 -> 再停稳单层', (tester) async {
      tester.view.physicalSize = const Size(412, 915);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.reset);

      await tester.pumpWidget(_scene());
      await tester.pump();
      expect(_layers(tester), 2, reason: '初始双层（与现行一致）');

      await _advance(tester, 600);
      expect(_layers(tester), 2, reason: '未到停稳延时仍双层');
      await _advance(tester, 500);
      expect(_layers(tester), 1, reason: '停稳+morph 后单层');

      // 挂起（滚动/翻页/转场）：零 backdrop，且不自行恢复。
      await tester.pumpWidget(_scene(blurEnabled: false));
      await tester.pump();
      expect(_layers(tester), 0);
      await _advance(tester, 2000);
      expect(_layers(tester), 0, reason: '浏览器页式常关不受影响');

      // 恢复：resume 期间双层，停稳后再次单层。
      await tester.pumpWidget(_scene());
      await _advance(tester, 100);
      expect(_layers(tester), 2, reason: 'resume 双层渐入');
      await _advance(tester, 300);
      expect(_layers(tester), 2, reason: '恢复完成未停稳仍双层');
      await _advance(tester, 1000);
      expect(_layers(tester), 1, reason: '再次停稳单层');
      expect(tester.takeException(), isNull);
    });

    testWidgets('失效：tint/日夜/尺寸变化回双层并重新停稳', (tester) async {
      tester.view.physicalSize = const Size(412, 915);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.reset);

      await tester.pumpWidget(_scene());
      await _advance(tester, 1100);
      expect(_layers(tester), 1);

      await tester.pumpWidget(_scene(tint: const Color(0xFF101418)));
      await tester.pump();
      expect(_layers(tester), 2, reason: 'tint 变化失效');
      await _advance(tester, 1100);
      expect(_layers(tester), 1);

      await tester.pumpWidget(
        _scene(tint: const Color(0xFF101418), isDark: true),
      );
      await tester.pump();
      expect(_layers(tester), 2, reason: '日夜切换失效');
      await _advance(tester, 1100);
      expect(_layers(tester), 1);
      // 深色停稳 resident 边缘 alpha 仍为 0.62。
      final boxes = tester
          .widgetList<DecoratedBox>(
            find.descendant(
              of: find.byType(EdgeBlurBand),
              matching: find.byType(DecoratedBox),
            ),
          )
          .toList();
      final resident =
          (boxes.last.decoration as BoxDecoration).gradient! as LinearGradient;
      expect(resident.colors.first.a, closeTo(0.62, 1e-6));
      expect(resident.stops, [0, 0.25, 0.5, 0.75, 1]);

      await tester.pumpWidget(
        _scene(tint: const Color(0xFF101418), isDark: true, height: 180),
      );
      await tester.pump();
      await tester.pump();
      expect(_layers(tester), 2, reason: '尺寸变化失效');
      expect(tester.getSize(find.byType(EdgeBlurBand)).height, 180);
      await _advance(tester, 1100);
      expect(_layers(tester), 1);
      expect(tester.takeException(), isNull);
    });

    testWidgets('视觉几何：带高不变、停稳层全高 sigma28、渐变 stops 不变', (tester) async {
      tester.view.physicalSize = const Size(412, 915);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.reset);

      await tester.pumpWidget(
        Directionality(
          textDirection: TextDirection.ltr,
          child: Stack(
            children: const [
              ColoredBox(color: Color(0xFF1565E8), child: SizedBox.expand()),
              Positioned(
                left: 0,
                right: 0,
                top: 0,
                height: 150,
                child: EdgeBlurBand(fromTop: true, tint: _tint),
              ),
              Positioned(
                left: 0,
                right: 0,
                bottom: 0,
                height: 110,
                child: EdgeBlurBand(fromTop: false, tint: _tint),
              ),
            ],
          ),
        ),
      );
      await tester.pump();
      expect(_layers(tester), 4, reason: '双带双层（现行）');
      await _advance(tester, 1100);
      expect(_layers(tester), 2, reason: '双带各单层（停稳）');
      final bands = find.byType(EdgeBlurBand);
      expect(tester.getSize(bands.at(0)), const Size(412, 150));
      expect(tester.getSize(bands.at(1)), const Size(412, 110));
      for (final f in tester.widgetList<BackdropFilter>(
        find.byType(BackdropFilter),
      )) {
        expect(
          identical(f.filter, EdgeBlurBand.debugFilterForSigma(28)),
          isTrue,
          reason: '停稳 sigma 走预生成缓存',
        );
      }
      for (final box in tester.widgetList<FractionallySizedBox>(
        find.descendant(of: bands, matching: find.byType(FractionallySizedBox)),
      )) {
        expect(box.heightFactor, 1, reason: '停稳层全高，融化范围不变');
      }
    });
  });

  testWidgets('batch115 像素差：停稳单层 vs 双层、内容变化即时反映', (tester) async {
    tester.view.physicalSize = const Size(412, 915);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    const key = ValueKey('scene115');

    await tester.pumpWidget(_scene(boundaryKey: key));
    await tester.pump();
    final full = await _capture(tester, key);
    await _advance(tester, 1100);
    expect(_layers(tester), 1);
    final settled = await _capture(tester, key);

    double mad(Uint8List a, Uint8List b, int y0, int y1) {
      var sum = 0.0;
      var n = 0;
      for (var y = y0; y < y1; y++) {
        for (var x = 0; x < 412; x += 2) {
          final i = (y * 412 + x) * 4;
          for (var c = 0; c < 3; c++) {
            sum += (a[i + c] - b[i + c]).abs();
            n++;
          }
        }
      }
      return sum / n;
    }

    final bandMad = mad(full, settled, 0, 150);
    final edgeMad = mad(full, settled, 0, 12);
    // ignore: avoid_print
    print('batch115 pixel MAD band=$bandMad edge=$edgeMad');
    expect(edgeMad, lessThan(2), reason: '边缘色调恒定，无亮度跳变');
    expect(bandMad, lessThan(4), reason: '棋盘格高频图案下单层近似双层');

    // 无快照残留：底层内容变化后停稳带立即反映新内容，仍单层。
    await tester.pumpWidget(
      _scene(boundaryKey: key, base: const Color(0xFFE53935)),
    );
    await tester.pump();
    expect(_layers(tester), 1, reason: '内容变化不回双层（live backdrop）');
    final changed = await _capture(tester, key);
    expect(mad(settled, changed, 0, 150), greaterThan(8));
    expect(tester.takeException(), isNull);
  });

  testWidgets('batch115 书架截图（停稳单层上下模糊带）', (tester) async {
    tester.view.physicalSize = const Size(412, 915);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);

    final db = AppDatabase(NativeDatabase.memory());
    final repo = LibraryRepository(db);
    addTearDown(db.close);
    final controller = LibraryController(
      repository: repo,
      importService: ImportService(repo),
    );
    addTearDown(controller.dispose);
    for (var i = 0; i < 12; i++) {
      await db
          .into(db.books)
          .insert(
            BooksCompanion.insert(
              id: 'b115-$i',
              title: '茉莉与旧书页第${i + 1}册',
              author: const Value('沈知白'),
              format: 'txt',
              fileName: 'b115-$i.txt',
              totalWords: const Value(123456),
              addedAt: 1000 + i,
            ),
          );
    }
    await controller.reload();

    await tester.pumpWidget(
      ChangeNotifierProvider<LibraryController>.value(
        value: controller,
        child: MaterialApp(
          theme: MoliTheme.light(),
          home: const RepaintBoundary(
            key: ValueKey('shot115'),
            child: LibraryScreen(),
          ),
        ),
      ),
    );
    await _advance(tester, 600);
    // 滚动让封面进入上下模糊带，停稳后拍融化效果（滚动中挂起不变）。
    await tester.drag(find.byType(Scrollable).first, const Offset(0, -260));
    await _advance(tester, 1800);
    expect(
      find.byType(BackdropFilter),
      findsNWidgets(2),
      reason: '书架上下带停稳后各单层',
    );
    expect(tester.takeException(), isNull);

    final boundary = tester.renderObject<RenderRepaintBoundary>(
      find.byKey(const ValueKey('shot115')),
    );
    await tester.runAsync(() async {
      final image = await boundary.toImage(pixelRatio: 1);
      final bytes = await image.toByteData(format: ui.ImageByteFormat.png);
      final file = File(
        '/home/hatch/workspace/your_files/screenshots/'
        'batch115-edge-blur-snapshot.png',
      );
      await file.parent.create(recursive: true);
      await file.writeAsBytes(bytes!.buffer.asUint8List());
    });
  });
}
