import 'dart:async';

import 'book_source.dart';
import 'legado_engine.dart';
import 'source_debug.dart';
import 'source_service.dart';

/// 书源一键校验（批次5）：搜索 → 发现 → 详情 → 目录 → 正文探活，
/// 逐项出结果。搜索与发现互相独立（一项失败另一项照跑），详情
/// 取先成功那路的第一本书，目录/正文顺链而下；上游没拿到书时
/// 下游记「跳过」并说明原因，而不是误报失败。
enum SourceCheckStatus { pending, running, pass, fail, skip }

enum SourceCheckStep { search, explore, detail, toc, content }

extension SourceCheckStepLabel on SourceCheckStep {
  String get label => switch (this) {
    SourceCheckStep.search => '搜索',
    SourceCheckStep.explore => '发现',
    SourceCheckStep.detail => '详情',
    SourceCheckStep.toc => '目录',
    SourceCheckStep.content => '正文',
  };
}

class SourceCheckResult {
  const SourceCheckResult({
    required this.step,
    this.status = SourceCheckStatus.pending,
    this.detail = '',
    this.elapsed = Duration.zero,
  });

  final SourceCheckStep step;
  final SourceCheckStatus status;
  final String detail;
  final Duration elapsed;

  SourceCheckResult copyWith({
    SourceCheckStatus? status,
    String? detail,
    Duration? elapsed,
  }) {
    return SourceCheckResult(
      step: step,
      status: status ?? this.status,
      detail: detail ?? this.detail,
      elapsed: elapsed ?? this.elapsed,
    );
  }
}

/// 探活所需的最小引擎面，测试可注入假实现。
abstract interface class SourceCheckProbe {
  Future<List<SourceBookItem>> search(BookSource source, String keyword);
  Future<List<SourceCategory>> exploreCategories(BookSource source);
  Future<List<SourceBookItem>> exploreList(
    BookSource source,
    SourceCategory category,
  );
  Future<SourceBookInfo> bookInfo(BookSource source, String bookUrl);
  Future<List<SourceChapterItem>> chapters(
    BookSource source,
    SourceBookInfo info,
  );
  Future<String> chapterText(
    BookSource source, {
    required String bookUrl,
    required String locator,
    String? bookName,
    String? chapterTitle,
  });
}

class ServiceSourceCheckProbe implements SourceCheckProbe {
  ServiceSourceCheckProbe(this.service);

  final SourceService service;

  @override
  Future<List<SourceBookItem>> search(BookSource source, String keyword) =>
      service.search(source, keyword);

  @override
  Future<List<SourceCategory>> exploreCategories(BookSource source) =>
      service.exploreCategories(source);

  @override
  Future<List<SourceBookItem>> exploreList(
    BookSource source,
    SourceCategory category,
  ) => service.exploreList(source, category, 1);

  @override
  Future<SourceBookInfo> bookInfo(BookSource source, String bookUrl) =>
      service.bookInfo(source, bookUrl);

  @override
  Future<List<SourceChapterItem>> chapters(
    BookSource source,
    SourceBookInfo info,
  ) => service.chapters(source, info);

  @override
  Future<String> chapterText(
    BookSource source, {
    required String bookUrl,
    required String locator,
    String? bookName,
    String? chapterTitle,
  }) async {
    final loaded = await service.loadChapterPreview(
      source,
      bookUrl: bookUrl,
      locator: locator,
      bookName: bookName,
      chapterTitle: chapterTitle,
    );
    return loaded.blocks.map((b) => b.text).join('\n');
  }
}

String _friendly(Object error) {
  var message = error.toString();
  for (final prefix in const [
    'SourceHttpException: ',
    'SourceRuleException: ',
    'LegadoJsException: ',
    'FormatException: ',
    'TimeoutException: ',
  ]) {
    if (message.startsWith(prefix)) {
      message = message.substring(prefix.length).trim();
      break;
    }
  }
  if (error is TimeoutException) {
    final limit = error.duration;
    return limit == null ? '超时未返回' : '超时未返回（超过 ${limit.inSeconds} 秒）';
  }
  return message.isEmpty ? '失败，请看调试日志' : message;
}

class SourceChecker {
  // Generous per-step ceiling (user requirement: slow sources
  // get ample time); only a hung step is cut off.
  SourceChecker(this.probe, {this.stepTimeout = const Duration(seconds: 300)});

  final SourceCheckProbe probe;
  final Duration stepTimeout;

  Future<List<SourceCheckResult>> run(
    BookSource source, {
    String keyword = BookSource.defaultCheckKeyWord,
    void Function(List<SourceCheckResult> results)? onUpdate,
  }) async {
    // Legado Max `ruleSearch.checkKeyWord`: when the caller left
    // the default keyword in place, the source author's declared
    // check keyword wins. An explicitly different keyword (the
    // user typed one) is respected as-is.
    if (keyword.trim().isEmpty ||
        keyword.trim() == BookSource.defaultCheckKeyWord) {
      keyword = source.checkKeyWord;
    }
    final results = <SourceCheckResult>[
      for (final step in SourceCheckStep.values) SourceCheckResult(step: step),
    ];

    void emit() => onUpdate?.call(List.unmodifiable(results));

    void set(
      SourceCheckStep step,
      SourceCheckStatus status,
      String detail, [
      Duration elapsed = Duration.zero,
    ]) {
      final index = results.indexWhere((r) => r.step == step);
      results[index] = results[index].copyWith(
        status: status,
        detail: detail,
        elapsed: elapsed,
      );
      emit();
      if (status == SourceCheckStatus.pass ||
          status == SourceCheckStatus.fail ||
          status == SourceCheckStatus.skip) {
        SourceDebugLog.instance.add(
          sourceKey: source.key,
          sourceName: source.bookSourceName,
          stage: '校验·${step.label}',
          message:
              '${status == SourceCheckStatus.pass
                  ? '通过'
                  : status == SourceCheckStatus.fail
                  ? '失败'
                  : '跳过'}：$detail'
              '${elapsed == Duration.zero ? '' : '（${elapsed.inMilliseconds}ms）'}',
          level: status == SourceCheckStatus.fail
              ? SourceDebugLevel.error
              : SourceDebugLevel.info,
        );
      }
    }

    Future<T> timed<T>(Future<T> Function() action) =>
        action().timeout(stepTimeout);

    SourceDebugLog.instance.add(
      sourceKey: source.key,
      sourceName: source.bookSourceName,
      stage: '校验',
      message: '开始一键校验（关键词「$keyword」）',
    );
    emit();

    SourceBookItem? candidate;

    // 1) 搜索
    if (!source.hasSearch) {
      set(SourceCheckStep.search, SourceCheckStatus.skip, '书源未配置搜索规则');
    } else {
      set(SourceCheckStep.search, SourceCheckStatus.running, '搜索「$keyword」…');
      final watch = Stopwatch()..start();
      try {
        var items = await timed(() => probe.search(source, keyword));
        var usedKeyword = keyword;
        if (items.isEmpty) {
          // Some sources answer an exact hot title with a topic/
          //专题 page instead of a book list （塔读「斗破苍穹」),
          // which would false-fail the check. Retry once with a
          // fallback keyword and say so in the log. A source
          // checkKeyWord still wins as the first keyword (above).
          final fallback = keyword.trim() == '斗破' ? '斗破苍穹' : '斗破';
          SourceDebugLog.instance.add(
            sourceKey: source.key,
            sourceName: source.bookSourceName,
            stage: '校验·搜索',
            message: '关键词「$keyword」无结果，换备用词「$fallback」重试一次',
          );
          items = await timed(() => probe.search(source, fallback));
          usedKeyword = fallback;
        }
        if (items.isEmpty) {
          set(
            SourceCheckStep.search,
            SourceCheckStatus.fail,
            '搜索无结果（关键词「$keyword」与备用词都为空，'
            '响应诊断见调试日志「搜索」）',
            watch.elapsed,
          );
        } else {
          candidate = items.first;
          set(
            SourceCheckStep.search,
            SourceCheckStatus.pass,
            '返回 ${items.length} 本，首本《${items.first.title}》'
            '${usedKeyword == keyword ? '' : '（备用词「$usedKeyword」）'}',
            watch.elapsed,
          );
        }
      } catch (error) {
        set(
          SourceCheckStep.search,
          SourceCheckStatus.fail,
          _friendly(error),
          watch.elapsed,
        );
      }
    }

    // 2) 发现（独立于搜索）
    if (source.exploreUrl.trim().isEmpty) {
      set(SourceCheckStep.explore, SourceCheckStatus.skip, '书源未配置发现规则');
    } else {
      set(SourceCheckStep.explore, SourceCheckStatus.running, '读取发现分类…');
      final watch = Stopwatch()..start();
      try {
        final categories = await timed(() => probe.exploreCategories(source));
        final tappable = categories.where((c) => c.isCategory).toList();
        if (categories.isEmpty) {
          set(
            SourceCheckStep.explore,
            SourceCheckStatus.fail,
            '发现分类为空（exploreUrl 解析出 0 个分类，见调试日志「发现」）',
            watch.elapsed,
          );
        } else if (tappable.isEmpty) {
          set(
            SourceCheckStep.explore,
            SourceCheckStatus.pass,
            '有 ${categories.length} 个分类/筛选（无可直接打开的书单）',
            watch.elapsed,
          );
        } else {
          final items = await timed(
            () => probe.exploreList(source, tappable.first),
          );
          if (items.isEmpty) {
            set(
              SourceCheckStep.explore,
              SourceCheckStatus.fail,
              '分类「${tappable.first.title}」书单为空'
              '（响应 code/大小见调试日志「发现」）',
              watch.elapsed,
            );
          } else {
            candidate ??= items.first;
            set(
              SourceCheckStep.explore,
              SourceCheckStatus.pass,
              '${categories.length} 个分类，首个书单 ${items.length} 本',
              watch.elapsed,
            );
          }
        }
      } catch (error) {
        set(
          SourceCheckStep.explore,
          SourceCheckStatus.fail,
          _friendly(error),
          watch.elapsed,
        );
      }
    }

    // 3) 详情
    SourceBookInfo? info;
    if (candidate == null) {
      set(SourceCheckStep.detail, SourceCheckStatus.skip, '搜索与发现都没拿到书，无法探详情');
    } else {
      set(
        SourceCheckStep.detail,
        SourceCheckStatus.running,
        '打开《${candidate.title}》详情…',
      );
      final watch = Stopwatch()..start();
      try {
        final fetched = await timed(
          () => probe.bookInfo(source, candidate!.bookUrl),
        );
        if (fetched.name.trim().isEmpty && fetched.tocUrl.trim().isEmpty) {
          set(
            SourceCheckStep.detail,
            SourceCheckStatus.fail,
            '详情为空（书名与目录地址都未取到，响应诊断见调试日志「详情」）',
            watch.elapsed,
          );
        } else {
          info = fetched;
          set(
            SourceCheckStep.detail,
            SourceCheckStatus.pass,
            '《${fetched.name.isEmpty ? candidate.title : fetched.name}》'
            '${fetched.author.isEmpty ? '' : ' · ${fetched.author}'}'
            '${fetched.lastChapter.isEmpty ? '' : ' · 最新 ${fetched.lastChapter}'}',
            watch.elapsed,
          );
        }
      } catch (error) {
        set(
          SourceCheckStep.detail,
          SourceCheckStatus.fail,
          _friendly(error),
          watch.elapsed,
        );
      }
    }

    // 4) 目录
    List<SourceChapterItem> toc = const <SourceChapterItem>[];
    if (info == null) {
      set(SourceCheckStep.toc, SourceCheckStatus.skip, '详情未通过，无法探目录');
    } else {
      set(SourceCheckStep.toc, SourceCheckStatus.running, '读取目录…');
      final watch = Stopwatch()..start();
      try {
        toc = await timed(() => probe.chapters(source, info!));
        final readable = toc.where((c) => !c.isVolume).length;
        if (toc.isEmpty || readable == 0) {
          set(
            SourceCheckStep.toc,
            SourceCheckStatus.fail,
            '目录为空（chapterList 命中/响应 code 见调试日志「目录」）',
            watch.elapsed,
          );
          toc = const <SourceChapterItem>[];
        } else {
          set(
            SourceCheckStep.toc,
            SourceCheckStatus.pass,
            '共 ${toc.length} 章，首章「${toc.firstWhere((c) => !c.isVolume).title}」',
            watch.elapsed,
          );
        }
      } catch (error) {
        set(
          SourceCheckStep.toc,
          SourceCheckStatus.fail,
          _friendly(error),
          watch.elapsed,
        );
      }
    }

    // 5) 正文
    final firstChapter = toc.where((c) => !c.isVolume).firstOrNull;
    if (info == null || firstChapter == null) {
      set(SourceCheckStep.content, SourceCheckStatus.skip, '目录未通过，无法探正文');
    } else {
      set(
        SourceCheckStep.content,
        SourceCheckStatus.running,
        '读取「${firstChapter.title}」正文…',
      );
      final watch = Stopwatch()..start();
      try {
        final text = await timed(
          () => probe.chapterText(
            source,
            bookUrl: info!.bookUrl,
            locator: firstChapter.locator,
            bookName: info.name,
            chapterTitle: firstChapter.title,
          ),
        );
        final clean = text.trim();
        if (clean.isEmpty) {
          set(
            SourceCheckStep.content,
            SourceCheckStatus.fail,
            '正文为空（提取字符数/响应 code 见调试日志「正文」，'
            '可能需要登录或购买）',
            watch.elapsed,
          );
        } else {
          final preview = clean.replaceAll(RegExp(r'\s+'), ' ');
          set(
            SourceCheckStep.content,
            SourceCheckStatus.pass,
            '取到 ${clean.length} 字：${preview.length > 40 ? '${preview.substring(0, 40)}…' : preview}',
            watch.elapsed,
          );
        }
      } catch (error) {
        set(
          SourceCheckStep.content,
          SourceCheckStatus.fail,
          _friendly(error),
          watch.elapsed,
        );
      }
    }

    return List.unmodifiable(results);
  }
}
