import 'dart:convert';
import 'dart:io';
import 'dart:ui' as ui;

import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:moli_reader/core/app_theme.dart';
import 'package:moli_reader/features/extensions/extension_cover_image.dart';
import 'package:moli_reader/features/extensions/extension_detail_cards.dart';
import 'package:moli_reader/features/extensions/extension_models.dart';

Map<String, dynamic> _detailJson() => {
  'id': 'book-1',
  'title': '茉莉夜话',
  'author': '青禾',
  'intro': '简介',
  'sections': [
    {
      'title': '同类推荐',
      'items': [
        {'id': 'book-2', 'title': '另一本'},
      ],
    },
  ],
  'cards': [
    {
      'id': 'reviews',
      'type': 'reviews',
      'title': '书评',
      'count': 12800,
      'rating': 9.2,
      'actionLabel': '全部书评',
      'buttonId': 'all-reviews',
      'rateButtonId': 'rate-book',
      'items': [
        {
          'avatar': 'https://example.com/a.png',
          'author': '晚风',
          'rating': 5,
          'likes': 342,
          'text': '人物写得太好了，后半段一口气读完，伏笔回收得很干净。',
          'time': '2小时前',
          'buttonId': 'review-1',
        },
        {
          'author': '小满',
          'rating': 4.5,
          'likes': '1.2万',
          'text': '节奏稳，世界观慢慢展开，不催更也值得等。',
        },
        {'author': '阿澈', 'rating': 8, 'likes': 56, 'text': '文笔细腻。'},
      ],
    },
    {
      'id': 'score',
      'type': 'rating',
      'title': '评分',
      'rating': 9.2,
      'count': '3.4万',
      'text': '高于 92% 同类作品',
    },
    {
      'id': 'notice',
      'type': 'text',
      'title': '作者的话',
      'subtitle': '更新说明',
      'text': '下周起每日两更，感谢追读。',
      'actionLabel': '去留言',
      'openUrl': 'https://example.com/notice',
    },
    {
      'id': 'poster',
      'type': 'image',
      'title': '设定图',
      'image': 'https://example.com/poster.png',
      'text': '主角设定图',
      'openUrl': 'https://example.com/poster',
    },
    {
      'id': 'data',
      'type': 'stats',
      'title': '作品数据',
      'stats': {'阅读': '128万', '收藏': 34000, '推荐': '9.6万'},
    },
    {
      'id': 'custom',
      'type': 'components',
      'title': '自定义区',
      'components': [
        {'type': 'heading', 'text': '追更进度', 'align': 'left'},
        {
          'type': 'progress',
          'label': '本月更新',
          'progress': 72,
          'subtitle': '已更 18 / 25 章',
        },
        {
          'type': 'chips',
          'chips': ['都市', '热血', '完结保障'],
        },
        {'type': 'stars', 'rating': 8.6, 'subtitle': '读者评分'},
        {'type': 'divider'},
        {
          'type': 'row',
          'children': [
            {'type': 'text', 'text': '左边文字', 'flex': 2},
            {'type': 'button', 'label': '催更', 'buttonId': 'urge'},
          ],
        },
        {'type': 'text', 'text': '组件树高度自定义，扩展自己排。'},
      ],
    },
  ],
};

Widget _wrap(Widget child) => MaterialApp(
  theme: MoliTheme.light(),
  builder: (context, navigator) =>
      RepaintBoundary(key: const ValueKey('shot'), child: navigator),
  home: Scaffold(
    backgroundColor: MoliSemanticColors.light.paper,
    body: SingleChildScrollView(
      padding: const EdgeInsets.fromLTRB(16, 24, 16, 32),
      child: child,
    ),
  ),
);

void main() {
  // 卡片图/头像走 ExtensionCoverImage：注入 1x1 PNG，不发真实请求。
  final png1x1 = base64Decode(
    'iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAQAAAC1HAwCAAAAC0lEQVR42mP8Xw8AAwMCAO+ip1sAAAAASUVORK5CYII=',
  );
  setUp(() {
    ExtensionCoverImage.debugClearCache();
    ExtensionCoverImage.debugFetcher = (_) async => png1x1;
  });
  tearDown(() {
    ExtensionCoverImage.debugFetcher = null;
    ExtensionCoverImage.debugClearCache();
  });

  group('batch249 详情卡片解析', () {
    test('cards 全类型解析 + sections 不变', () {
      final item = ExtensionItem.tryFromJson(_detailJson())!;
      expect(item.cards.length, 6);
      expect(item.cards.map((c) => c.type), [
        'reviews',
        'rating',
        'text',
        'image',
        'stats',
        'components',
      ]);
      final reviews = item.cards.first;
      expect(reviews.countLabel, '1.3万');
      expect(reviews.items.length, 3);
      expect(reviews.items[1].likesLabel, '1.2万');
      expect(cardStarsOf(9.2), 4.6);
      expect(cardStarsOf(4.5), 4.5);
      expect(item.cards[4].items.length, 3);
      expect(item.cards[5].components.length, 7);
      expect(item.cards[5].components[5].children.length, 2);
      // 旧 sections 原样。
      expect(item.sections.single.title, '同类推荐');
      expect(item.sections.single.items.single.title, '另一本');
    });

    test('容错：坏卡/坏字段只丢自己，不拖垮详情', () {
      final item = ExtensionItem.tryFromJson({
        'id': 'b',
        'title': 't',
        'sections': 'not-a-list',
        'cards': [
          'junk',
          42,
          {'type': 'reviews'}, // 空壳丢弃
          {
            'type': 'text',
            'title': 123,
            'text': '正文还在',
            'count': {'bad': true},
            'items': 'nope',
            'components': [
              {'type': 'text', 'text': '组件还在'},
              '字符串组件',
              {'type': 'unknown-thing'},
            ],
          },
          {
            'title': '无 type 有组件',
            'components': [
              {'type': 'button', 'label': '点我', 'openUrl': 'https://e.com'},
            ],
          },
        ],
      })!;
      expect(item.sections, isEmpty);
      expect(item.cards.length, 2);
      expect(item.cards.first.title, '123');
      expect(item.cards.first.text, '正文还在');
      expect(item.cards.first.components.length, 3);
      expect(item.cards.last.type, 'components');
    });

    test('toJson/merge/decode 保留 cards，未知字段回传', () {
      final item = ExtensionItem.tryFromJson({
        ..._detailJson(),
        'cards': [
          {
            'id': 'x',
            'type': 'text',
            'text': 'hi',
            'myOwnField': {'keep': true},
          },
        ],
      })!;
      final round = ExtensionItem.decode(item.encode());
      expect(round.cards.single.id, 'x');
      expect(round.cards.single.extra['myOwnField'], {'keep': true});
      expect(jsonDecode(item.encode())['cards'], isList);

      final base = ExtensionItem.tryFromJson(_detailJson())!;
      final detailNoCards = ExtensionItem.tryFromJson({
        'id': 'book-1',
        'title': '茉莉夜话',
        'intro': '新简介',
      })!;
      expect(base.merge(detailNoCards).cards.length, 6);
      expect(detailNoCards.merge(base).cards.length, 6);
      expect(
        base
            .withSource(const ExtensionSubSource(id: 's1', name: '子源'))
            .cards
            .length,
        6,
      );
    });
  });

  group('batch249 详情卡片渲染与动作', () {
    testWidgets('reviews/rating/text/image/stats/components 同渲染', (
      tester,
    ) async {
      tester.view.physicalSize = const Size(412, 915);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.reset);
      final item = ExtensionItem.tryFromJson(_detailJson())!;
      final actions = <ExtensionDetailCardAction>[];
      await tester.pumpWidget(
        _wrap(
          ExtensionDetailCards(
            cards: item.cards,
            onAction: (a) async => actions.add(a),
          ),
        ),
      );
      await tester.pump();

      // 书评卡：标题+总数+全部书评+轻点评分+横滑评论卡。
      expect(find.textContaining('书评'), findsWidgets);
      expect(find.text('全部书评'), findsOneWidget);
      expect(find.text('轻点评分'), findsOneWidget);
      expect(find.text('晚风'), findsOneWidget);
      expect(find.text('342'), findsOneWidget);
      expect(
        find.byKey(const ValueKey('detail-card-review-0')),
        findsOneWidget,
      );
      // rating / text / stats / components。
      expect(find.text('9.2'), findsWidgets);
      expect(find.text('作者的话'), findsOneWidget);
      expect(find.text('128万'), findsOneWidget);
      expect(find.text('追更进度'), findsOneWidget);
      expect(find.text('都市'), findsOneWidget);
      expect(find.text('催更'), findsOneWidget);

      // 全部书评 → buttonId 动作。
      await tester.tap(find.text('全部书评'));
      await tester.pump();
      expect(actions.last.buttonId, 'all-reviews');
      expect(actions.last.cardId, 'reviews');

      // 轻点评分第 4 星 → rateButtonId + rating。
      await tester.tap(find.byKey(const ValueKey('detail-card-rate-4')));
      await tester.pump();
      expect(actions.last.buttonId, 'rate-book');
      expect(actions.last.rating, 4);

      // 评论条目 → 条目 buttonId。
      await tester.tap(find.byKey(const ValueKey('detail-card-review-0')));
      await tester.pump();
      expect(actions.last.buttonId, 'review-1');
      expect(actions.last.itemIndex, 0);

      // text 卡 openUrl 动作。
      await tester.ensureVisible(find.text('去留言'));
      await tester.pump();
      await tester.tap(find.text('去留言'));
      await tester.pump();
      expect(actions.last.openUrl, 'https://example.com/notice');

      // 组件按钮 → buttonId。
      await tester.ensureVisible(find.text('催更'));
      await tester.pump();
      await tester.tap(find.text('催更'));
      await tester.pump();
      expect(actions.last.buttonId, 'urge');
      expect(actions.last.cardId, 'custom');
    });

    testWidgets('卡片自定义底色/标题色/圆角', (tester) async {
      final cards = ExtensionDetailCard.parseList([
        {
          'id': 'styled',
          'type': 'text',
          'title': '改编作品',
          'text': '影视改编筹备中',
          'background': '#FFF3E0',
          'color': '#E65100',
          'radius': 8,
        },
      ]);
      expect(cards.single.background, '#FFF3E0');
      expect(cards.single.toJson()['radius'], 8.0);
      await tester.pumpWidget(
        _wrap(ExtensionDetailCards(cards: cards, onAction: (_) async {})),
      );
      await tester.pump();
      final box = tester.widget<Container>(
        find.descendant(
          of: find.byKey(const ValueKey('detail-card-styled')),
          matching: find.byType(Container),
        ).first,
      );
      final deco = box.decoration! as BoxDecoration;
      expect(deco.color, const Color(0xFFFFF3E0));
      expect(deco.borderRadius, BorderRadius.circular(8));
    });

    testWidgets('无 cards 不占位', (tester) async {
      await tester.pumpWidget(
        _wrap(ExtensionDetailCards(cards: const [], onAction: (_) async {})),
      );
      expect(find.byType(Container), findsNothing);
    });

    testWidgets('截图 batch249-detail-cards（MOLI_SCREENSHOT=1 时写文件）', (
      tester,
    ) async {
      tester.view.physicalSize = const Size(412, 915);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.reset);
      final item = ExtensionItem.tryFromJson(_detailJson())!;
      await tester.pumpWidget(
        _wrap(
          Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              Text(
                '茉莉夜话',
                textAlign: TextAlign.center,
                style: MoliType.serif(
                  fontSize: 24,
                  fontWeight: FontWeight.w700,
                ),
              ),
              const SizedBox(height: 4),
              const Text(
                '青禾 · 来源：演示扩展',
                textAlign: TextAlign.center,
                style: TextStyle(fontSize: 13, color: Colors.grey),
              ),
              ExtensionDetailCards(
                cards: item.cards.take(4).toList(),
                onAction: (_) async {},
              ),
            ],
          ),
        ),
      );
      await tester.pump(const Duration(milliseconds: 300));
      expect(find.text('全部书评'), findsOneWidget);
      if (Platform.environment['MOLI_SCREENSHOT'] == '1') {
        final boundary = tester.renderObject<RenderRepaintBoundary>(
          find.byKey(const ValueKey('shot')),
        );
        await tester.runAsync(() async {
          final image = await boundary.toImage(pixelRatio: 2);
          final bytes = await image.toByteData(format: ui.ImageByteFormat.png);
          const dir = '/home/hatch/workspace/your_files/screenshots';
          await Directory(dir).create(recursive: true);
          await File('$dir/batch249-detail-cards.png')
              .writeAsBytes(bytes!.buffer.asUint8List());
        });
      }
    });
  });
}
