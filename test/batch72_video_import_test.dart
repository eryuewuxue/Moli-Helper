import 'package:drift/native.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:moli_reader/data/database.dart';
import 'package:moli_reader/data/library_repository.dart';
import 'package:moli_reader/features/extensions/extension_store.dart';

const _videoScript = '''
var config = {
  id: "com.demo.video72", name: "示例视频", version: "1.0.0", type: "video",
  homepage: "https://example.com",
  categories: [{ id: "hot", title: "热门" }]
};
async function search(key, page) {
  return [{ id: "v1", title: "星尘影院" }];
}
async function explore(categoryId, filters, page) { return search('', page); }
async function getChapters(item) {
  return [{ id: "ep1", title: "第1集" }];
}
async function getContent(chapter, item) {
  return { url: "https://example.com/ep1.mp4" };
}
''';

void main() {
  test('video 扩展可导入、编辑保存、聚合搜索包含', () async {
    final db = AppDatabase(NativeDatabase.memory());
    addTearDown(db.close);
    final store = ExtensionStore(LibraryRepository(db));
    final ext = await store.importScript(_videoScript);
    expect(ext.config.type, 'video');
    // 终端编辑保存同脚本不报不支持
    final updated = await store.updateScript(ext.config.id, _videoScript);
    expect(updated.config.type, 'video');
    // 聚合搜索包含 video 扩展
    final entries = await store.aggregateSearch('星尘', 1);
    expect(entries.map((e) => e.item.title), contains('星尘影院'));
    // 全链 getContent
    final items = await store.search(ext, '星尘', 1);
    final chapters = await store.getChapters(ext, items.first);
    final video = await store.getVideoContent(ext, chapters.first, items.first);
    expect(video.url, 'https://example.com/ep1.mp4');
  });
}
