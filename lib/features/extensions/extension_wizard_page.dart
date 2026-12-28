import 'dart:convert';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import '../../core/app_theme.dart';
import '../../widgets/export_text.dart' show saveBytesViaNativeSavePicker;
import '../../widgets/moli_floating_page.dart';
import '../../widgets/moli_snackbar.dart';
import 'extension_runtime.dart';
import 'extension_screens.dart' show extensionStoreOf;
import 'extension_template.dart';
import 'extension_terminal_page.dart';

/// 新建 JS 扩展向导（全面版）：九步填写万能写源模板，每步高级选项
/// 折叠（默认简单、展开全面）：JSON/HTML 全链、签名加密、请求高级、
/// 登录全型、筛选/home/登录字段行编辑。预览校验后保存导入，
/// 可直达终端调试，也可复制/导出 .js。
class ExtensionWizardPage extends StatefulWidget {
  const ExtensionWizardPage({
    super.key,
    this.initialSpec,
    this.editingId,
    this.exactBackfill = true,
    this.originalScript,
  });

  /// 编辑现有扩展时回填的规格（终端「编辑」入口传入）。
  final ExtensionTemplateSpec? initialSpec;

  /// 非空表示编辑已有扩展（保存走 updateScript，id 不可改）。
  final String? editingId;

  /// 模板精确回填为 true；非模板启发式回填为 false（须提示）。
  final bool exactBackfill;

  /// 非模板扩展原源码：预览步默认保留，可切换重新生成。
  final String? originalScript;
  @override
  State<ExtensionWizardPage> createState() => _ExtensionWizardPageState();
}

class _ExtensionWizardPageState extends State<ExtensionWizardPage> {
  late final _spec = widget.initialSpec ?? ExtensionTemplateSpec();
  bool _previewOriginal = false;
  int _step = 0;
  bool _busy = false;
  final _preview = TextEditingController();
  final _controllers = <String, TextEditingController>{};

  static const _titles = [
    '基本信息',
    '站点与请求',
    '搜索接口',
    '发现分类',
    '详情与目录',
    '正文规则',
    '签名加密',
    '登录与面板',
    '预览保存',
  ];
  static const _hints = [
    '给扩展起名字、定 id（唯一标识，导入后不许改）。类型先做书籍。',
    '站点根地址与请求头。高级里有 Cookie/Referer/编码/分页/重试。',
    'JSON 站填列表与字段路径；HTML 站切换格式填 CSS/正则/XPath 规则。',
    '每行一个分类「id=标题」；发现接口可与搜索不同格式。',
    '详情/目录各自选 JSON 或 HTML，规则写法同搜索步。',
    '正文 JSON 路径或 HTML 规则/正则，可配分页下一页。',
    '接口要签名/正文加密时开：MD5/SHA/HMAC/AES/DES/XOR/Base64。',
    '登录全型（验证码/短信码/注册）与筛选/home/登录字段行编辑。',
    '生成的完整源码可直接编辑。校验后保存，或保存并去终端调试。',
  ];

  @override
  void initState() {
    super.initState();
    _previewOriginal = widget.editingId != null && !widget.exactBackfill;
  }

  bool get _editing => widget.editingId != null;

  void _goStep(int i) {
    _sync();
    _syncPanelEditors();
    setState(() {
      _step = i;
      if (i == _titles.length - 1 && !_previewOriginal) {
        _preview.text = generateExtensionSource(_spec);
      }
      if (i == _titles.length - 1 && _previewOriginal) {
        _preview.text = widget.originalScript ?? _preview.text;
      }
    });
  }

  TextEditingController _c(String key, String initial) =>
      _controllers.putIfAbsent(key, () => TextEditingController(text: initial));

  @override
  void dispose() {
    _preview.dispose();
    for (final c in _controllers.values) {
      c.dispose();
    }
    super.dispose();
  }

  void _sync() {
    String v(String k, String d) => _controllers[k]?.text ?? d;
    final s = _spec;
    s
      ..name = v('name', s.name)
      ..id = v('id', s.id)
      ..author = v('author', s.author)
      ..version = v('version', s.version)
      ..description = v('description', s.description)
      ..note = v('note', s.note)
      ..icon = v('icon', s.icon)
      ..baseUrl = v('baseUrl', s.baseUrl)
      ..userAgent = v('userAgent', s.userAgent)
      ..extraHeaders = v('extraHeaders', s.extraHeaders)
      ..cookiePreset = v('cookiePreset', s.cookiePreset)
      ..referer = v('referer', s.referer)
      ..pageSize = v('pageSize', s.pageSize)
      ..timeoutSec = v('timeoutSec', s.timeoutSec)
      ..retryCount = v('retryCount', s.retryCount)
      ..searchUrl = v('searchUrl', s.searchUrl)
      ..searchBody = v('searchBody', s.searchBody)
      ..exploreUrl = v('exploreUrl', s.exploreUrl)
      ..exploreBody = v('exploreBody', s.exploreBody)
      ..searchListPath = v('searchListPath', s.searchListPath)
      ..fieldId = v('fieldId', s.fieldId)
      ..fieldTitle = v('fieldTitle', s.fieldTitle)
      ..fieldAuthor = v('fieldAuthor', s.fieldAuthor)
      ..fieldCover = v('fieldCover', s.fieldCover)
      ..fieldIntro = v('fieldIntro', s.fieldIntro)
      ..fieldLatest = v('fieldLatest', s.fieldLatest)
      ..fieldStatus = v('fieldStatus', s.fieldStatus)
      ..categories = v('categories', s.categories)
      ..htmlItemRule = v('htmlItemRule', s.htmlItemRule)
      ..htmlTitleRule = v('htmlTitleRule', s.htmlTitleRule)
      ..htmlLinkRule = v('htmlLinkRule', s.htmlLinkRule)
      ..htmlAuthorRule = v('htmlAuthorRule', s.htmlAuthorRule)
      ..htmlCoverRule = v('htmlCoverRule', s.htmlCoverRule)
      ..htmlIntroRule = v('htmlIntroRule', s.htmlIntroRule)
      ..htmlIdRegex = v('htmlIdRegex', s.htmlIdRegex)
      ..detailUrl = v('detailUrl', s.detailUrl)
      ..detailPath = v('detailPath', s.detailPath)
      ..htmlDetailTitleRule = v('htmlDetailTitleRule', s.htmlDetailTitleRule)
      ..htmlDetailAuthorRule = v('htmlDetailAuthorRule', s.htmlDetailAuthorRule)
      ..htmlDetailCoverRule = v('htmlDetailCoverRule', s.htmlDetailCoverRule)
      ..htmlDetailIntroRule = v('htmlDetailIntroRule', s.htmlDetailIntroRule)
      ..chaptersUrl = v('chaptersUrl', s.chaptersUrl)
      ..chapterListPath = v('chapterListPath', s.chapterListPath)
      ..chapterIdPath = v('chapterIdPath', s.chapterIdPath)
      ..chapterTitlePath = v('chapterTitlePath', s.chapterTitlePath)
      ..htmlChapterItemRule = v('htmlChapterItemRule', s.htmlChapterItemRule)
      ..htmlChapterTitleRule = v('htmlChapterTitleRule', s.htmlChapterTitleRule)
      ..htmlChapterLinkRule = v('htmlChapterLinkRule', s.htmlChapterLinkRule)
      ..contentUrl = v('contentUrl', s.contentUrl)
      ..contentPath = v('contentPath', s.contentPath)
      ..contentRegex = v('contentRegex', s.contentRegex)
      ..htmlContentRule = v('htmlContentRule', s.htmlContentRule)
      ..contentNextRegex = v('contentNextRegex', s.contentNextRegex)
      ..signTemplate = v('signTemplate', s.signTemplate)
      ..signParam = v('signParam', s.signParam)
      ..signSecret = v('signSecret', s.signSecret)
      ..deviceId = v('deviceId', s.deviceId)
      ..decryptKey = v('decryptKey', s.decryptKey)
      ..decryptIv = v('decryptIv', s.decryptIv)
      ..loginUrl = v('loginUrl', s.loginUrl)
      ..captchaUrl = v('captchaUrl', s.captchaUrl)
      ..smsUrl = v('smsUrl', s.smsUrl)
      ..registerUrl = v('registerUrl', s.registerUrl);
  }

  Widget _field(
    String key,
    String label,
    String initial, {
    String? hint,
    int maxLines = 1,
    bool enabled = true,
  }) {
    return Padding(
      padding: const EdgeInsets.only(bottom: 14),
      child: TextField(
        controller: _c(key, initial),
        maxLines: maxLines,
        enabled: enabled,
        decoration: InputDecoration(
          labelText: label,
          hintText: hint,
          border: const OutlineInputBorder(),
        ),
      ),
    );
  }

  Widget _advanced(List<Widget> children) {
    return ExpansionTile(
      tilePadding: EdgeInsets.zero,
      title: const Text('高级选项'),
      subtitle: const Text('默认不用填，特殊站点展开全面配置'),
      children: children,
    );
  }

  Widget _choice(
    String label,
    String value,
    List<(String, String)> options,
    ValueChanged<String> onChanged,
  ) {
    return Padding(
      padding: const EdgeInsets.only(bottom: 14),
      child: Row(
        children: [
          SizedBox(width: 92, child: Text(label)),
          Expanded(
            child: DropdownButtonFormField<String>(
              initialValue: value,
              decoration: const InputDecoration(
                border: OutlineInputBorder(),
                isDense: true,
              ),
              items: [
                for (final o in options)
                  DropdownMenuItem(value: o.$1, child: Text(o.$2)),
              ],
              onChanged: (v) {
                if (v != null) setState(() => onChanged(v));
              },
            ),
          ),
        ],
      ),
    );
  }

  Widget _formatChoice(String label, String value, ValueChanged<String> f) =>
      _choice(label, value, const [
        ('json', 'JSON 接口'),
        ('html', 'HTML 网页'),
      ], f);

  List<Widget> _htmlListRules() => [
    _field(
      'htmlItemRule',
      '条目规则',
      _spec.htmlItemRule,
      hint: 'css:.book-item 或 regex:<li>([\\s\\S]*?)</li>',
    ),
    _field(
      'htmlTitleRule',
      '书名规则',
      _spec.htmlTitleRule,
      hint: 'css:.title / xpath://a/text()',
    ),
    _field('htmlLinkRule', '链接规则', _spec.htmlLinkRule, hint: 'css:a@href'),
    _field('htmlAuthorRule', '作者规则', _spec.htmlAuthorRule),
    _field('htmlCoverRule', '封面规则', _spec.htmlCoverRule, hint: 'css:img@src'),
    _field('htmlIntroRule', '简介规则', _spec.htmlIntroRule),
    _field(
      'htmlIdRegex',
      '链接提取 id 正则',
      _spec.htmlIdRegex,
      hint: r'/book/(\d+)，空则用链接本身',
    ),
  ];

  /// 面板字段行编辑器：增删行、类型/row/weight/选项。
  Widget _panelEditor(
    String title,
    List<PanelFieldSpec> fields,
    String keyPrefix,
  ) {
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Row(
          children: [
            Expanded(
              child: Text(
                title,
                style: const TextStyle(fontWeight: FontWeight.w700),
              ),
            ),
            TextButton.icon(
              onPressed: () => setState(
                () => fields.add(PanelFieldSpec(id: 'f${fields.length + 1}')),
              ),
              icon: const Icon(Icons.add),
              label: const Text('加一行'),
            ),
          ],
        ),
        for (var i = 0; i < fields.length; i++)
          Card(
            margin: const EdgeInsets.only(bottom: 10),
            child: Padding(
              padding: const EdgeInsets.all(12),
              child: Column(
                children: [
                  Row(
                    children: [
                      Expanded(
                        child: _field('$keyPrefix$i-id', '字段 id', fields[i].id),
                      ),
                      const SizedBox(width: 10),
                      Expanded(
                        child: _field(
                          '$keyPrefix$i-title',
                          '标题',
                          fields[i].title,
                        ),
                      ),
                      IconButton(
                        tooltip: '删除这一行',
                        onPressed: () => setState(() {
                          fields.removeAt(i);
                          _controllers.remove('$keyPrefix$i-id');
                          _controllers.remove('$keyPrefix$i-title');
                        }),
                        icon: const Icon(Icons.delete_outline),
                      ),
                    ],
                  ),
                  _choice('类型', fields[i].type, const [
                    ('select', 'select 单选'),
                    ('multi', 'multi 多选'),
                    ('dropdown', 'dropdown 下拉'),
                    ('switch', 'switch 开关'),
                    ('text', 'text 文本'),
                    ('password', 'password 密码'),
                    ('captcha', 'captcha 验证码'),
                    ('button', 'button 按钮'),
                    ('label', 'label 分隔行'),
                  ], (v) => fields[i].type = v),
                  Row(
                    children: [
                      Expanded(
                        child: _field(
                          '$keyPrefix$i-row',
                          'row 同行标识',
                          fields[i].row,
                          hint: '同名排一行',
                        ),
                      ),
                      const SizedBox(width: 10),
                      Expanded(
                        child: _field(
                          '$keyPrefix$i-weight',
                          'weight 权重',
                          fields[i].weight,
                        ),
                      ),
                    ],
                  ),
                  if (['select', 'multi', 'dropdown'].contains(fields[i].type))
                    _field(
                      '$keyPrefix$i-options',
                      '选项（每行 id=标题）',
                      fields[i].optionsText,
                      maxLines: 3,
                    ),
                  if (fields[i].type == 'button')
                    Row(
                      children: [
                        Expanded(
                          child: _field(
                            '$keyPrefix$i-cat',
                            '跳转分类 id',
                            fields[i].categoryId,
                          ),
                        ),
                        const SizedBox(width: 10),
                        Expanded(
                          child: _field(
                            '$keyPrefix$i-event',
                            '自定义事件',
                            fields[i].event,
                            hint: '空走 button.tap',
                          ),
                        ),
                      ],
                    ),
                ],
              ),
            ),
          ),
        const SizedBox(height: 8),
      ],
    );
  }

  void _syncPanelEditors() {
    void syncList(List<PanelFieldSpec> fields, String prefix) {
      for (var i = 0; i < fields.length; i++) {
        String v(String k, String d) => _controllers[k]?.text ?? d;
        fields[i]
          ..id = v('$prefix$i-id', fields[i].id)
          ..title = v('$prefix$i-title', fields[i].title)
          ..row = v('$prefix$i-row', fields[i].row)
          ..weight = v('$prefix$i-weight', fields[i].weight)
          ..optionsText = v('$prefix$i-options', fields[i].optionsText)
          ..categoryId = v('$prefix$i-cat', fields[i].categoryId)
          ..event = v('$prefix$i-event', fields[i].event);
      }
    }

    syncList(_spec.filterFields, 'filter');
    syncList(_spec.homeFields, 'home');
    syncList(_spec.loginFields, 'login');
  }

  Widget _stepBody() {
    final s = _spec;
    switch (_step) {
      case 0:
        return Column(
          children: [
            _field('name', '扩展名称', s.name, hint: '如：某某书城'),
            _field(
              'id',
              _editing ? '扩展 id（编辑不可改）' : '扩展 id（唯一）',
              s.id,
              hint: 'com.example.mysource',
              enabled: !_editing,
            ),
            _field('author', '作者（可选）', s.author),
            _field('version', '版本', s.version),
            _field('icon', '图标 emoji', s.icon),
            _field('description', '简介（可选）', s.description),
            _field(
              'note',
              '作者注释（可选，终端页显示）',
              s.note,
              hint: '使用说明、注意事项，可多行；不填不显示',
              maxLines: 4,
            ),
            const ListTile(
              contentPadding: EdgeInsets.zero,
              leading: Icon(Icons.menu_book_outlined),
              title: Text('类型：书籍'),
              subtitle: Text('漫画/音频/视频容器后续版本支持'),
            ),
          ],
        );
      case 1:
        return Column(
          children: [
            _field('baseUrl', '站点地址', s.baseUrl, hint: 'https://example.com'),
            _field(
              'userAgent',
              'User-Agent（可选）',
              s.userAgent,
              hint: '不填用默认浏览器 UA',
            ),
            _field(
              'extraHeaders',
              '额外请求头（每行 Key: Value）',
              s.extraHeaders,
              hint: 'X-App-Version: 1.0',
              maxLines: 3,
            ),
            _advanced([
              _field('referer', 'Referer（可选）', s.referer),
              _field(
                'cookiePreset',
                '预置 Cookie（可选）',
                s.cookiePreset,
                hint: 'name=value; name2=value2',
                maxLines: 2,
              ),
              _choice('编码', s.charset, const [
                ('utf-8', 'UTF-8'),
                ('gbk', 'GBK（按响应头自动解码）'),
              ], (v) => s.charset = v),
              _choice('分页方式', s.pagination, const [
                ('page', '页码 {page}'),
                ('offset', '偏移 {offset}'),
                ('cursor', '游标 {cursor}'),
                ('none', '不分页'),
              ], (v) => s.pagination = v),
              _field('pageSize', '每页条数 {size}', s.pageSize),
              _field('retryCount', '失败重试次数', s.retryCount),
              _field('timeoutSec', '超时秒数（记录用）', s.timeoutSec),
              SwitchListTile(
                contentPadding: EdgeInsets.zero,
                title: const Text('跟随重定向'),
                subtitle: const Text('代理走系统代理，扩展内不用配'),
                value: s.followRedirect,
                onChanged: (v) => setState(() => s.followRedirect = v),
              ),
            ]),
          ],
        );
      case 2:
        return Column(
          children: [
            _formatChoice('搜索格式', s.searchFormat, (v) => s.searchFormat = v),
            _choice('请求方法', s.searchMethod, const [
              ('GET', 'GET'),
              ('POST', 'POST'),
            ], (v) => s.searchMethod = v),
            _field(
              'searchUrl',
              '搜索 URL 模板',
              s.searchUrl,
              hint: '/api/search?q={key}&page={page}',
            ),
            if (s.searchMethod == 'POST') ...[
              _choice('POST 格式', s.searchBodyType, const [
                ('json', 'JSON'),
                ('form', '表单 form'),
              ], (v) => s.searchBodyType = v),
              _field(
                'searchBody',
                'POST Body 模板',
                s.searchBody,
                hint: '{"q":"{key}","page":{page}} 或 q={key}&page={page}',
              ),
            ],
            if (s.searchFormat == 'html')
              ..._htmlListRules()
            else ...[
              _field(
                'searchListPath',
                '书单列表 JSON 路径',
                s.searchListPath,
                hint: 'data.list',
              ),
              _field('fieldId', '书 id 字段路径', s.fieldId),
              _field('fieldTitle', '书名字段路径', s.fieldTitle),
              _field('fieldAuthor', '作者字段路径', s.fieldAuthor),
              _field('fieldCover', '封面字段路径', s.fieldCover),
              _field('fieldIntro', '简介字段路径', s.fieldIntro),
              _advanced([
                _field('fieldLatest', '最新章节字段路径', s.fieldLatest),
                _field('fieldStatus', '连载状态字段路径', s.fieldStatus),
              ]),
            ],
          ],
        );
      case 3:
        return Column(
          children: [
            _field(
              'categories',
              '发现分类（每行 id=标题）',
              s.categories,
              hint: 'hot=热门',
              maxLines: 4,
            ),
            _formatChoice('发现格式', s.exploreFormat, (v) => s.exploreFormat = v),
            _choice('请求方法', s.exploreMethod, const [
              ('GET', 'GET'),
              ('POST', 'POST'),
            ], (v) => s.exploreMethod = v),
            _field(
              'exploreUrl',
              '发现 URL 模板',
              s.exploreUrl,
              hint: '/api/list?cat={category}&page={page}',
            ),
            if (s.exploreMethod == 'POST')
              _field('exploreBody', 'POST Body 模板', s.exploreBody),
            const Text('HTML 发现复用搜索步的条目规则；JSON 复用列表/字段路径。'),
          ],
        );
      case 4:
        return Column(
          children: [
            _formatChoice('详情格式', s.detailFormat, (v) => s.detailFormat = v),
            _field(
              'detailUrl',
              '详情 URL 模板',
              s.detailUrl,
              hint: '/api/book/{id}',
            ),
            if (s.detailFormat == 'html') ...[
              _field('htmlDetailTitleRule', '书名规则', s.htmlDetailTitleRule),
              _field('htmlDetailAuthorRule', '作者规则', s.htmlDetailAuthorRule),
              _field('htmlDetailCoverRule', '封面规则', s.htmlDetailCoverRule),
              _field('htmlDetailIntroRule', '简介规则', s.htmlDetailIntroRule),
            ] else
              _field('detailPath', '详情对象 JSON 路径', s.detailPath),
            const Divider(height: 28),
            _formatChoice(
              '目录格式',
              s.chaptersFormat,
              (v) => s.chaptersFormat = v,
            ),
            _field(
              'chaptersUrl',
              '目录 URL 模板',
              s.chaptersUrl,
              hint: '/api/book/{id}/chapters',
            ),
            if (s.chaptersFormat == 'html') ...[
              _field(
                'htmlChapterItemRule',
                '章节条目规则',
                s.htmlChapterItemRule,
                hint: 'css:.chapter-list a',
              ),
              _field('htmlChapterTitleRule', '章节标题规则', s.htmlChapterTitleRule),
              _field(
                'htmlChapterLinkRule',
                '章节链接规则',
                s.htmlChapterLinkRule,
                hint: 'css:a@href',
              ),
            ] else ...[
              _field('chapterListPath', '目录列表 JSON 路径', s.chapterListPath),
              _field('chapterIdPath', '章节 id 字段路径', s.chapterIdPath),
              _field('chapterTitlePath', '章节标题字段路径', s.chapterTitlePath),
            ],
          ],
        );
      case 5:
        return Column(
          children: [
            _formatChoice('正文格式', s.contentFormat, (v) => s.contentFormat = v),
            _field(
              'contentUrl',
              '正文 URL 模板',
              s.contentUrl,
              hint: '/api/chapter/{chapterId}',
            ),
            if (s.contentFormat == 'html') ...[
              _field(
                'htmlContentRule',
                '正文规则',
                s.htmlContentRule,
                hint: 'css:#content',
              ),
              _advanced([
                _field(
                  'contentRegex',
                  '正文正则（二选一）',
                  s.contentRegex,
                  hint: r'<div id="content">([\s\S]*?)</div>',
                ),
                _field(
                  'contentNextRegex',
                  '下一页链接正则（分页拼接）',
                  s.contentNextRegex,
                  hint: r'href="([^"]+)">下一页',
                ),
              ]),
            ] else
              _field(
                'contentPath',
                '正文 JSON 路径',
                s.contentPath,
                hint: 'data.content',
              ),
          ],
        );
      case 6:
        return Column(
          children: [
            _choice('请求签名', s.signType, const [
              ('none', '无签名'),
              ('md5', 'MD5'),
              ('sha1', 'SHA1'),
              ('sha256', 'SHA256'),
              ('hmacMd5', 'HMAC-MD5'),
              ('hmacSha1', 'HMAC-SHA1'),
              ('hmacSha256', 'HMAC-SHA256'),
              ('aes', 'AES 加密签名'),
              ('des', 'DES 加密签名'),
              ('xor', 'XOR'),
              ('base64', 'Base64'),
            ], (v) => s.signType = v),
            if (s.signType != 'none') ...[
              _field(
                'signTemplate',
                '签名串模板（拼接顺序）',
                s.signTemplate,
                hint: '{key}{page}{ts}{secret} 占位可调顺序',
              ),
              _field('signSecret', '密钥 secret', s.signSecret),
              _field('deviceId', '设备标识 deviceId（可选）', s.deviceId),
              _field('signParam', '签名参数名', s.signParam),
              _choice('签名放置', s.signPlace, const [
                ('query', 'URL 参数'),
                ('header', '请求头'),
                ('body', '请求体（TODO 并入）'),
              ], (v) => s.signPlace = v),
            ],
            const Divider(height: 28),
            _choice('正文解密', s.decryptType, const [
              ('none', '不解密'),
              ('aes', 'AES'),
              ('des', 'DES'),
              ('xor', 'XOR'),
              ('base64', 'Base64'),
            ], (v) => s.decryptType = v),
            if (s.decryptType != 'none') ...[
              _field('decryptKey', '解密密钥', s.decryptKey),
              if (s.decryptType == 'aes' || s.decryptType == 'des') ...[
                _field('decryptIv', 'IV（ECB 可空）', s.decryptIv),
                _choice('模式', s.decryptMode, const [
                  ('CBC', 'CBC'),
                  ('ECB', 'ECB'),
                  ('CFB', 'CFB'),
                  ('OFB', 'OFB'),
                  ('CTR', 'CTR'),
                ], (v) => s.decryptMode = v),
                SwitchListTile(
                  contentPadding: EdgeInsets.zero,
                  title: const Text('密文前一分组是 IV'),
                  value: s.decryptIvPrefix,
                  onChanged: (v) => setState(() => s.decryptIvPrefix = v),
                ),
              ],
            ],
          ],
        );
      case 7:
        return Column(
          children: [
            SwitchListTile(
              contentPadding: EdgeInsets.zero,
              title: const Text('登录面板'),
              subtitle: const Text('账号/密码 + submit/check/logout'),
              value: s.withLogin,
              onChanged: (v) => setState(() => s.withLogin = v),
            ),
            if (s.withLogin) ...[
              _field('loginUrl', '登录接口', s.loginUrl),
              _choice('登录提交格式', s.loginBodyType, const [
                ('json', 'JSON'),
                ('form', '表单 form'),
              ], (v) => s.loginBodyType = v),
              SwitchListTile(
                contentPadding: EdgeInsets.zero,
                title: const Text('动态验证码'),
                subtitle: const Text('getCaptcha 点图刷新，带本源 Cookie'),
                value: s.withCaptcha,
                onChanged: (v) => setState(() => s.withCaptcha = v),
              ),
              if (s.withCaptcha) _field('captchaUrl', '验证码图片地址', s.captchaUrl),
              SwitchListTile(
                contentPadding: EdgeInsets.zero,
                title: const Text('短信码登录'),
                subtitle: const Text('短信码字段 + 发送按钮事件'),
                value: s.withSms,
                onChanged: (v) => setState(() => s.withSms = v),
              ),
              if (s.withSms) _field('smsUrl', '发送短信接口', s.smsUrl),
              SwitchListTile(
                contentPadding: EdgeInsets.zero,
                title: const Text('注册/退出按钮'),
                value: s.withRegister,
                onChanged: (v) => setState(() => s.withRegister = v),
              ),
              if (s.withRegister) _field('registerUrl', '注册接口', s.registerUrl),
              _advanced([_panelEditor('登录字段行', s.loginFields, 'login')]),
            ],
            SwitchListTile(
              contentPadding: EdgeInsets.zero,
              title: const Text('筛选面板'),
              subtitle: const Text('select/multi/switch/text + getFilters 联动'),
              value: s.withFilters,
              onChanged: (v) => setState(() => s.withFilters = v),
            ),
            if (s.withFilters)
              _advanced([_panelEditor('筛选字段行', s.filterFields, 'filter')]),
            SwitchListTile(
              contentPadding: EdgeInsets.zero,
              title: const Text('按钮网格首页'),
              subtitle: const Text('home 声明：按钮/下拉/分隔行'),
              value: s.withHome,
              onChanged: (v) => setState(() => s.withHome = v),
            ),
            if (s.withHome)
              _advanced([
                const Text('不加行则按分类自动生成双列按钮；加行可全自定义。'),
                const SizedBox(height: 10),
                _panelEditor('首页字段行', s.homeFields, 'home'),
              ]),
          ],
        );
      default:
        return Column(
          children: [
            if (_editing && !widget.exactBackfill) ...[
              Card(
                child: Padding(
                  padding: const EdgeInsets.all(12),
                  child: Text(
                    _previewOriginal
                        ? '此扩展非向导模板生成，表单只回填了能识别的部分。'
                              '当前预览是原源码，保存不会丢代码；点「按表单重新生成」'
                              '将用模板骨架替换原实现，请确认后再保存。'
                        : '已按表单重新生成，将替换原实现。保存前请核对，也可切回原源码。',
                  ),
                ),
              ),
              const SizedBox(height: 10),
              Wrap(
                spacing: 10,
                children: [
                  FilledButton.tonal(
                    onPressed: () => setState(() {
                      _previewOriginal = true;
                      _preview.text = widget.originalScript ?? '';
                    }),
                    child: const Text('用原源码编辑'),
                  ),
                  FilledButton.tonal(
                    onPressed: () {
                      _sync();
                      _syncPanelEditors();
                      setState(() {
                        _previewOriginal = false;
                        _preview.text = generateExtensionSource(_spec);
                      });
                    },
                    child: const Text('按表单重新生成'),
                  ),
                ],
              ),
              const SizedBox(height: 12),
            ],
            TextField(
              controller: _preview,
              maxLines: 22,
              style: const TextStyle(fontFamily: 'monospace', fontSize: 12),
              decoration: const InputDecoration(border: OutlineInputBorder()),
            ),
            const SizedBox(height: 12),
            Wrap(
              spacing: 10,
              runSpacing: 10,
              children: [
                FilledButton.tonal(
                  onPressed: _busy ? null : _check,
                  child: const Text('校验 config'),
                ),
                FilledButton.tonal(
                  onPressed: () async {
                    await Clipboard.setData(ClipboardData(text: _preview.text));
                    if (mounted) showMoliSnackBar(context, '源码已复制');
                  },
                  child: const Text('复制源码'),
                ),
                FilledButton.tonal(
                  onPressed: _busy ? null : _export,
                  child: const Text('导出 .js 文件'),
                ),
                FilledButton.tonal(
                  onPressed: _busy ? null : () => _save(debug: true),
                  child: const Text('保存并去终端调试'),
                ),
              ],
            ),
          ],
        );
    }
  }

  void _check() {
    try {
      final config = ExtensionRuntime.extractConfig(_preview.text);
      showMoliSnackBar(context, '校验通过：「${config.name}」${config.id}');
    } catch (e) {
      showMoliSnackBar(context, '校验失败：$e');
    }
  }

  Future<void> _export() async {
    _sync();
    setState(() => _busy = true);
    try {
      final saved = await saveBytesViaNativeSavePicker(
        bytes: Uint8List.fromList(utf8.encode(_preview.text)),
        fileName: '${_spec.id.trim().split('.').last}.js',
        mimeType: 'text/javascript',
      );
      if (mounted && saved) showMoliSnackBar(context, '已导出 .js 文件');
    } catch (e) {
      if (mounted) showMoliSnackBar(context, '导出失败：$e');
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  Future<void> _save({bool debug = false}) async {
    _sync();
    _syncPanelEditors();
    if (_spec.name.trim().isEmpty ||
        !RegExp(r'^[\w.-]+$').hasMatch(_spec.id.trim())) {
      showMoliSnackBar(context, '名称不能为空，id 只能用字母数字 . _ -');
      _goStep(0);
      return;
    }
    setState(() => _busy = true);
    try {
      final store = extensionStoreOf(context);
      final ext = _editing
          ? await store.updateScript(widget.editingId!, _preview.text)
          : await store.importScript(_preview.text);
      if (!mounted) return;
      showMoliSnackBar(
        context,
        _editing ? '已保存修改，立即生效' : '已保存扩展「${ext.config.name}」',
      );
      if (debug) {
        Navigator.of(context).pushReplacement(
          MaterialPageRoute(
            builder: (_) => ExtensionTerminalPage(extension: ext, store: store),
          ),
        );
      } else if (!_editing) {
        Navigator.of(context).pop(true);
      }
      // 编辑保存留在向导页，可继续改/去预览核对。
    } catch (e) {
      if (mounted) showMoliSnackBar(context, '保存失败：$e');
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    final last = _step == _titles.length - 1;
    return MoliFloatingScaffold(
      title: _editing ? '编辑扩展' : '新建 JS 扩展',
      body: ListView(
        padding: EdgeInsets.fromLTRB(
          18,
          MoliFloatingScaffold.topPadding(context),
          18,
          MoliFloatingScaffold.bottomPadding(context, hasBar: last),
        ),
        children: [
          Text(
            '第 ${_step + 1}/${_titles.length} 步 · ${_titles[_step]}',
            style: MoliType.serif(fontSize: 18, fontWeight: FontWeight.w700),
          ),
          const SizedBox(height: 10),
          // 顶部步骤自由切换：点任意步跳转，已填保留（无上/下一步）。
          SingleChildScrollView(
            scrollDirection: Axis.horizontal,
            child: Row(
              children: [
                for (var i = 0; i < _titles.length; i++)
                  Padding(
                    padding: const EdgeInsets.only(right: 8),
                    child: ChoiceChip(
                      key: ValueKey('wizard-step-$i'),
                      label: Text('${i + 1} ${_titles[i]}'),
                      selected: _step == i,
                      onSelected: _busy ? null : (_) => _goStep(i),
                    ),
                  ),
              ],
            ),
          ),
          const SizedBox(height: 10),
          Text(_hints[_step], style: Theme.of(context).textTheme.bodyMedium),
          const SizedBox(height: 18),
          _stepBody(),
        ],
      ),
      bottomBar: last
          ? Padding(
              padding: const EdgeInsets.fromLTRB(18, 0, 18, 14),
              child: FilledButton(
                onPressed: _busy ? null : () => _save(),
                child: Text(_editing ? '保存修改' : '保存为扩展'),
              ),
            )
          : null,
    );
  }
}
