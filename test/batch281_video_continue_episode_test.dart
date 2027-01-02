// batch281：视频继续播放集数——进度 locator 定位防目录
// 插入片花/卷后下标漂移进错集。
import 'package:flutter_test/flutter_test.dart';
import 'package:moli_reader/data/library_repository.dart';
import 'package:moli_reader/features/reader/video_player_screen.dart';

ChapterMeta _meta(int i, String title, String locator, {bool volume = false}) =>
    ChapterMeta(
      index: i,
      title: title,
      wordCount: 0,
      locator: locator,
      kind: volume ? 'volume' : 'chapter',
    );

void main() {
  test('目录前面插入片花后按 locator 进正确集', () {
    // 旧目录 [第1集,第2集,第3集] 进度下标1=第2集；
    // 新目录前面插入片花，下标1变成第1集，locator 找回第2集。
    final metas = [
      _meta(0, '片花', 'preview'),
      _meta(1, '第1集', 'ep1'),
      _meta(2, '第2集', 'ep2'),
      _meta(3, '第3集', 'ep3'),
    ];
    expect(
      videoResolveStartChapter(
        metas: metas,
        progressIndex: 1,
        progressLocator: 'ep2',
      ),
      2,
    );
    expect(metas[2].title, '第2集');
  });

  test('落点是卷行顺延到下一个可播章', () {
    final metas = [
      _meta(0, '第一卷', 'vol1', volume: true),
      _meta(1, '第1集', 'ep1'),
      _meta(2, '第二卷', 'vol2', volume: true),
      _meta(3, '第2集', 'ep2'),
    ];
    expect(videoResolveStartChapter(metas: metas, progressIndex: 0), 1);
    expect(
      videoResolveStartChapter(
        metas: metas,
        progressIndex: 3,
        progressLocator: 'vol2',
      ),
      3,
    );
  });

  test('明确选集优先，locator 找不到退回下标并夹界', () {
    final metas = [_meta(0, '第1集', 'ep1'), _meta(1, '第2集', 'ep2')];
    expect(
      videoResolveStartChapter(
        metas: metas,
        initialChapter: 0,
        progressIndex: 1,
        progressLocator: 'ep2',
      ),
      0,
    );
    expect(
      videoResolveStartChapter(
        metas: metas,
        progressIndex: 99,
        progressLocator: 'gone',
      ),
      1,
    );
    expect(videoResolveStartChapter(metas: const []), 0);
  });
}
