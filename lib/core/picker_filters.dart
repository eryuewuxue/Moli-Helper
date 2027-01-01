import 'package:file_selector/file_selector.dart';

/// File-picker type groups shared by every import entry.
///
/// Android root cause for "folders look empty": file_selector_android
/// converts `extensions` to MIME types via MimeTypeMap and passes them
/// as EXTRA_MIME_TYPES, so DocumentsUI hides/greys every file whose
/// provider-reported MIME differs. That mismatch is routine on
/// ColorOS and third-party file managers: .js reports
/// text/javascript or application/octet-stream (MimeTypeMap says
/// application/x-javascript), .json reports text/plain, fonts report
/// application/x-font-* or octet-stream, .epub reports octet-stream.
/// The folder then renders empty even though the files are there.
///
/// Fix: keep `extensions` for desktop/iOS filtering, but on Android
/// widen the MIME filter to `*/*` (images: `image/*`) so every file
/// is visible/selectable, and validate the picked file afterwards
/// (extension/content sniffing at each call site, with a clear
/// user-facing error). The native book picker already uses `*/*`.
const pickerMimeAll = '*/*';

const bookPickerGroup = XTypeGroup(
  label: '本地文件',
  extensions: [
    'txt',
    'epub',
    'md',
    'markdown',
    'mobi',
    'azw3',
    'mp3',
    'm4a',
    'm4b',
    'aac',
    'ogg',
    'opus',
    'flac',
    'wav',
    'mp4',
    'm4v',
    'webm',
    'mkv',
    'mov',
    'ts',
    '3gp',
    'cbz',
    'zip',
    'jpg',
    'jpeg',
    'png',
    'webp',
    'gif',
    'bmp',
    'avif',
  ],
  mimeTypes: [pickerMimeAll],
  uniformTypeIdentifiers: ['public.plain-text', 'org.idpf.epub-container'],
);

const backupPickerGroup = XTypeGroup(
  label: '茉莉备份',
  extensions: ['zip', 'json'],
  mimeTypes: [pickerMimeAll],
  uniformTypeIdentifiers: ['public.zip-archive', 'public.json'],
);

const readerLayoutPackPickerGroup = XTypeGroup(
  label: '茉莉排版背景',
  extensions: ['zip'],
  mimeTypes: [pickerMimeAll],
  uniformTypeIdentifiers: ['public.zip-archive'],
);

const extensionPickerGroup = XTypeGroup(
  label: 'JS 扩展',
  extensions: ['js', 'mjs', 'javascript', 'txt'],
  mimeTypes: [pickerMimeAll],
);

const fontPickerGroup = XTypeGroup(
  label: '字体文件',
  extensions: ['ttf', 'otf', 'ttc', 'woff', 'woff2'],
  mimeTypes: [pickerMimeAll],
);

const imagePickerExtensions = [
  'jpg',
  'jpeg',
  'png',
  'webp',
  'gif',
  'bmp',
  'avif',
  'heic',
  'heif',
];

/// Images keep an image-only filter, but as a wildcard: exact MIME
/// lists hid heic/avif/bmp files whose provider MIME differed.
XTypeGroup imagePickerGroup(String label) => XTypeGroup(
  label: label,
  extensions: imagePickerExtensions,
  mimeTypes: const ['image/*'],
);
