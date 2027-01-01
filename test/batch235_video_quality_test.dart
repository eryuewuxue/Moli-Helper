// Batch235: 视频四项——横滑秒数跟随距离、后台返回
// TextureView 保留纹理不断播不黑屏、画质菜单显具体
// 档位+抽屉当前勾、画质后台 prepare 无缝切换失败保留。
import 'dart:io';
import 'dart:ui' as ui;

import 'package:drift/native.dart';
import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:moli_reader/core/app_theme.dart';
import 'package:moli_reader/data/database.dart';
import 'package:moli_reader/data/library_repository.dart';
import 'package:moli_reader/features/extensions/extension_models.dart';
import 'package:moli_reader/features/reader/video_player_screen.dart';

const _outDir = '/home/hatch/workspace/your_files/screenshots';

/// 加载真实字体再截图，避免测试方块字（同 batch179）。
Future<void> _loadFonts() async {
  Future<void> load(String family, List<String> paths) async {
    final loader = FontLoader(family);
    var any = false;
    for (final path in paths) {
      final file = File(path);
      if (!file.existsSync()) continue;
      loader.addFont(
        Future.value(ByteData.view(file.readAsBytesSync().buffer)),
      );
      any = true;
    }
    if (any) await loader.load();
  }

  String? roboto;
  var dir = File(Platform.resolvedExecutable).parent;
  for (var i = 0; i < 8; i++) {
    final candidate =
        '${dir.path}/bin/cache/artifacts/material_fonts/Roboto-Regular.ttf';
    if (File(candidate).existsSync()) {
      roboto = candidate;
      break;
    }
    if (dir.parent.path == dir.path) break;
    dir = dir.parent;
  }
  const serif = 'assets/fonts/NotoSerifSC-VF.ttf';
  // 系统 Noto Sans CJK 作无衬线回退（拉丁+中文都正常），
  // 没有时回退仓库衬线；Roboto 后加衬线补中文。
  // 无衬线回退链逐字回退：第一族给拉丁（Roboto），
  // 中文落到下一族衬线；不注册则测试字体把字形画成方块。
  await load('Roboto', [?roboto, serif]);
  await load('Noto Sans CJK SC', [
    '/usr/share/fonts/truetype/dejavu/DejaVuSans.ttf',
    ?roboto,
  ]);
  await load('PingFang SC', [serif]);
  await load('Noto Serif SC', [serif]);
  if (roboto != null) {
    await load('MaterialIcons', [
      roboto.replaceAll('Roboto-Regular.ttf', 'MaterialIcons-Regular.otf'),
    ]);
  }
}

const _ktPath =
    'android/app/src/main/kotlin/com/moli/reader/moli_reader/'
    'VideoPlayerView.kt';

void main() {
  test('横滑秒数跟随距离：死区不误触、拖多跳多、方向正确', () {
    int seek(double dx, {int durationSec = 372}) => videoHorizontalSeekSeconds(
      dragDx: dx,
      screenWidth: 412,
      duration: Duration(seconds: durationSec),
    );
    expect(seek(0), 0);
    expect(seek(20), 0); // 小滑动不误触
    expect(seek(-31), 0);
    expect(seek(80), greaterThan(0));
    expect(seek(160), greaterThan(seek(80)));
    expect(seek(320), greaterThan(seek(160)));
    expect(seek(-160), -seek(160));
    // 不再固定 15 秒：不同距离秒数不同。
    expect(seek(100), isNot(15));
    expect(seek(260), isNot(seek(100)));
    // 长片整屏封顶 180 秒、短片按比例不跳过头。
    expect(seek(412, durationSec: 7200), 180);
    expect(seek(412, durationSec: 60), 30);
    expect(seek(412, durationSec: 0), 120);
  });

  test('画质显示名归一：名字/地址/实际尺寸，不显「画质」', () {
    expect(
      videoQualityDisplayLabel(label: '720P', url: 'https://x/a.mp4'),
      '720p',
    );
    expect(
      videoQualityDisplayLabel(label: '1280x720', url: 'https://x/a.mp4'),
      '720p',
    );
    expect(
      videoQualityDisplayLabel(
        label: '画质',
        url: 'https://x/ep1-1080p.mp4?sign=1',
      ),
      '1080p',
    );
    expect(
      videoQualityDisplayLabel(
        label: '',
        url: 'https://x/play?height=480&sign=1',
      ),
      '480p',
    );
    // 竖屏实际尺寸 720×1280 即 720p。
    expect(
      videoQualityDisplayLabel(
        label: '默认',
        url: 'https://x/a.mp4',
        actualWidth: 720,
        actualHeight: 1280,
      ),
      '720p',
    );
    // 名字本身具体原样保留；全认不出用回退，绝不「画质」。
    expect(videoQualityDisplayLabel(label: '高清', url: 'https://x/a.mp4'), '高清');
    expect(
      videoQualityDisplayLabel(
        label: '画质',
        url: 'https://x/a.mp4',
        fallback: '档位2',
      ),
      '档位2',
    );
  });

  test('当前画质判定：地址优先、实际尺寸兜底、未知不冒认', () {
    const qualities = [
      (label: '画质', url: 'https://x/ep1-360p.mp4'),
      (label: '画质', url: 'https://x/ep1-720p.mp4'),
      (label: '画质', url: 'https://x/ep1-1080p.mp4'),
    ];
    expect(
      videoCurrentQualityIndex(
        qualities: qualities,
        activeUrl: 'https://x/ep1-720p.mp4',
      ),
      1,
    );
    expect(
      videoCurrentQualityIndex(
        qualities: qualities,
        contentUrl: 'https://x/ep1-1080p.mp4',
      ),
      2,
    );
    expect(
      videoCurrentQualityIndex(
        qualities: qualities,
        activeUrl: 'https://x/other.mp4',
        actualWidth: 640,
        actualHeight: 360,
      ),
      0,
    );
    expect(
      videoCurrentQualityIndex(
        qualities: qualities,
        activeUrl: 'https://x/other.mp4',
      ),
      -1,
    );
  });

  test('源码断言：TextureView 保留纹理、standby 无缝切换', () {
    final kt = File(_ktPath).readAsStringSync();
    expect(kt, contains('TextureView(context)'));
    expect(kt, isNot(contains('SurfaceView(context)')));
    // 销毁回调保留纹理（返回 false），回前台装回同一纹理，
    // 同一 Surface 不重挂、不暂停不 seek 不重载。
    expect(kt, contains('return st !== surfaceTexture'));
    expect(kt, contains('textureView.setSurfaceTexture(keep)'));
    expect(kt, contains('if (playerSurface === target'));
    expect(kt, contains('retainedTexture = surfaceTexture'));
    // 画质 standby 后台 prepare，成功才换、失败保留旧的。
    expect(kt, contains('standbyPlayer'));
    expect(kt, contains('finishStandbySwap'));
    expect(kt, contains('failStandby'));
    expect(kt, contains('20_000')); // 超时可取消
    expect(kt, contains('"cancelQualitySwitch"'));
    final switchBody = kt.substring(
      kt.indexOf('private fun switchQuality'),
      kt.indexOf('// ExternalControl'),
    );
    // 切换准备期间绝不暂停/释放旧播放器。
    expect(switchBody, isNot(contains('player?.pause')));
    expect(switchBody, isNot(contains('releasePlayer()')));
    expect(switchBody, contains('mp.prepareAsync()'));

    final dart = File('lib/features/reader/video_player_screen.dart')
        .readAsStringSync();
    // 横滑不再固定 15 秒；拖动显示、松手 seek。
    expect(dart, isNot(contains('_seekBy(v > 0 ? 15 : -15)')));
    expect(dart, contains('videoHorizontalSeekSeconds'));
    expect(dart, contains('onHorizontalDragUpdate'));
    // 画质切换不重取整章，失败提示保留当前。
    final switchDart = dart.substring(
      dart.indexOf('Future<void> _switchQuality'),
      dart.indexOf('Widget _centerButton'),
    );
    expect(switchDart, contains("'switchQuality'"));
    expect(switchDart, isNot(contains('_loadChapter')));
    expect(switchDart, contains('已保留当前画质'));
    expect(switchDart, contains('cancelQualitySwitch'));
    // 菜单标签具体档位、抽屉当前勾+当前提示、统一光圈。
    expect(dart, contains('label: _qualityButtonLabel'));
    expect(dart, contains("Text('当前')"));
    expect(dart, contains('Icons.check_rounded'));
    expect(dart, isNot(contains('CircularProgressIndicator')));
    expect(dart, contains('MoliSpinner(size: 16, strokeWidth: 2)'));
    // 上下滑切集黑底无绿色：邻集海报/debug 占位无青绿渐变。
    expect(dart, isNot(contains('0xFF0F766E')));
    expect(dart, contains('无封面黑底（batch235）'));
  });

  testWidgets('菜单显 720p、抽屉当前勾、横滑显示秒数（截图）', (tester) async {
    tester.view.physicalSize = const Size(412 * 2, 915 * 2);
    tester.view.devicePixelRatio = 2;
    addTearDown(tester.view.reset);
    tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(
      SystemChannels.platform,
      (call) async => null,
    );
    addTearDown(
      () => tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(
        SystemChannels.platform,
        null,
      ),
    );
    final db = AppDatabase(NativeDatabase.memory());
    final repo = LibraryRepository(db);
    addTearDown(db.close);
    const book = Book(
      id: 'video235',
      title: '测试短剧',
      author: '',
      format: 'extension',
      fileName: 'video235',
      totalWords: 0,
      addedAt: 0,
      sourcePath: '',
      sourceBytes: 0,
    );
    await tester.runAsync(_loadFonts);
    await tester.pumpWidget(
      RepaintBoundary(
        key: const ValueKey('shot235'),
        child: MaterialApp(
          debugShowCheckedModeBanner: false,
          theme: MoliTheme.light(),
          home: VideoPlayerScreen(
            book: book,
            repository: repo,
            debugContent: parseVideoContent({
              'url': 'https://cdn.x.com/ep1-720p.mp4',
              'width': 1280,
              'height': 720,
              'duration': 372,
              'qualities': [
                {'label': '画质', 'url': 'https://cdn.x.com/ep1-360p.mp4'},
                {'label': '画质', 'url': 'https://cdn.x.com/ep1-720p.mp4'},
                {'label': '画质', 'url': 'https://cdn.x.com/ep1-1080p.mp4'},
              ],
            }),
            debugMetas: const [
              ChapterMeta(index: 0, title: '第1集', wordCount: 0, locator: 'ep1'),
              ChapterMeta(index: 1, title: '第2集', wordCount: 0, locator: 'ep2'),
            ],
          ),
        ),
      ),
    );
    for (var i = 0; i < 8; i++) {
      await tester.runAsync(
        () => Future<void>.delayed(const Duration(milliseconds: 60)),
      );
      await tester.pump(const Duration(milliseconds: 60));
    }
    // 菜单画质按钮显示具体档位，不显示「画质」。
    expect(find.byKey(const ValueKey('video-quality-button')), findsOneWidget);
    expect(find.text('720p'), findsOneWidget);
    expect(find.text('画质'), findsNothing);

    Future<ui.Image> capture() async {
      final boundary = tester.renderObject<RenderRepaintBoundary>(
        find.byKey(const ValueKey('shot235')),
      );
      late ui.Image image;
      await tester.runAsync(() async {
        image = await boundary.toImage(pixelRatio: 1);
      });
      return image;
    }

    final menuShot = await capture();

    // 横滑拖动中显示跟随距离的秒数（松手才 seek）；
    // 小滑动不显示不误触。
    final gesture = await tester.startGesture(const Offset(206, 350));
    await gesture.moveBy(const Offset(20, 0));
    await tester.pump();
    expect(find.textContaining('秒 ·'), findsNothing);
    await gesture.moveBy(const Offset(186, 0));
    await tester.pump();
    expect(find.textContaining('秒 ·'), findsOneWidget);
    await gesture.up();
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 900));

    // 打开画质抽屉：三档具体名，当前 720p 带勾+「当前」。
    await tester.tap(find.byKey(const ValueKey('video-quality-button')));
    for (var i = 0; i < 6; i++) {
      await tester.pump(const Duration(milliseconds: 80));
    }
    expect(find.text('360p'), findsOneWidget);
    expect(find.text('1080p'), findsOneWidget);
    expect(find.text('当前'), findsOneWidget);
    expect(find.byIcon(Icons.check_rounded), findsOneWidget);
    final drawerShot = await capture();

    // 菜单与抽屉左右拼一张图交付核对。
    await tester.runAsync(() async {
      final recorder = ui.PictureRecorder();
      final canvas = Canvas(recorder);
      canvas.drawImage(menuShot, Offset.zero, Paint());
      canvas.drawImage(
        drawerShot,
        Offset(menuShot.width.toDouble(), 0),
        Paint(),
      );
      final image = await recorder.endRecording().toImage(
        menuShot.width + drawerShot.width,
        menuShot.height,
      );
      final data = await image.toByteData(format: ui.ImageByteFormat.png);
      final png = data!.buffer.asUint8List();
      await Directory(_outDir).create(recursive: true);
      await File('$_outDir/batch235-video-quality.png').writeAsBytes(png);
      expect(png.length, greaterThan(1000));
    });
    await tester.pumpWidget(const SizedBox.shrink());
  });
}
