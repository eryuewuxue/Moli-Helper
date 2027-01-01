// batch112：段评气泡打开方式尊重扩展。普通 url 只是数据，
// 不默认跳浏览器；只有扩展显式 openUrl/open browser 才进浏览器，
// 评论/提示/复制/不打开/自定义事件均由扩展决定。
import 'package:drift/native.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:moli_reader/data/database.dart';
import 'package:moli_reader/data/library_repository.dart';
import 'package:moli_reader/features/extensions/extension_models.dart';
import 'package:moli_reader/features/extensions/extension_store.dart';
import 'package:moli_reader/features/extensions/paragraph_comments.dart';

void main() {
  test('引用解析：url 不升级浏览器，显式声明才 browser', () {
    final refs = parseParagraphCommentRefs([
      {'index': 0, 'count': 10, 'url': 'https://x.test/review?para=0'},
      {'index': 1, 'count': 10, 'openUrl': 'https://x.test/page'},
      {
        'index': 2,
        'count': 10,
        'url': 'https://x.test/data',
        'open': {'mode': 'browser', 'url': 'https://x.test/open'},
      },
      {'index': 3, 'count': 10, 'open': 'none'},
      {
        'index': 4,
        'count': 1,
        'comments': [
          {'author': '甲', 'text': '内联评论'},
        ],
      },
    ]);
    expect(refs[0].openMode, ParagraphCommentOpenMode.unspecified);
    expect(refs[0].openUrl, isNull);
    expect(paragraphCommentDeclaredResult(refs[0]), isNull);
    expect(refs[1].openMode, ParagraphCommentOpenMode.browser);
    expect(
      paragraphCommentDeclaredResult(refs[1])?.openUrl,
      'https://x.test/page',
    );
    expect(refs[2].url, 'https://x.test/data');
    expect(refs[2].openUrl, 'https://x.test/open');
    expect(refs[3].openMode, ParagraphCommentOpenMode.none);
    expect(paragraphCommentDeclaredResult(refs[3])?.handled, isTrue);

    final round = paragraphCommentRefFromHref(paragraphCommentHref(refs[4]));
    expect(round?.comments.single.text, '内联评论');
    final browserRound = paragraphCommentRefFromHref(
      paragraphCommentHref(refs[2]),
    );
    expect(browserRound?.openMode, ParagraphCommentOpenMode.browser);
    expect(browserRound?.openUrl, 'https://x.test/open');
  });

  test('点击返回值：普通 url/网址字符串不跳浏览器', () {
    expect(
      parseParagraphCommentResult({'url': 'https://x.test/review'}),
      isNull,
    );
    final message = parseParagraphCommentResult('https://x.test/review');
    expect(message?.message, 'https://x.test/review');
    expect(message?.openUrl, isNull);
    expect(
      parseParagraphCommentResult({'openUrl': 'https://x.test/page'})?.openUrl,
      'https://x.test/page',
    );
    expect(
      parseParagraphCommentResult({
        'open': {'mode': 'browser', 'url': '/review'},
      })?.openUrl,
      '/review',
    );
    expect(
      parseParagraphCommentResult([
        {'author': '乙', 'text': '原生评论'},
      ])?.comments.single.text,
      '原生评论',
    );
    expect(
      parseParagraphCommentResult({'preventDefault': true})?.handled,
      isTrue,
    );
    final copy = parseParagraphCommentResult({
      'copyText': '口令',
      'message': '已复制口令',
    });
    expect(copy?.copyText, '口令');
    expect(copy?.message, '已复制口令');
  });

  testWidgets('真跑扩展：事件/函数/声明决定打开，无声明不默认浏览器', (tester) async {
    final db = AppDatabase(NativeDatabase.memory());
    addTearDown(db.close);
    final store = ExtensionStore(LibraryRepository(db));
    await tester.runAsync(() async {
      final ext = await store.importScript('''
var config = { id: "com.demo.paraopen", name: "段评打开示例", version: "1",
  type: "book", homepage: "https://x.test" };
moli.event.on("paragraphComment.tap", function (ctx) {
  if (ctx.paragraph.index === 2) return { message: "扩展事件接管" };
  return null;
});
async function search(k) { return [{ id: "1", title: "书", author: "甲" }]; }
async function getChapters(i) { return [{ id: "c1", title: "第1章" }]; }
async function getContent(c, i) { return "正文。"; }
async function getParagraphComments(c, i, p) {
  if (p.index === 0) return [{ author: "读者", text: "函数返回原生评论" }];
  if (p.index === 1) return { url: "https://x.test/review?para=1" };
  return null;
}
''');
      const item = ExtensionItem(id: '1', title: '书', author: '甲');
      final chapters = await store.getChapters(ext, item);
      final bookId = await store.addToShelf(ext, item, chapters);

      final native = await store.fetchParagraphComments(
        bookId,
        'c1',
        const ParagraphCommentRef(
          index: 0,
          count: 10,
          url: 'https://x.test/review?para=0',
        ),
      );
      expect(native.comments.single.text, '函数返回原生评论');
      expect(native.openUrl, isNull);

      await expectLater(
        store.fetchParagraphComments(
          bookId,
          'c1',
          const ParagraphCommentRef(
            index: 1,
            count: 10,
            url: 'https://x.test/review?para=1',
          ),
        ),
        throwsA(
          isA<ExtensionException>().having(
            (e) => e.message,
            'message',
            contains('不会默认跳浏览器'),
          ),
        ),
      );

      final event = await store.fetchParagraphComments(
        bookId,
        'c1',
        const ParagraphCommentRef(index: 2, count: 10),
      );
      expect(event.message, '扩展事件接管');
      expect(event.openUrl, isNull);

      final browser = await store.fetchParagraphComments(
        bookId,
        'c1',
        const ParagraphCommentRef(
          index: 3,
          count: 10,
          url: 'https://x.test/data',
          openMode: ParagraphCommentOpenMode.browser,
          openUrl: '/review?para=3',
        ),
      );
      expect(browser.openUrl, '/review?para=3');
      expect(browser.baseUrl, 'https://x.test');

      // batch179：drawer 声明全链保全标记，进抽屉不进浏览器。
      final drawer = await store.fetchParagraphComments(
        bookId,
        'c1',
        const ParagraphCommentRef(
          index: 5,
          count: 18000,
          url: 'https://x.test/get_para_review?a=1',
          openMode: ParagraphCommentOpenMode.drawer,
          openUrl: 'https://x.test/get_para_review?a=1',
          cookies: 'qttoken=x',
        ),
      );
      expect(drawer.openInDrawer, isTrue);
      expect(drawer.openUrl, 'https://x.test/get_para_review?a=1');
      expect(drawer.cookies, contains('qttoken=x'));
      expect(drawer.baseUrl, 'https://x.test');

      final inline = await store.fetchParagraphComments(
        bookId,
        'c1',
        const ParagraphCommentRef(
          index: 4,
          count: 1,
          comments: [ParagraphComment(author: '甲', text: '内联兜底')],
        ),
      );
      expect(inline.comments.single.text, '内联兜底');
    });
  });
}
