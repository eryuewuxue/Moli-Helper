import 'package:flutter/material.dart';

import '../../core/app_theme.dart';
import '../../widgets/floating_button.dart';
import '../../widgets/moli_page_route.dart';

/// 协议与免责声明的正文，以及可复用页面。
class LegalSection {
  const LegalSection(this.heading, this.paragraphs);

  final String heading;
  final List<String> paragraphs;
}

class LegalDocument {
  const LegalDocument({
    required this.title,
    required this.summary,
    required this.updatedOn,
    required this.sections,
  });

  final String title;
  final String summary;
  final String updatedOn;
  final List<LegalSection> sections;
}

const privacyPolicy = LegalDocument(
  title: '隐私与使用',
  summary: '本地优先，联网可选；清楚知道哪些数据留在这台设备，联网时又会发生什么。',
  updatedOn: '更新日期：2026 年 12 月 24 日',
  sections: [
    LegalSection('一、茉莉能做什么', [
      '茉莉是一款本地优先、可选联网的生活内容助手。现有版本提供电子书、TXT、EPUB、Markdown 等文本内容的导入与阅读；我们正在把能力逐步扩展到音频、视频、漫画，以及由你添加和管理的网络书源、网络订阅与网络小程序类扩展。',
      '不同版本、设备和地区可用的功能以应用内实际显示为准。未上线或你未启用的入口，不会在后台替你访问第三方内容。',
    ]),
    LegalSection('二、留在本机的内容', [
      '你导入的文件副本、解析出的正文与封面、阅读进度、书签、划线与笔记、阅读统计、外观与操作设置，保存在应用在本机的私有目录和本地数据库中。',
      '茉莉不要求注册账号。我们不会把你的书架、阅读记录或笔记用于广告画像，也不会主动上传到我们的服务器。卸载、清除应用数据或换设备后，本地数据通常无法自动恢复；请自行备份重要文件。',
    ]),
    LegalSection('三、联网与第三方内容', [
      '茉莉当前不预置书源或在线书城。只有在你主动添加、导入或使用网络书源、网络订阅、在线内容或扩展程序时，应用才可能按照你配置的规则连接到相应站点，获取搜索词、目录、正文、音频、视频、图片或订阅更新。',
      '联网时，目标站点会收到完成网络请求所必需的信息，例如 IP 地址、请求时间、访问地址及你使用的客户端类型。第三方站点如何处理这些信息，受其自身隐私规则约束，不代表茉莉的承诺。',
      '你可以在应用内停用、删除相关书源或扩展，也可以不授予相关权限。启用某个网络扩展，表示你选择让该扩展按它声明的方式处理数据；请只安装来源可信的扩展。',
    ]),
    LegalSection('四、权限与文件访问', [
      '首次点击「同意并进入茉莉」后，应用会在进入书架前申请当前系统版本实际需要的权限：Android 13 及以上申请发送通知，Android 9 及以下申请用于保存分享图片的存储权限；其他系统版本无需这些运行时权限。拒绝不会阻止你阅读本地书籍。导入书籍通过系统文件选择器或分享完成，只有你选定的文件才交给茉莉解析；你也可以随时在系统设置中撤回已授予的权限。',
      '语音朗读优先使用你在系统或应用内选择的语音服务。如果选择在线音色，待朗读文字、音色请求等信息会发送给相应语音服务商；使用系统离线语音时，朗读文字由设备上的语音引擎处理。',
    ]),
    LegalSection('五、备份与分享', [
      '你主动创建并保存到其他应用或位置的备份，以及你主动发送、导出或分享的文本与图片，将被接收方按其规则处理。请自行确认接收范围和保存位置。',
      '为了诊断导入或解析问题，应用可能在本机记录简要错误信息，不包含正文内容；除非你主动导出并发送，我们不会收到这些信息。',
    ]),
    LegalSection('六、未成年人保护', [
      '未成年人应在监护人指导下使用联网、订阅和扩展功能，合理安排阅读和视听时长。请勿使用本应用浏览、保存或传播违法及侵害他人权益的内容。',
    ]),
    LegalSection('七、你的选择与协议更新', [
      '你可以不启用任何网络内容，仍可使用本地导入与阅读；可以管理已添加的书源、订阅和扩展，或清除本机数据。如果未来版本新增会改变数据处理方式的联网功能，我们会先更新本协议并在应用内提示。',
      '点击「同意并进入茉莉」即表示你已阅读《隐私与使用》和《免责声明》，并同意按上述方式使用本应用。',
    ]),
  ],
);

const disclaimer = LegalDocument(
  title: '免责声明',
  summary: '内容由你选择和提供，第三方服务由其提供者负责；请尊重版权，合理使用。',
  updatedOn: '更新日期：2026 年 12 月 24 日',
  sections: [
    LegalSection('一、内容来源与版权', [
      '茉莉不提供盗版书籍、影视、音频或漫画资源，也不内置未经授权的书源。你导入、添加、订阅或访问的内容应由你确保来源合法，并拥有阅读、收听、观看、下载或备份所需的必要权利。',
      '版权归原作者及权利人所有。如权利人认为你添加或传播的内容侵权，请通过其权利通知渠道处理；也请勿绕过付费墙、访问控制或技术保护措施。',
    ]),
    LegalSection('二、第三方内容与服务', [
      '网络书源、订阅、网页、音频、视频、漫画及其他扩展由相应第三方独立提供和运营。其内容、观点、可用性、收费和数据处理方式不代表茉莉的立场或承诺。',
      '茉莉不保证任何第三方内容长期可用、准确、完整或安全。因第三方站点变更、停止服务、收费或内容侵害第三方权利产生的争议，应由相关用户和内容提供者依法解决。',
    ]),
    LegalSection('三、软件按现状提供', [
      '本软件按「现状」和「现有」基础提供。不同格式、编码、设备性能和系统版本可能导致显示、解析或播放差异；我们会合理改进，但不保证服务不会中断或完全没有错误。',
      '为保护系统与用户安全，请仅安装你信任的扩展，不要运行来源不明的脚本或向他人透露账号凭据。',
    ]),
    LegalSection('四、数据安全与备份', [
      '数据通常仅保存在本机，请妥善保管设备并自行备份原始文件和重要笔记。设备损坏、丢失、系统清理、误删除或第三方服务失效造成的数据丢失，在法律允许的范围内由用户自行承担；请勿把唯一一份重要资料只留在应用内。',
    ]),
    LegalSection('五、健康与安全使用', [
      '请合理安排阅读和视听时长。语音朗读、音频或视频不能替代专业医疗、法律、投资意见。驾驶、步行过街、操作机器或进行其他需要集中注意力的活动时，请勿操作本应用或使用会分散注意力的音频与视频内容。',
    ]),
    LegalSection('六、同意与停止使用', [
      '点击「同意并进入茉莉」即表示你已阅读、理解并同意《隐私与使用》与本免责声明。若不同意，请停止使用并退出应用；你可以随时停止使用某项功能或删除相应内容与扩展。',
    ]),
  ],
);

/// 可滚动的协议正文。欢迎流程与独立协议页共用同一份排版。
class LegalDocumentBody extends StatelessWidget {
  const LegalDocumentBody({super.key, required this.document});

  final LegalDocument document;

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    final muted = scheme.onSurfaceVariant;
    return Scrollbar(
      thumbVisibility: true,
      child: SingleChildScrollView(
        padding: const EdgeInsets.fromLTRB(20, 18, 20, 24),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Text(
              document.updatedOn,
              style: MoliType.sans(fontSize: 12, color: muted),
            ),
            const SizedBox(height: 6),
            Text(
              document.summary,
              style: MoliType.serif(
                fontSize: 15.5,
                height: 1.6,
                color: scheme.onSurface,
              ),
            ),
            for (final section in document.sections) ...[
              const SizedBox(height: 20),
              Text(
                section.heading,
                style: MoliType.sans(
                  fontSize: 15,
                  fontWeight: FontWeight.w700,
                  color: scheme.onSurface,
                ),
              ),
              for (final paragraph in section.paragraphs) ...[
                const SizedBox(height: 8),
                Text(
                  paragraph,
                  style: MoliType.sans(
                    fontSize: 14.5,
                    height: 1.75,
                    color: scheme.onSurface.withValues(alpha: 0.86),
                  ),
                ),
              ],
            ],
          ],
        ),
      ),
    );
  }
}

/// 独立协议页，供设置等入口重看协议：`showLegalDocument(context, privacyPolicy)`。
class LegalDocumentPage extends StatelessWidget {
  const LegalDocumentPage({super.key, required this.document});

  final LegalDocument document;

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    return Scaffold(
      backgroundColor: scheme.surface,
      body: SafeArea(
        child: Column(
          children: [
            Padding(
              padding: const EdgeInsets.fromLTRB(14, 8, 14, 4),
              child: Row(
                children: [
                  MoliFloatingButton(
                    icon: Icons.arrow_back_rounded,
                    tooltip: '返回',
                    onPressed: () => Navigator.of(context).maybePop(),
                  ),
                  const SizedBox(width: 10),
                  Expanded(
                    child: MoliFloatingCapsule(
                      child: Text(
                        document.title,
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: MoliType.serif(
                          fontSize: 17,
                          fontWeight: FontWeight.w700,
                          color: scheme.onSurface,
                        ),
                      ),
                    ),
                  ),
                ],
              ),
            ),
            Expanded(child: LegalDocumentBody(document: document)),
          ],
        ),
      ),
    );
  }
}

Future<void> showLegalDocument(BuildContext context, LegalDocument document) {
  return Navigator.of(context).push(
    MoliPageRoute<void>(builder: (_) => LegalDocumentPage(document: document)),
  );
}
