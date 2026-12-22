/// Audio container formats playable by the bundled Media3 1.4.1 extractors.
///
/// Keep in sync with the format matrix in `后续功能详细计划-2026-12-22.md` §1.2:
/// `.ape`, `.wma`, `.aiff` and friends are intentionally rejected.
const Set<String> kSupportedAudioExtensions = <String>{
  'mp3',
  'flac',
  'm4a',
  'mp4',
  'm4b',
  'aac',
  'ogg',
  'oga',
  'opus',
  'wav',
};

/// Normalizes the extension of [fileNameOrExt] (a file name or a bare
/// extension with or without a leading dot, e.g. `Title.MP3`, `.OGA`, `oga`)
/// to the lowercase container extension used for stored files.
///
/// `oga` is mapped to the Media3-friendly `ogg`; any other extension present
/// after a dot is returned lowercased without the dot. A dotless token only
/// counts as an extension when it is a whitelisted one (`mp3` → `mp3`, `oga` →
/// `ogg`); otherwise the input has no extension and `''` is returned.
String canonicalAudioExtension(String fileNameOrExt) {
  final extension = _rawExtension(fileNameOrExt);
  if (extension.isEmpty) return '';
  return extension == 'oga' ? 'ogg' : extension;
}

/// Whether [fileName] has an extension in [kSupportedAudioExtensions] after
/// canonicalization. Dotless names never count, even if they spell `mp3`.
bool isSupportedAudioName(String fileName) {
  final value = _basename(fileName);
  final dot = value.lastIndexOf('.');
  if (dot < 0) return false;
  final extension = canonicalAudioExtension(value.substring(dot));
  return kSupportedAudioExtensions.contains(extension);
}

/// Lowercase canonical extension used in user-facing prompts (e.g. `ape`).
String displayExtension(String fileName) => canonicalAudioExtension(fileName);

String _basename(String fileNameOrExt) {
  var value = fileNameOrExt.trim().toLowerCase();
  if (value.isEmpty) return '';
  // Accept both POSIX and Windows separators so callers may pass paths.
  value = value.replaceAll('\\', '/');
  final slash = value.lastIndexOf('/');
  if (slash >= 0) value = value.substring(slash + 1);
  return value.trim();
}

String _rawExtension(String fileNameOrExt) {
  final value = _basename(fileNameOrExt);
  if (value.isEmpty) return '';
  final dot = value.lastIndexOf('.');
  if (dot < 0) {
    // Dotless token: a bare whitelisted extension (or alias) is accepted;
    // anything else is a file name without an extension.
    return kSupportedAudioExtensions.contains(value) ? value : '';
  }
  final extension = value.substring(dot + 1).trim();
  if (extension.isEmpty) return '';
  return extension;
}
