import 'dart:io';

import 'models.dart';

/// Canonicalizes a platform identifier (e.g. `macos`/`osx` -> `darwin`).
String normalizePlatform(String value) {
  switch (value.trim().toLowerCase()) {
    case 'macos':
    case 'osx':
    case 'mac':
    case 'darwin':
      return 'darwin';
    case 'win32':
    case 'win64':
    case 'win':
    case 'windows':
      return 'windows';
    case 'linux':
      return 'linux';
    case 'ios':
      return 'ios';
    case 'android':
      return 'android';
    default:
      return value.trim().toLowerCase();
  }
}

/// Canonicalizes an architecture identifier (e.g. `arm64` -> `aarch64`).
String normalizeArch(String value) {
  switch (value.trim().toLowerCase()) {
    case 'arm64':
    case 'arm64e':
    case 'aarch64':
      return 'aarch64';
    case 'amd64':
    case 'x64':
    case 'x86-64':
    case 'x86_64':
      return 'x86_64';
    case 'ia32':
    case 'i386':
    case 'i686':
    case '386':
    case 'x86':
      return 'x86';
    case 'arm':
    case 'armv7l':
    case 'armv7':
      return 'armv7';
    case 'universal':
      return 'universal';
    default:
      return value.trim().toLowerCase();
  }
}

/// Returns true for `https:` URLs without embedded credentials, or loopback `http:`.
bool isTrustedUrl(String rawUrl) {
  final trimmed = rawUrl.trim();
  if (trimmed.isEmpty) return false;
  final uri = Uri.tryParse(trimmed);
  if (uri == null || !uri.hasScheme || uri.host.isEmpty) return false;
  if (uri.userInfo.isNotEmpty) return false;
  final scheme = uri.scheme.toLowerCase();
  if (scheme == 'https') return true;
  if (scheme == 'http') {
    final host = uri.host.toLowerCase();
    return host == 'localhost' || host == '127.0.0.1' || host == '::1' || host == '[::1]';
  }
  return false;
}

/// Selects the best full asset matching [platform] and [arch], preferring `main` then `cli`.
ThoonAsset? selectAsset(List<ThoonAsset> assets, String platform, String arch) {
  final targetPlatform = normalizePlatform(platform);
  final targetArch = normalizeArch(arch);

  ThoonAsset? pick(String component) {
    ThoonAsset? universalFallback;
    for (final a in assets) {
      if (a.kind != 'full' || a.component != component) continue;
      final ap = normalizePlatform(a.platform);
      if (ap != targetPlatform && ap != 'any') continue;
      final aa = normalizeArch(a.arch);
      if (aa == targetArch) return a;
      if (aa == 'universal' && universalFallback == null) {
        universalFallback = a;
      }
    }
    return universalFallback;
  }

  return pick('main') ?? pick('cli');
}

String detectPlatform() {
  if (Platform.isMacOS) return 'darwin';
  if (Platform.isWindows) return 'windows';
  if (Platform.isLinux) return 'linux';
  if (Platform.isAndroid) return 'android';
  if (Platform.isIOS) return 'ios';
  return 'any';
}

/// Parses the quoted `on "<os>_<arch>"` suffix of [Platform.version].
String detectArch() {
  final match = RegExp(r'on\s+"[^"_]+_([^"]+)"', caseSensitive: false)
      .firstMatch(Platform.version);
  if (match != null) {
    final parsed = match.group(1);
    if (parsed != null && parsed.isNotEmpty) {
      return normalizeArch(parsed);
    }
  }
  return 'universal';
}
