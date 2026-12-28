// Chat EPUB left avatar clipped in half (device screenshot): the
// .others container inset was lost, so the avatar's -3em hang pushed
// its left half off-screen. Screenshot simulates the fixed geometry:
// page margin 20 + accumulated container inset, avatar fully visible.
import 'dart:convert';
import 'dart:io';
import 'dart:ui' as ui;

import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:moli_reader/core/reader_settings.dart';
import 'package:moli_reader/features/reader/pagination.dart';

import 'epub_layout_1021_test.dart' as base;

const _png1x1 =
    'iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAQAAAC1HAwCAAAAC0lEQVR42mP8Xw8AAwMCAO+ip1sAAAAASUVORK5CYII=';
const _outDir = '/home/hatch/workspace/your_files/screenshots';

void main() {
  testWidgets('chat left avatar fully visible', (tester) async {
    tester.view.physicalSize = const Size(412, 915);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    final blocks = base.blocksOf(
      '<div class="others"><p class="name"><img class="photo" alt="meng" '
      'src="avatar.png"/><span class="gly">管理员</span>八级大狂风</p>'
      '<div class="news"><p>+1，不过关于你说的设定，我还是有点疑问。</p></div></div>'
      '<div class="others"><p class="name"><img class="photo" alt="meng" '
      'src="avatar.png"/><span class="qz">群主</span>白驹过隙</p>'
      '<div class="news"><p>卧槽，你是魔鬼吗？？？</p></div></div>',
      css:
          'p{margin:0} div.others{margin:1em} '
          'p.name{font-size:.65em;text-shadow:0 2px 2px #fff} '
          '.gly{background:#cfe8f7;color:#2b7bbb;padding:.1em .3em} '
          '.qz{background:#f7e3cf;color:#b56a2b;padding:.1em .3em} '
          '.news{background:#f2f2f2;padding:.5em;margin-left:1em;'
          'border-radius:.5em;float:left} '
          'img.photo{margin-right:.5em;margin-left:-3em;width:12%;'
          'vertical-align:middle;clear:both}',
      extraFiles: {'avatar.png': base64Decode(_png1x1)},
    );
    final styles = ReaderStyles(
      settings: const ReaderSettings(fontSize: 19, lineHeight: 1.5),
      palette: readingPalettes.first,
    );
    Widget nameLine(int index) {
      final block = blocks[index];
      final built = styles.buildSpan(
        block,
        0,
        block.text.length,
        inlineImageBuilder: (data, style, size) => Container(
          width: size.width,
          height: size.height,
          decoration: const BoxDecoration(
            color: Color(0xFF334155),
            shape: BoxShape.circle,
          ),
          child: const Icon(Icons.person, color: Colors.white, size: 22),
        ),
      );
      return Padding(
        // Page left margin 20 + the block's accumulated inset.
        padding: EdgeInsets.only(left: 20 + styles.marginLeft(block)),
        child: RichText(text: built.span, textScaler: TextScaler.noScaling),
      );
    }

    Widget bubble(int index) {
      final block = blocks[index];
      return Padding(
        padding: EdgeInsets.only(
          left: 20 + styles.marginLeft(block),
          right: 90,
          top: 4,
          bottom: 28,
        ),
        child: Container(
          padding: const EdgeInsets.all(12),
          decoration: BoxDecoration(
            color: const Color(0xFFF2F2F2),
            borderRadius: BorderRadius.circular(10),
          ),
          child: Text(
            block.text,
            style: const TextStyle(fontSize: 17, height: 1.5),
          ),
        ),
      );
    }

    await tester.pumpWidget(
      MaterialApp(
        home: RepaintBoundary(
          key: const ValueKey('shot'),
          child: Scaffold(
            backgroundColor: const Color(0xFFFFFBF2),
            body: Padding(
              padding: const EdgeInsets.only(top: 90),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [nameLine(0), bubble(1), nameLine(2), bubble(3)],
              ),
            ),
          ),
        ),
      ),
    );
    await tester.pump();
    // Avatar painted left edge: page margin + inset + hang >= 0.
    final name = blocks[0];
    expect(name.marginLeftEm, 1.0);
    expect(blocks[1].marginLeftEm, 2.0);

    final boundary = tester.renderObject<RenderRepaintBoundary>(
      find.byKey(const ValueKey('shot')),
    );
    await tester.runAsync(() async {
      final image = await boundary.toImage(pixelRatio: 2);
      final bytes = await image.toByteData(format: ui.ImageByteFormat.png);
      await Directory(_outDir).create(recursive: true);
      await File('$_outDir/epub-chat-avatar.png')
          .writeAsBytes(bytes!.buffer.asUint8List());
    });
  });
}
