import 'package:flutter_test/flutter_test.dart';
import 'package:moli_reader/features/extensions/extension_models.dart';
import 'package:moli_reader/features/reader/danmaku_overlay.dart';

DanmakuItem _item(int ms, String text, {String mode = 'scroll'}) => DanmakuItem(
  time: Duration(milliseconds: ms),
  text: text,
  mode: mode,
);

void main() {
  group('batch102 弹幕轨道分配不叠字', () {
    test('同刻爆发：同轨入场间隔足够，超限丢弃不叠同一位置', () {
      // 20 条同刻到达、只有 4 条轨：旧实现全忙后硬叠最空轨，
      // 多条同轨同 x 字叠字。新实现同轨必须等前条尾部入场，
      // 延迟超限的直接丢弃。
      final items = [for (var i = 0; i < 20; i++) _item(1000, '弹幕$i')];
      final placed = allocateDanmakuLanes(
        items: items,
        posMs: 1000,
        screenWidth: 412,
        maxLanes: 4,
        widthOf: (_) => 80,
      );
      expect(placed.length, lessThan(20), reason: '超限应丢弃而非叠字');
      expect(placed.length, greaterThanOrEqualTo(4));
      final speed = 412 / danmakuScrollMs;
      final minGapMs = (80 + danmakuLaneGapPx) / speed;
      final byLane = <int, List<int>>{};
      for (final p in placed) {
        byLane.putIfAbsent(p.lane, () => []).add(p.startMs);
        expect(p.startMs - 1000, lessThanOrEqualTo(danmakuMaxDelayMs));
      }
      for (final starts in byLane.values) {
        starts.sort();
        for (var i = 1; i < starts.length; i++) {
          expect(
            starts[i] - starts[i - 1],
            greaterThanOrEqualTo(minGapMs.floor()),
          );
        }
      }
      // 同刻入场的必须各占一条轨。
      final immediate = placed.where((p) => p.startMs == 1000).toList();
      expect(immediate.map((p) => p.lane).toSet().length, immediate.length);
    });

    test('长弹幕在后不追尾短弹幕：同速且入场等尾部+间隙', () {
      final items = [_item(0, '短'), _item(100, '很长很长很长')];
      final widths = {'短': 20.0, '很长很长很长': 300.0};
      final placed = allocateDanmakuLanes(
        items: items,
        posMs: 100,
        screenWidth: 412,
        maxLanes: 1,
        widthOf: (item) => widths[item.text]!,
      );
      expect(placed.length, 2);
      final speed = 412 / danmakuScrollMs;
      // 第二条入场时，第一条尾部已完全入场并留出间隙；
      // 全体同速，之后间隙恒定，永不追尾重叠。
      expect(
        placed[1].startMs,
        greaterThanOrEqualTo(((20 + danmakuLaneGapPx) / speed).ceil()),
      );
    });

    test('轨道空闲时优先最上面一条，帧间不跳轨', () {
      final items = [_item(0, '甲'), _item(500, '乙'), _item(9000, '丙')];
      List<DanmakuPlacement> at(int pos) => allocateDanmakuLanes(
        items: items,
        posMs: pos,
        screenWidth: 412,
        maxLanes: 6,
        widthOf: (_) => 60,
      );
      final early = at(1000);
      final late = at(9500);
      expect(early.map((p) => p.lane).toList(), [0, 1]);
      // 窗口滑动后已入场弹幕轨道不变。
      expect(late[0].lane, early[0].lane);
      expect(late[1].lane, early[1].lane);
      expect(late[2].lane, 0);
    });

    test('顶部固定弹幕槽位到期复用，全占时丢弃不叠', () {
      final items = [
        for (var i = 0; i < 5; i++) _item(0, '顶$i', mode: 'top'),
        _item(danmakuFixedMs + 1, '后来', mode: 'top'),
      ];
      final placed = allocateDanmakuLanes(
        items: items,
        posMs: danmakuFixedMs + 1,
        screenWidth: 412,
        maxLanes: 2,
        widthOf: (_) => 60,
      );
      // 前 5 条只有 2 个槽位，3 条丢弃且已过期不返回；
      // 到期后新条复用 0 号槽。
      expect(placed.length, 1);
      expect(placed.single.item.text, '后来');
      expect(placed.single.lane, 0);
    });
  });
}
