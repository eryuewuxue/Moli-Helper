import 'dart:convert';
import 'dart:typed_data';
import 'dart:ui' as ui;

import 'package:file_selector/file_selector.dart';
import 'package:flutter/material.dart';

import '../../data/library_repository.dart';

/// Reader profile shown on the statistics page: nickname + avatar,
/// stored in `app_settings` via the repository (no schema change).
/// The avatar is either one of the built-in drawn presets or a
/// user-picked photo kept as a small base64 PNG (resized to at
/// most [maxAvatarEdge] px) so a gallery photo cannot bloat the
/// settings table.
const statsProfileNameKey = 'stats_profile_name';
const statsProfileAvatarKey = 'stats_profile_avatar';
const statsProfileAvatarImageKey = 'stats_profile_avatar_image';

const statsProfileDefaultName = '用户';
const statsProfileDefaultAvatarId = 'jasmine';

const int maxAvatarPickBytes = 12 * 1024 * 1024;
const int maxAvatarEdge = 512;

/// Stored base64 cap (~300 KB of PNG). Photos that stay bigger
/// after the 512px resize are retried at 256px, then refused.
const int maxAvatarStoredChars = 400 * 1024;

class StatsAvatarPreset {
  const StatsAvatarPreset({
    required this.id,
    required this.label,
    required this.icon,
    required this.start,
    required this.end,
  });

  final String id;
  final String label;
  final IconData icon;
  final Color start;
  final Color end;
}

/// Built-in avatars: gradient disc + white glyph, drawn in code —
/// no image assets. Ids are persisted, never rename them.
const statsAvatarPresets = <StatsAvatarPreset>[
  StatsAvatarPreset(
    id: 'jasmine',
    label: '茉莉',
    icon: Icons.local_florist_rounded,
    start: Color(0xFF7FB069),
    end: Color(0xFF386641),
  ),
  StatsAvatarPreset(
    id: 'book',
    label: '书本',
    icon: Icons.menu_book_rounded,
    start: Color(0xFF4A90D9),
    end: Color(0xFF1D4E89),
  ),
  StatsAvatarPreset(
    id: 'moon',
    label: '月亮',
    icon: Icons.nightlight_round,
    start: Color(0xFF5B5BD6),
    end: Color(0xFF2B2B6B),
  ),
  StatsAvatarPreset(
    id: 'cat',
    label: '猫',
    icon: Icons.pets_rounded,
    start: Color(0xFFF2A65A),
    end: Color(0xFFC75146),
  ),
  StatsAvatarPreset(
    id: 'star',
    label: '星星',
    icon: Icons.star_rounded,
    start: Color(0xFFF6C453),
    end: Color(0xFFE08A00),
  ),
  StatsAvatarPreset(
    id: 'wave',
    label: '海浪',
    icon: Icons.waves_rounded,
    start: Color(0xFF38B2AC),
    end: Color(0xFF1A6B6B),
  ),
  StatsAvatarPreset(
    id: 'tea',
    label: '茶',
    icon: Icons.emoji_food_beverage_rounded,
    start: Color(0xFFB08968),
    end: Color(0xFF6F4E37),
  ),
  StatsAvatarPreset(
    id: 'rocket',
    label: '火箭',
    icon: Icons.rocket_launch_rounded,
    start: Color(0xFFEF476F),
    end: Color(0xFF9D2C54),
  ),
];

StatsAvatarPreset statsAvatarPresetById(String? id) =>
    statsAvatarPresets.firstWhere(
      (preset) => preset.id == id,
      orElse: () => statsAvatarPresets.first,
    );

class StatsProfile {
  const StatsProfile({
    this.name = statsProfileDefaultName,
    this.avatarId = statsProfileDefaultAvatarId,
    this.avatarImageBase64,
  });

  final String name;
  final String avatarId;

  /// Base64 PNG of the user-picked photo; null = use the preset.
  final String? avatarImageBase64;

  bool get hasCustomImage =>
      avatarImageBase64 != null && avatarImageBase64!.isNotEmpty;

  Uint8List? get avatarImageBytes => _decodeAvatarImage(avatarImageBase64);

  /// Stable [ImageProvider] for the custom photo: the same
  /// instance is returned while the stored image is unchanged,
  /// so Flutter's image cache hits and the avatar does not
  /// re-decode (and flash) on every rebuild or page switch.
  ImageProvider? get avatarImageProvider =>
      _avatarImageProvider(avatarImageBase64);

  StatsProfile copyWith({
    String? name,
    String? avatarId,
    String? avatarImageBase64,
    bool clearImage = false,
  }) {
    return StatsProfile(
      name: name ?? this.name,
      avatarId: avatarId ?? this.avatarId,
      avatarImageBase64: clearImage
          ? null
          : (avatarImageBase64 ?? this.avatarImageBase64),
    );
  }
}

/// Single-entry decode cache for the custom avatar. Decoding
/// the base64 on every build produced a fresh byte list each
/// time, so [MemoryImage] never hit the image cache and the
/// avatar re-decoded (flashing) on every rebuild/page switch.
String? _avatarCacheKey;
Uint8List? _avatarCacheBytes;
MemoryImage? _avatarCacheProvider;
bool _avatarCacheCorrupt = false;

Uint8List? _decodeAvatarImage(String? base64) {
  if (base64 == null || base64.isEmpty) return null;
  if (base64 == _avatarCacheKey) {
    return _avatarCacheCorrupt ? null : _avatarCacheBytes;
  }
  _avatarCacheKey = base64;
  _avatarCacheProvider = null;
  try {
    _avatarCacheBytes = base64Decode(base64);
    _avatarCacheCorrupt = false;
  } catch (_) {
    _avatarCacheBytes = null;
    _avatarCacheCorrupt = true; // corrupt value falls back to preset
  }
  return _avatarCacheBytes;
}

MemoryImage? _avatarImageProvider(String? base64) {
  final bytes = _decodeAvatarImage(base64);
  if (bytes == null) return null;
  return _avatarCacheProvider ??= MemoryImage(bytes);
}

/// Last loaded/saved profile, so re-entering the stats page
/// paints the real nickname/avatar on the first frame instead
/// of flashing the default profile while settings load.
StatsProfile? _cachedProfile;
StatsProfile? get cachedStatsProfile => _cachedProfile;

@visibleForTesting
void debugResetStatsProfileCache() {
  _cachedProfile = null;
  _avatarCacheKey = null;
  _avatarCacheBytes = null;
  _avatarCacheProvider = null;
  _avatarCacheCorrupt = false;
}

Future<StatsProfile> loadStatsProfile(LibraryRepository repository) async {
  final name = await repository.getSetting(statsProfileNameKey);
  final avatarId = await repository.getSetting(statsProfileAvatarKey);
  final image = await repository.getSetting(statsProfileAvatarImageKey);
  final cleanName = name?.trim() ?? '';
  final profile = StatsProfile(
    name: cleanName.isEmpty ? statsProfileDefaultName : cleanName,
    avatarId: statsAvatarPresetById(avatarId).id,
    avatarImageBase64: (image == null || image.isEmpty) ? null : image,
  );
  _cachedProfile = profile;
  return profile;
}

Future<void> saveStatsProfile(
  LibraryRepository repository,
  StatsProfile profile,
) async {
  _cachedProfile = profile;
  await repository.setSetting(statsProfileNameKey, profile.name);
  await repository.setSetting(statsProfileAvatarKey, profile.avatarId);
  await repository.setSetting(
    statsProfileAvatarImageKey,
    profile.avatarImageBase64 ?? '',
  );
}

/// Circular avatar: the custom photo when set, else the preset's
/// gradient + glyph.
class StatsAvatar extends StatelessWidget {
  const StatsAvatar({super.key, required this.profile, this.size = 64});

  final StatsProfile profile;
  final double size;

  @override
  Widget build(BuildContext context) {
    final provider = profile.avatarImageProvider;
    if (provider != null) {
      return ClipOval(
        child: Image(
          image: provider,
          width: size,
          height: size,
          fit: BoxFit.cover,
          // Keep the current frame while a changed avatar
          // decodes, instead of flashing blank/preset.
          gaplessPlayback: true,
          errorBuilder: (_, _, _) => _presetDisc(),
        ),
      );
    }
    return _presetDisc();
  }

  Widget _presetDisc() {
    final preset = statsAvatarPresetById(profile.avatarId);
    return Container(
      width: size,
      height: size,
      decoration: BoxDecoration(
        shape: BoxShape.circle,
        gradient: LinearGradient(
          begin: Alignment.topLeft,
          end: Alignment.bottomRight,
          colors: [preset.start, preset.end],
        ),
      ),
      child: Icon(preset.icon, size: size * 0.52, color: Colors.white),
    );
  }
}

class AvatarPickException implements Exception {
  const AvatarPickException(this.message);
  final String message;
  @override
  String toString() => message;
}

/// Picks a photo through the existing file_selector dependency
/// (same channel as cover picking; on Android this opens the
/// system photo/document picker), resizes it to at most
/// [maxAvatarEdge] px and returns base64 PNG for settings
/// storage. Null = user cancelled.
Future<String?> pickAvatarImageBase64() async {
  final file = await openFile(
    acceptedTypeGroups: const [
      XTypeGroup(
        label: '头像图片',
        extensions: [
          'jpg',
          'jpeg',
          'png',
          'webp',
          'gif',
          'bmp',
          'avif',
          'heic',
          'heif',
        ],
        mimeTypes: [
          'image/jpeg',
          'image/png',
          'image/webp',
          'image/gif',
          'image/bmp',
          'image/avif',
          'image/heic',
          'image/heif',
        ],
      ),
    ],
  );
  if (file == null) return null;
  final length = await file.length();
  if (length > maxAvatarPickBytes) {
    throw const AvatarPickException('这张图片太大了，请选择 12MB 以内的图片作为头像。');
  }
  final bytes = await file.readAsBytes();
  if (bytes.isEmpty || bytes.length > maxAvatarPickBytes) {
    throw const AvatarPickException('这张图片无法读取，请换一张试试。');
  }
  return encodeAvatarImageBase64(bytes);
}

/// Decodes [bytes], scales the long edge to at most
/// [maxAvatarEdge] px and re-encodes as PNG base64, shrinking
/// further when the stored form would exceed the cap.
Future<String> encodeAvatarImageBase64(Uint8List bytes) async {
  for (final edge in const [maxAvatarEdge, 256, 128]) {
    final png = await _resizeToPng(bytes, edge);
    if (png == null) {
      throw const AvatarPickException('这张图片无法读取，可能已损坏，换一张试试。');
    }
    final encoded = base64Encode(png);
    if (encoded.length <= maxAvatarStoredChars) return encoded;
  }
  throw const AvatarPickException('这张图片处理后仍然太大，请换一张试试。');
}

Future<Uint8List?> _resizeToPng(Uint8List bytes, int maxEdge) async {
  ui.Codec? codec;
  ui.Image? image;
  try {
    codec = await ui.instantiateImageCodec(bytes);
    final frame = await codec.getNextFrame();
    image = frame.image;
    final width = image.width;
    final height = image.height;
    final scale = maxEdge / (width > height ? width : height);
    if (scale < 1) {
      image.dispose();
      image = null;
      codec.dispose();
      codec = await ui.instantiateImageCodec(
        bytes,
        targetWidth: (width * scale).round().clamp(1, maxEdge),
        targetHeight: (height * scale).round().clamp(1, maxEdge),
      );
      image = (await codec.getNextFrame()).image;
    }
    final data = await image.toByteData(format: ui.ImageByteFormat.png);
    return data?.buffer.asUint8List();
  } catch (_) {
    return null;
  } finally {
    image?.dispose();
    codec?.dispose();
  }
}
