import 'dart:async' show unawaited;

import 'package:flutter/material.dart';

import '../../core/app_theme.dart';
import '../../widgets/moli_snackbar.dart';
import 'extension_buttons.dart';
import 'extension_cover_image.dart';
import 'extension_models.dart';
import 'extension_open_url.dart';
import 'extension_store.dart';

/// 详情页自定义卡片（batch249）：普通扩展在 getDetail 返回的
/// Item 上声明 `cards`，宝藏详情与扩展详情共用本文件渲染，
/// 两入口同形态。卡片动作不另造机制：buttonId 走现有
/// `button.tap`（[tapExtensionButton]，含评论抽屉/openUrl/
/// toast/copyText 返回处理），openUrl 走现有内置浏览器
/// （[openExtensionUrl]，带扩展 Cookie 同步）。
///
/// 契约见 extension_models.dart 的 ExtensionDetailCard 注释。
/// type: reviews（书评）| rating（评分）| text | image |
/// stats（数据格）| components（组件树高度自定义）。

/// 一次卡片点击：卡片头动作 / 条目动作 / 组件按钮 / 轻点评分。
class ExtensionDetailCardAction {
  const ExtensionDetailCardAction({
    this.cardId,
    required this.cardType,
    this.buttonId,
    this.openUrl,
    this.label,
    this.rating,
    this.itemIndex,
  });

  final String? cardId;
  final String cardType;
  final String? buttonId;
  final String? openUrl;
  final String? label;

  /// 轻点评分点中的星数（1..5），其余动作为 null。
  final int? rating;
  final int? itemIndex;

  bool get hasTarget => buttonId != null || openUrl != null;
}

typedef ExtensionDetailCardActionHandler = Future<void> Function(
  ExtensionDetailCardAction action,
);

/// 卡片动作统一执行：buttonId 优先（handler 可再返回 openUrl
/// 等），无 buttonId 时 openUrl 直开内置浏览器。扩展已卸载/
/// 不可用时 openUrl 仍可开（无 Cookie），buttonId 明确提示。
Future<void> handleExtensionDetailCardAction(
  BuildContext context, {
  required ExtensionStore? store,
  required InstalledExtension? extension,
  required ExtensionItem? item,
  required ExtensionDetailCardAction action,
}) async {
  if (!action.hasTarget) return;
  final buttonId = action.buttonId;
  if (buttonId != null) {
    if (store == null || extension == null) {
      if (context.mounted) {
        showMoliSnackBar(context, '扩展不可用，无法执行该操作');
      }
      return;
    }
    await tapExtensionButton(
      context,
      store: store,
      extension: extension,
      button: ExtensionButton(
        id: buttonId,
        place: 'detail.card',
        label: action.label ?? buttonId,
      ),
      item: item,
      extra: {
        if (action.cardId != null) 'cardId': action.cardId,
        'cardType': action.cardType,
        if (action.rating != null) 'rating': action.rating,
        if (action.itemIndex != null) 'itemIndex': action.itemIndex,
      },
    );
    return;
  }
  final runtime = (store != null && extension != null)
      ? store.runtimeFor(extension)
      : null;
  await openExtensionUrl(
    context,
    ExtensionOpenUrlRequest(url: action.openUrl!),
    baseUrl: extension == null ? null : extensionBaseUrlOf(extension.config),
    cookieProvider: runtime == null
        ? null
        : (uri) => runtime.cookieHeaderForUrl(uri.toString()),
    cookieSink: runtime?.syncBrowserCookies,
  );
}

/// 详情正文里的卡片列（按钮之后、sections 之前由调用方排）。
class ExtensionDetailCards extends StatelessWidget {
  const ExtensionDetailCards({
    super.key,
    required this.cards,
    required this.onAction,
    this.imageDecrypt,
  });

  final List<ExtensionDetailCard> cards;
  final ExtensionDetailCardActionHandler onAction;

  /// 卡片内图片解密声明（条目 coverDecrypt 兜底传入）。
  final ExtensionImageDecrypt? imageDecrypt;

  @override
  Widget build(BuildContext context) {
    if (cards.isEmpty) return const SizedBox.shrink();
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        for (var i = 0; i < cards.length; i++)
          _DetailCardView(
            key: ValueKey('detail-card-${cards[i].id ?? i}'),
            card: cards[i],
            onAction: onAction,
            imageDecrypt: imageDecrypt,
          ),
      ],
    );
  }
}

const _starColor = Color(0xFFFFB020);

class _DetailCardView extends StatelessWidget {
  const _DetailCardView({
    super.key,
    required this.card,
    required this.onAction,
    this.imageDecrypt,
  });

  final ExtensionDetailCard card;
  final ExtensionDetailCardActionHandler onAction;
  final ExtensionImageDecrypt? imageDecrypt;

  void _fire(ExtensionDetailCardAction action) => unawaited(onAction(action));

  ExtensionDetailCardAction _cardAction() => ExtensionDetailCardAction(
    cardId: card.id,
    cardType: card.type,
    buttonId: card.buttonId,
    openUrl: card.openUrl,
    label: card.actionLabel,
  );

  @override
  Widget build(BuildContext context) {
    final semantic = MoliSemanticColors.of(context);
    final headerActionLabel = card.hasAction
        ? (card.actionLabel ?? (card.type == 'reviews' ? '全部书评' : null))
        : null;
    final showBottomAction =
        card.hasAction && headerActionLabel == null && card.type != 'image';
    return Container(
      margin: const EdgeInsets.only(top: 20),
      padding: const EdgeInsets.fromLTRB(16, 14, 16, 16),
      decoration: BoxDecoration(
        color: _parseColor(card.background) ?? semantic.card,
        borderRadius: card.radius != null
            ? BorderRadius.circular(card.radius!)
            : MoliRadius.mediumBorder,
        border: Border.all(color: semantic.hairline),
        boxShadow: MoliShadow.card(Theme.of(context).brightness),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          if (card.title != null ||
              card.countLabel != null ||
              headerActionLabel != null)
            Row(
              children: [
                Expanded(
                  child: Text.rich(
                    TextSpan(
                      children: [
                        TextSpan(
                          text: card.title ?? _defaultTitle(card.type),
                          style: MoliType.serif(
                            fontSize: 16,
                            fontWeight: FontWeight.w700,
                            color: _parseColor(card.color) ?? semantic.ink,
                          ),
                        ),
                        if (card.countLabel != null)
                          TextSpan(
                            text: '  ${card.countLabel}',
                            style: TextStyle(
                              fontSize: 13,
                              fontWeight: FontWeight.w600,
                              color: semantic.secondary,
                            ),
                          ),
                      ],
                    ),
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                  ),
                ),
                if (headerActionLabel != null)
                  InkWell(
                    key: ValueKey('detail-card-action-${card.id ?? card.type}'),
                    borderRadius: MoliRadius.pillBorder,
                    onTap: () => _fire(_cardAction()),
                    child: Padding(
                      padding: const EdgeInsets.symmetric(
                        horizontal: 4,
                        vertical: 4,
                      ),
                      child: Row(
                        mainAxisSize: MainAxisSize.min,
                        children: [
                          Text(
                            headerActionLabel,
                            style: TextStyle(
                              fontSize: 13,
                              fontWeight: FontWeight.w600,
                              color: semantic.secondary,
                            ),
                          ),
                          Icon(
                            Icons.chevron_right_rounded,
                            size: 18,
                            color: semantic.secondary,
                          ),
                        ],
                      ),
                    ),
                  ),
              ],
            ),
          if (card.subtitle != null) ...[
            const SizedBox(height: 6),
            Text(
              card.subtitle!,
              style: TextStyle(
                fontSize: 13,
                height: 1.5,
                color: semantic.secondary,
              ),
            ),
          ],
          const SizedBox(height: 12),
          _body(context),
          if (card.components.isNotEmpty &&
              card.type != 'components' &&
              card.type != 'custom') ...[
            const SizedBox(height: 12),
            _ComponentsView(
              components: card.components,
              card: card,
              onAction: onAction,
              imageDecrypt: imageDecrypt,
            ),
          ],
          if (showBottomAction) ...[
            const SizedBox(height: 12),
            Align(
              alignment: Alignment.centerLeft,
              child: OutlinedButton(
                key: ValueKey('detail-card-action-${card.id ?? card.type}'),
                onPressed: () => _fire(_cardAction()),
                child: Text(card.actionLabel ?? '打开'),
              ),
            ),
          ],
        ],
      ),
    );
  }

  static String _defaultTitle(String type) => switch (type) {
    'reviews' => '书评',
    'rating' => '评分',
    'stats' => '数据',
    _ => '',
  };

  Widget _body(BuildContext context) {
    switch (card.type) {
      case 'reviews':
      case 'review':
      case 'comments':
        return _ReviewsBody(
          card: card,
          onAction: onAction,
          imageDecrypt: imageDecrypt,
        );
      case 'rating':
        return _RatingBody(card: card);
      case 'image':
        return _ImageBody(
          card: card,
          onAction: onAction,
          imageDecrypt: imageDecrypt,
        );
      case 'stats':
        return _StatsGrid(items: card.items);
      case 'components':
      case 'custom':
        return _ComponentsView(
          components: card.components,
          card: card,
          onAction: onAction,
          imageDecrypt: imageDecrypt,
        );
      case 'text':
        return _TextBody(card: card);
      default:
        // 未知 type：有组件树按组件树，有条目按通用行，
        // 有正文按文本——扩展写了什么就显示什么，不丢卡。
        if (card.components.isNotEmpty) {
          return _ComponentsView(
            components: card.components,
            card: card,
            onAction: onAction,
            imageDecrypt: imageDecrypt,
          );
        }
        if (card.items.isNotEmpty) {
          return _GenericItems(
            card: card,
            onAction: onAction,
            imageDecrypt: imageDecrypt,
          );
        }
        return _TextBody(card: card);
    }
  }
}

class _Stars extends StatelessWidget {
  const _Stars({required this.value, this.size = 16});
  final double value;
  final double size;

  @override
  Widget build(BuildContext context) {
    final semantic = MoliSemanticColors.of(context);
    return Row(
      mainAxisSize: MainAxisSize.min,
      children: [
        for (var i = 1; i <= 5; i++)
          Icon(
            value >= i
                ? Icons.star_rounded
                : value >= i - 0.5
                ? Icons.star_half_rounded
                : Icons.star_border_rounded,
            size: size,
            color: value >= i - 0.5 ? _starColor : semantic.hairline,
          ),
      ],
    );
  }
}

String _ratingText(double rating) =>
    rating.toStringAsFixed(1).replaceFirst(RegExp(r'\.0$'), '');

class _ReviewsBody extends StatefulWidget {
  const _ReviewsBody({
    required this.card,
    required this.onAction,
    this.imageDecrypt,
  });
  final ExtensionDetailCard card;
  final ExtensionDetailCardActionHandler onAction;
  final ExtensionImageDecrypt? imageDecrypt;

  @override
  State<_ReviewsBody> createState() => _ReviewsBodyState();
}

class _ReviewsBodyState extends State<_ReviewsBody> {
  int _myRating = 0;

  @override
  Widget build(BuildContext context) {
    final semantic = MoliSemanticColors.of(context);
    final card = widget.card;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        // 轻点评分行：点星本地亮星；声明了 rateButtonId/
        // rateOpenUrl 时同时 emit 动作（ctx 带 rating）。
        Row(
          children: [
            Text(
              '轻点评分',
              style: TextStyle(
                fontSize: 13.5,
                fontWeight: FontWeight.w600,
                color: semantic.ink,
              ),
            ),
            const SizedBox(width: 10),
            for (var i = 1; i <= 5; i++)
              InkWell(
                key: ValueKey('detail-card-rate-$i'),
                customBorder: const CircleBorder(),
                onTap: () {
                  setState(() => _myRating = i);
                  if (card.rateButtonId != null || card.rateOpenUrl != null) {
                    unawaited(
                      widget.onAction(
                        ExtensionDetailCardAction(
                          cardId: card.id,
                          cardType: card.type,
                          buttonId: card.rateButtonId,
                          openUrl: card.rateOpenUrl,
                          label: '评分',
                          rating: i,
                        ),
                      ),
                    );
                  }
                },
                child: Padding(
                  padding: const EdgeInsets.all(2),
                  child: Icon(
                    _myRating >= i
                        ? Icons.star_rounded
                        : Icons.star_border_rounded,
                    size: 24,
                    color: _myRating >= i ? _starColor : semantic.secondary,
                  ),
                ),
              ),
            const Spacer(),
            if (card.rating != null)
              Text(
                '${_ratingText(card.rating!)}分',
                style: TextStyle(
                  fontSize: 15,
                  fontWeight: FontWeight.w700,
                  color: semantic.ink,
                ),
              ),
          ],
        ),
        const SizedBox(height: 12),
        if (card.items.isEmpty)
          Text(
            '暂无书评',
            style: TextStyle(fontSize: 13, color: semantic.secondary),
          )
        else
          SizedBox(
            height: 160,
            child: ListView.separated(
              scrollDirection: Axis.horizontal,
              itemCount: card.items.length,
              separatorBuilder: (_, _) => const SizedBox(width: 10),
              itemBuilder: (context, index) {
                final item = card.items[index];
                return _ReviewItemCard(
                  key: ValueKey('detail-card-review-$index'),
                  item: item,
                  imageDecrypt: widget.imageDecrypt,
                  onTap: (item.buttonId == null && item.openUrl == null)
                      ? null
                      : () => unawaited(
                          widget.onAction(
                            ExtensionDetailCardAction(
                              cardId: card.id,
                              cardType: card.type,
                              buttonId: item.buttonId,
                              openUrl: item.openUrl,
                              label: item.author ?? item.title,
                              itemIndex: index,
                            ),
                          ),
                        ),
                );
              },
            ),
          ),
      ],
    );
  }
}

class _ReviewItemCard extends StatelessWidget {
  const _ReviewItemCard({
    super.key,
    required this.item,
    required this.onTap,
    this.imageDecrypt,
  });
  final ExtensionDetailCardItem item;
  final VoidCallback? onTap;
  final ExtensionImageDecrypt? imageDecrypt;

  @override
  Widget build(BuildContext context) {
    final semantic = MoliSemanticColors.of(context);
    final author = item.author ?? item.title ?? '读者';
    final stars = cardStarsOf(item.rating);
    return Material(
      color: semantic.paper,
      borderRadius: BorderRadius.circular(14),
      clipBehavior: Clip.antiAlias,
      child: InkWell(
        onTap: onTap,
        child: Container(
          width: 252,
          padding: const EdgeInsets.all(12),
          decoration: BoxDecoration(
            borderRadius: BorderRadius.circular(14),
            border: Border.all(color: semantic.hairline),
          ),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Row(
                children: [
                  _Avatar(
                    url: item.avatar,
                    name: author,
                    size: 32,
                    imageDecrypt: imageDecrypt,
                  ),
                  const SizedBox(width: 8),
                  Expanded(
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Text(
                          author,
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: TextStyle(
                            fontSize: 13.5,
                            fontWeight: FontWeight.w600,
                            color: semantic.ink,
                          ),
                        ),
                        if (item.time != null || item.subtitle != null)
                          Text(
                            item.time ?? item.subtitle!,
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                            style: TextStyle(
                              fontSize: 11.5,
                              color: semantic.secondary,
                            ),
                          ),
                      ],
                    ),
                  ),
                  if (stars != null) _Stars(value: stars, size: 13),
                ],
              ),
              const SizedBox(height: 8),
              Expanded(
                child: Row(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Expanded(
                      child: Text(
                        item.text ?? '',
                        maxLines: 4,
                        overflow: TextOverflow.ellipsis,
                        style: TextStyle(
                          fontSize: 13,
                          height: 1.55,
                          color: semantic.ink,
                        ),
                      ),
                    ),
                    if (item.image != null) ...[
                      const SizedBox(width: 8),
                      ClipRRect(
                        borderRadius: BorderRadius.circular(8),
                        child: SizedBox(
                          width: 54,
                          height: 54,
                          child: ExtensionCoverImage(
                            url: item.image,
                            decrypt: imageDecrypt,
                            cacheWidth: 162,
                            cacheHeight: 162,
                            fallback: ColoredBox(color: semantic.accentSoft),
                          ),
                        ),
                      ),
                    ],
                  ],
                ),
              ),
              if (item.likesLabel != null)
                Row(
                  children: [
                    Icon(
                      Icons.thumb_up_alt_outlined,
                      size: 14,
                      color: semantic.secondary,
                    ),
                    const SizedBox(width: 4),
                    Text(
                      item.likesLabel!,
                      style: TextStyle(fontSize: 12, color: semantic.secondary),
                    ),
                  ],
                ),
            ],
          ),
        ),
      ),
    );
  }
}

class _Avatar extends StatelessWidget {
  const _Avatar({
    required this.url,
    required this.name,
    required this.size,
    this.imageDecrypt,
  });
  final String? url;
  final String name;
  final double size;
  final ExtensionImageDecrypt? imageDecrypt;

  @override
  Widget build(BuildContext context) {
    final semantic = MoliSemanticColors.of(context);
    final fallback = ColoredBox(
      color: semantic.accentSoft,
      child: Center(
        child: Text(
          name.isEmpty ? '读' : name.characters.first,
          style: TextStyle(
            fontSize: size * 0.42,
            fontWeight: FontWeight.w700,
            color: semantic.accent,
          ),
        ),
      ),
    );
    return ClipOval(
      child: SizedBox(
        width: size,
        height: size,
        child: url == null
            ? fallback
            : ExtensionCoverImage(
                url: url,
                decrypt: imageDecrypt,
                cacheWidth: (size * 3).round(),
                cacheHeight: (size * 3).round(),
                fallback: fallback,
              ),
      ),
    );
  }
}

class _RatingBody extends StatelessWidget {
  const _RatingBody({required this.card});
  final ExtensionDetailCard card;

  @override
  Widget build(BuildContext context) {
    final semantic = MoliSemanticColors.of(context);
    final rating = card.rating;
    if (rating == null) return _TextBody(card: card);
    return Row(
      crossAxisAlignment: CrossAxisAlignment.center,
      children: [
        Text(
          _ratingText(rating),
          style: MoliType.serif(
            fontSize: 36,
            fontWeight: FontWeight.w700,
            color: semantic.ink,
          ),
        ),
        const SizedBox(width: 14),
        Expanded(
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              _Stars(value: cardStarsOf(rating) ?? 0, size: 19),
              const SizedBox(height: 4),
              Text(
                [
                  if (card.countLabel != null) '${card.countLabel}人评分',
                  if (card.text != null) card.text!,
                ].join(' · '),
                maxLines: 2,
                overflow: TextOverflow.ellipsis,
                style: TextStyle(fontSize: 12.5, color: semantic.secondary),
              ),
            ],
          ),
        ),
      ],
    );
  }
}

class _TextBody extends StatelessWidget {
  const _TextBody({required this.card});
  final ExtensionDetailCard card;

  @override
  Widget build(BuildContext context) {
    final semantic = MoliSemanticColors.of(context);
    final text = card.text;
    if (text == null) return const SizedBox.shrink();
    return Text(
      text,
      style: TextStyle(fontSize: 14, height: 1.65, color: semantic.ink),
    );
  }
}

class _ImageBody extends StatelessWidget {
  const _ImageBody({
    required this.card,
    required this.onAction,
    this.imageDecrypt,
  });
  final ExtensionDetailCard card;
  final ExtensionDetailCardActionHandler onAction;
  final ExtensionImageDecrypt? imageDecrypt;

  @override
  Widget build(BuildContext context) {
    final semantic = MoliSemanticColors.of(context);
    final aspect =
        extensionNumOrNull(card.extra['aspectRatio'])?.toDouble() ?? 16 / 9;
    final image = ClipRRect(
      borderRadius: BorderRadius.circular(14),
      child: AspectRatio(
        aspectRatio: aspect.clamp(0.5, 4).toDouble(),
        child: ExtensionCoverImage(
          url: card.image,
          decrypt: imageDecrypt,
          cacheWidth: 1080,
          fallback: ColoredBox(
            color: semantic.accentSoft,
            child: Icon(
              Icons.image_outlined,
              size: 36,
              color: semantic.secondary,
            ),
          ),
        ),
      ),
    );
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        if (card.hasAction)
          InkWell(
            key: ValueKey('detail-card-action-${card.id ?? card.type}'),
            borderRadius: BorderRadius.circular(14),
            onTap: () => unawaited(
              onAction(
                ExtensionDetailCardAction(
                  cardId: card.id,
                  cardType: card.type,
                  buttonId: card.buttonId,
                  openUrl: card.openUrl,
                  label: card.actionLabel,
                ),
              ),
            ),
            child: image,
          )
        else
          image,
        if (card.text != null) ...[
          const SizedBox(height: 8),
          Text(
            card.text!,
            style: TextStyle(fontSize: 13, color: semantic.secondary),
          ),
        ],
      ],
    );
  }
}

class _StatsGrid extends StatelessWidget {
  const _StatsGrid({required this.items});
  final List<ExtensionDetailCardItem> items;

  @override
  Widget build(BuildContext context) {
    final semantic = MoliSemanticColors.of(context);
    if (items.isEmpty) return const SizedBox.shrink();
    final columns = items.length <= 2 ? items.length : 3;
    return LayoutBuilder(
      builder: (context, constraints) {
        final cellWidth = (constraints.maxWidth - (columns - 1) * 10) / columns;
        return Wrap(
          spacing: 10,
          runSpacing: 14,
          children: [
            for (final item in items)
              SizedBox(
                width: cellWidth,
                child: Column(
                  children: [
                    Text(
                      item.text ?? item.likesLabel ?? item.title ?? '',
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      textAlign: TextAlign.center,
                      style: TextStyle(
                        fontSize: 17,
                        fontWeight: FontWeight.w700,
                        color: semantic.ink,
                      ),
                    ),
                    if (item.title != null && item.text != null) ...[
                      const SizedBox(height: 3),
                      Text(
                        item.title!,
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        textAlign: TextAlign.center,
                        style: TextStyle(
                          fontSize: 12,
                          color: semantic.secondary,
                        ),
                      ),
                    ],
                  ],
                ),
              ),
          ],
        );
      },
    );
  }
}

class _GenericItems extends StatelessWidget {
  const _GenericItems({
    required this.card,
    required this.onAction,
    this.imageDecrypt,
  });
  final ExtensionDetailCard card;
  final ExtensionDetailCardActionHandler onAction;
  final ExtensionImageDecrypt? imageDecrypt;

  @override
  Widget build(BuildContext context) {
    final semantic = MoliSemanticColors.of(context);
    return Column(
      children: [
        for (var i = 0; i < card.items.length; i++) ...[
          if (i > 0) Divider(height: 17, color: semantic.hairline),
          InkWell(
            onTap:
                (card.items[i].buttonId == null &&
                    card.items[i].openUrl == null)
                ? null
                : () => unawaited(
                    onAction(
                      ExtensionDetailCardAction(
                        cardId: card.id,
                        cardType: card.type,
                        buttonId: card.items[i].buttonId,
                        openUrl: card.items[i].openUrl,
                        label: card.items[i].title ?? card.items[i].author,
                        itemIndex: i,
                      ),
                    ),
                  ),
            child: Row(
              children: [
                if (card.items[i].image != null)
                  ClipRRect(
                    borderRadius: BorderRadius.circular(8),
                    child: SizedBox(
                      width: 48,
                      height: 48,
                      child: ExtensionCoverImage(
                        url: card.items[i].image,
                        decrypt: imageDecrypt,
                        cacheWidth: 144,
                        cacheHeight: 144,
                        fallback: ColoredBox(color: semantic.accentSoft),
                      ),
                    ),
                  )
                else if (card.items[i].avatar != null)
                  _Avatar(
                    url: card.items[i].avatar,
                    name: card.items[i].author ?? '',
                    size: 40,
                    imageDecrypt: imageDecrypt,
                  ),
                if (card.items[i].image != null || card.items[i].avatar != null)
                  const SizedBox(width: 10),
                Expanded(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Text(
                        card.items[i].title ?? card.items[i].author ?? '',
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: TextStyle(
                          fontSize: 14,
                          fontWeight: FontWeight.w600,
                          color: semantic.ink,
                        ),
                      ),
                      if (card.items[i].subtitle != null ||
                          card.items[i].text != null)
                        Text(
                          card.items[i].subtitle ?? card.items[i].text!,
                          maxLines: 2,
                          overflow: TextOverflow.ellipsis,
                          style: TextStyle(
                            fontSize: 12.5,
                            height: 1.45,
                            color: semantic.secondary,
                          ),
                        ),
                    ],
                  ),
                ),
                if (cardStarsOf(card.items[i].rating) case final stars?)
                  _Stars(value: stars, size: 12),
              ],
            ),
          ),
        ],
      ],
    );
  }
}

/// 组件树：text|image|stars|chips|button|divider|progress|
/// stats|row|column|spacer，row/column 递归 children。
class _ComponentsView extends StatelessWidget {
  const _ComponentsView({
    required this.components,
    required this.card,
    required this.onAction,
    this.imageDecrypt,
  });
  final List<ExtensionDetailCardComponent> components;
  final ExtensionDetailCard card;
  final ExtensionDetailCardActionHandler onAction;
  final ExtensionImageDecrypt? imageDecrypt;

  @override
  Widget build(BuildContext context) {
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        for (var i = 0; i < components.length; i++) ...[
          if (i > 0) const SizedBox(height: 10),
          _ComponentView(
            component: components[i],
            card: card,
            onAction: onAction,
            imageDecrypt: imageDecrypt,
          ),
        ],
      ],
    );
  }
}

Color? _parseColor(String? raw) {
  if (raw == null) return null;
  var hex = raw.trim().replaceFirst('#', '');
  if (hex.length == 3) {
    hex = hex.split('').map((c) => '$c$c').join();
  }
  if (hex.length == 6) hex = 'FF$hex';
  if (hex.length != 8) return null;
  final value = int.tryParse(hex, radix: 16);
  return value == null ? null : Color(value);
}

TextAlign _alignOf(String? align) => switch (align) {
  'center' => TextAlign.center,
  'right' || 'end' => TextAlign.right,
  _ => TextAlign.left,
};

Alignment _alignmentOf(String? align) => switch (align) {
  'center' => Alignment.center,
  'right' || 'end' => Alignment.centerRight,
  _ => Alignment.centerLeft,
};

class _ComponentView extends StatelessWidget {
  const _ComponentView({
    required this.component,
    required this.card,
    required this.onAction,
    this.imageDecrypt,
  });
  final ExtensionDetailCardComponent component;
  final ExtensionDetailCard card;
  final ExtensionDetailCardActionHandler onAction;
  final ExtensionImageDecrypt? imageDecrypt;

  void _fire() {
    if (component.buttonId == null && component.openUrl == null) return;
    unawaited(
      onAction(
        ExtensionDetailCardAction(
          cardId: card.id,
          cardType: card.type,
          buttonId: component.buttonId,
          openUrl: component.openUrl,
          label: component.actionLabel ?? component.label ?? component.text,
        ),
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final semantic = MoliSemanticColors.of(context);
    final c = component;
    switch (c.type) {
      case 'text':
      case 'heading':
      case 'title':
        final text = c.text ?? c.title ?? c.label ?? c.value ?? '';
        if (text.isEmpty) return const SizedBox.shrink();
        final heading = c.type != 'text';
        return Text(
          text,
          textAlign: _alignOf(c.align),
          style: TextStyle(
            fontSize: (c.fontSize ?? (heading ? 16 : 14)).clamp(10, 30),
            fontWeight: (c.bold ?? heading) ? FontWeight.w700 : FontWeight.w400,
            height: 1.6,
            color: _parseColor(c.color) ?? semantic.ink,
          ),
        );
      case 'image':
      case 'avatar':
        final size = c.height?.clamp(24, 480).toDouble();
        Widget image = ClipRRect(
          borderRadius: BorderRadius.circular(c.type == 'avatar' ? 999 : 12),
          child: ExtensionCoverImage(
            url: c.image,
            decrypt: imageDecrypt,
            cacheWidth: 1080,
            fallback: ColoredBox(
              color: semantic.accentSoft,
              child: Icon(
                Icons.image_outlined,
                size: 28,
                color: semantic.secondary,
              ),
            ),
          ),
        );
        image = size != null
            ? SizedBox(
                height: size,
                width: c.type == 'avatar' ? size : double.infinity,
                child: image,
              )
            : AspectRatio(
                aspectRatio: (c.aspectRatio ?? 16 / 9).clamp(0.4, 4),
                child: image,
              );
        if (c.buttonId == null && c.openUrl == null) return image;
        return InkWell(
          borderRadius: BorderRadius.circular(12),
          onTap: _fire,
          child: image,
        );
      case 'stars':
      case 'rating':
        final stars = cardStarsOf(c.rating) ?? 0;
        return Align(
          alignment: _alignmentOf(c.align),
          child: Row(
            mainAxisSize: MainAxisSize.min,
            children: [
              _Stars(value: stars, size: (c.fontSize ?? 18).clamp(12, 32)),
              if (c.rating != null) ...[
                const SizedBox(width: 8),
                Text(
                  c.label ?? _ratingText(c.rating!),
                  style: TextStyle(
                    fontSize: 14,
                    fontWeight: FontWeight.w700,
                    color: semantic.ink,
                  ),
                ),
              ],
              if (c.subtitle != null) ...[
                const SizedBox(width: 6),
                Text(
                  c.subtitle!,
                  style: TextStyle(fontSize: 12.5, color: semantic.secondary),
                ),
              ],
            ],
          ),
        );
      case 'chips':
      case 'tags':
        if (c.chips.isEmpty) return const SizedBox.shrink();
        return Wrap(
          alignment: c.align == 'center'
              ? WrapAlignment.center
              : c.align == 'right'
              ? WrapAlignment.end
              : WrapAlignment.start,
          spacing: 8,
          runSpacing: 8,
          children: [
            for (final chip in c.chips)
              Container(
                padding: const EdgeInsets.symmetric(
                  horizontal: 11,
                  vertical: 5,
                ),
                decoration: BoxDecoration(
                  color: semantic.accentSoft,
                  borderRadius: MoliRadius.pillBorder,
                ),
                child: Text(
                  chip,
                  style: TextStyle(
                    fontSize: 12.5,
                    fontWeight: FontWeight.w600,
                    color: semantic.accent,
                  ),
                ),
              ),
          ],
        );
      case 'button':
        final label = c.actionLabel ?? c.label ?? c.text ?? c.title ?? '打开';
        final enabled = c.buttonId != null || c.openUrl != null;
        return Align(
          alignment: _alignmentOf(c.align),
          child: OutlinedButton(
            key: ValueKey('detail-card-component-button-$label'),
            onPressed: enabled ? _fire : null,
            child: Text(label),
          ),
        );
      case 'divider':
        return Divider(height: 1, color: semantic.hairline);
      case 'progress':
        final percent = ((c.progress ?? 0) * 100).round();
        return Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            if (c.label != null || c.title != null || c.value != null)
              Row(
                children: [
                  Expanded(
                    child: Text(
                      c.label ?? c.title ?? '',
                      style: TextStyle(
                        fontSize: 13,
                        fontWeight: FontWeight.w600,
                        color: semantic.ink,
                      ),
                    ),
                  ),
                  Text(
                    c.value ?? '$percent%',
                    style: TextStyle(fontSize: 12.5, color: semantic.secondary),
                  ),
                ],
              ),
            const SizedBox(height: 6),
            ClipRRect(
              borderRadius: MoliRadius.pillBorder,
              child: LinearProgressIndicator(
                value: c.progress ?? 0,
                minHeight: 6,
                backgroundColor: semantic.accentSoft,
                valueColor: AlwaysStoppedAnimation(
                  _parseColor(c.color) ?? semantic.accent,
                ),
              ),
            ),
            if (c.subtitle != null) ...[
              const SizedBox(height: 5),
              Text(
                c.subtitle!,
                style: TextStyle(fontSize: 12, color: semantic.secondary),
              ),
            ],
          ],
        );
      case 'stats':
        return _StatsGrid(items: c.stats);
      case 'row':
        if (c.children.isEmpty) return const SizedBox.shrink();
        return Row(
          crossAxisAlignment: CrossAxisAlignment.center,
          children: [
            for (var i = 0; i < c.children.length; i++) ...[
              if (i > 0) const SizedBox(width: 10),
              Expanded(
                flex:
                    extensionNumOrNull(c.children[i].extra['flex'])
                        ?.toInt()
                        .clamp(1, 12) ??
                    1,
                child: _ComponentView(
                  component: c.children[i],
                  card: card,
                  onAction: onAction,
                  imageDecrypt: imageDecrypt,
                ),
              ),
            ],
          ],
        );
      case 'spacer':
        return SizedBox(height: (c.height ?? 12).clamp(0, 120).toDouble());
      case 'column':
      case 'group':
      default:
        if (c.children.isEmpty) return const SizedBox.shrink();
        return _ComponentsView(
          components: c.children,
          card: card,
          onAction: onAction,
          imageDecrypt: imageDecrypt,
        );
    }
  }
}
