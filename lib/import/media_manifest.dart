import 'dart:convert';

/// The `.apkg` media manifest: the classic JSON file named `media`
/// inside the package, mapping a numeric index (as a string) to the
/// media filename stored under that number in the ZIP.
///
/// Newer packages may carry the manifest differently; a manifest that
/// is present but not valid JSON is a [FormatException], which the
/// importer converts to an import error: the import must fail
/// clearly rather than import cards whose media silently vanished.
class MediaManifest {
  MediaManifest(this.entries);

  /// Parses the manifest JSON text. Keys must be numeric strings;
  /// a non-numeric key or a non-string value is an import error.
  factory MediaManifest.fromJson(String text) {
    Object? decoded;
    try {
      decoded = jsonDecode(text);
    } on FormatException catch (e) {
      throw FormatException('Media manifest is not valid JSON: $e');
    }
    if (decoded is! Map<String, dynamic>) {
      throw const FormatException(
          'Media manifest is not a JSON object.');
    }
    final entries = <int, String>{};
    for (final entry in decoded.entries) {
      final index = int.tryParse(entry.key);
      final filename = entry.value;
      if (index == null || filename is! String) {
        throw FormatException(
            'Media manifest has a bad entry: ${entry.key} -> $filename');
      }
      entries[index] = filename;
    }
    return MediaManifest(entries);
  }

  /// Index (ZIP entry name) -> filename.
  final Map<int, String> entries;

  bool get isEmpty => entries.isEmpty;

  int get length => entries.length;
}

/// Media kind by filename extension, used for [ImportReport]
/// mediaAudio/mediaImages counts. Anything else counts as neither
/// (it is still imported as a media file).
enum MediaKind { audio, image, other }

MediaKind classifyMedia(String filename) {
  final dot = filename.lastIndexOf('.');
  final ext = dot < 0 ? '' : filename.substring(dot + 1).toLowerCase();
  if (_audioExtensions.contains(ext)) return MediaKind.audio;
  if (_imageExtensions.contains(ext)) return MediaKind.image;
  return MediaKind.other;
}

const _audioExtensions = {
  'mp3',
  'ogg',
  'oga',
  'wav',
  'm4a',
  'opus',
  'flac',
  'aac',
  'wma',
  'aif',
  'aiff',
};

const _imageExtensions = {
  'jpg',
  'jpeg',
  'png',
  'gif',
  'webp',
  'svg',
  'bmp',
  'tif',
  'tiff',
  'avif',
};
