/// Minimal zero-dependency Thoon client for Dart and Flutter apps.
/// Supports Flutter `auto_updater` and `upgrader` appcast URLs, `generic.json`
/// update checks, `boot-ok`, and Crash Guard reporting using `dart:io` only.
library thoon;

import 'dart:convert';
import 'dart:io';

const String defaultBaseUrl = 'https://api.thoon.dev';

class ThoonException implements Exception {
  final String message;
  final int? statusCode;

  const ThoonException(this.message, {this.statusCode});

  @override
  String toString() =>
      statusCode == null ? 'ThoonException: $message' : 'ThoonException($statusCode): $message';
}

class ThoonOptions {
  final String org;
  final String project;
  final String channel;
  final String currentVersion;
  final String? platform;
  final String? arch;
  final String? deviceId;
  final String? licenseKey;
  final String baseUrl;
  final String? feedBaseUrl;

  const ThoonOptions({
    required this.org,
    required this.project,
    this.channel = 'stable',
    required this.currentVersion,
    this.platform,
    this.arch,
    this.deviceId,
    this.licenseKey,
    this.baseUrl = defaultBaseUrl,
    this.feedBaseUrl,
  });
}

class ThoonAsset {
  final String platform;
  final String arch;
  final String kind;
  final String component;
  final String fileName;
  final String sha256;
  final String url;

  const ThoonAsset({
    required this.platform,
    required this.arch,
    required this.kind,
    required this.component,
    required this.fileName,
    required this.sha256,
    required this.url,
  });

  factory ThoonAsset.fromJson(Map<String, dynamic> json) => ThoonAsset(
        platform: (json['platform'] as String?) ?? 'any',
        arch: (json['arch'] as String?) ?? 'universal',
        kind: (json['kind'] as String?) ?? 'full',
        component: (json['component'] as String?) ?? 'main',
        fileName: (json['fileName'] as String?) ?? '',
        sha256: (json['sha256'] as String?) ?? '',
        url: (json['url'] as String?) ?? '',
      );
}

class ThoonRelease {
  final String version;
  final String notes;
  final List<ThoonAsset> assets;

  const ThoonRelease({
    required this.version,
    required this.notes,
    required this.assets,
  });

  factory ThoonRelease.fromJson(Map<String, dynamic> json) {
    final rawAssets = (json['assets'] as List<dynamic>?) ?? const [];
    return ThoonRelease(
      version: json['version'] as String,
      notes: (json['notes'] as String?) ?? '',
      assets: rawAssets
          .whereType<Map<String, dynamic>>()
          .map(ThoonAsset.fromJson)
          .toList(growable: false),
    );
  }
}

class ThoonSkew {
  final String minVersion;
  final String? status;

  const ThoonSkew({required this.minVersion, this.status});
}

class ThoonUpdateResult {
  /// One of `'available'`, `'current'`, or `'manual_update_required'`.
  final String status;
  final ThoonRelease? release;
  final ThoonAsset? asset;
  final ThoonSkew? skew;

  const ThoonUpdateResult({
    required this.status,
    this.release,
    this.asset,
    this.skew,
  });
}

class ThoonCrashReport {
  final String errorType;
  final String message;
  final String signature;

  const ThoonCrashReport({
    required this.errorType,
    required this.message,
    required this.signature,
  });
}

class ThoonClient {
  static const Duration _defaultTimeout = Duration(seconds: 10);

  final ThoonOptions options;
  final HttpClient _http;
  final bool _ownsHttp;
  final Duration _timeout;
  final String _baseUrl;
  final String? _feedBaseUrl;
  final String _channel;
  final String _platform;
  final String _arch;

  ThoonClient(
    this.options, {
    HttpClient? httpClient,
    Duration timeout = _defaultTimeout,
  })  : _http = httpClient ?? HttpClient(),
        _ownsHttp = httpClient == null,
        _timeout = timeout,
        _baseUrl = _trimTrailingSlash(options.baseUrl),
        _feedBaseUrl =
            options.feedBaseUrl == null ? null : _trimTrailingSlash(options.feedBaseUrl!),
        _channel = options.channel.trim().isEmpty ? 'stable' : options.channel.trim(),
        _platform = options.platform == null
            ? _detectPlatform()
            : _normalizePlatform(options.platform!),
        _arch = options.arch == null ? _detectArch() : _normalizeArch(options.arch!) {
    if (options.org.trim().isEmpty || options.project.trim().isEmpty) {
      throw ArgumentError('org and project are required');
    }
    if (_ownsHttp) {
      _http.connectionTimeout = const Duration(seconds: 10);
    }
  }

  /// Returns the Sparkle/WinSparkle appcast XML URL for Flutter `auto_updater` and `upgrader`.
  String appcastUrl({String? channel, String? platform}) {
    final target = _normalizePlatform(platform ?? _platform);
    final file = target == 'windows' ? 'appcast-windows.xml' : 'appcast.xml';
    return '${_feedBase(channel)}/$file';
  }

  /// Returns the Thoon `generic.json` manifest URL.
  String genericManifestUrl({String? channel, bool includeQuery = false}) {
    final base = '${_feedBase(channel)}/generic.json';
    if (!includeQuery) return base;
    final query = Uri(queryParameters: {
      'platform': _platform,
      'arch': _arch,
      'currentVersion': options.currentVersion,
    }).query;
    return '$base?$query';
  }

  /// Checks `generic.json` for updates and reads skew headers.
  Future<ThoonUpdateResult> checkUpdate({String? channel}) async {
    final uri = Uri.parse(genericManifestUrl(channel: channel, includeQuery: true));
    final req = await _http.getUrl(uri).timeout(_timeout);
    _applyHeaders(req, includeLicense: true);
    final res = await req.close().timeout(_timeout);
    final body = await utf8.decoder.bind(res).join().timeout(_timeout);
    final skew = _readSkew(res.headers);

    if (res.statusCode == HttpStatus.noContent) {
      return ThoonUpdateResult(status: 'current', skew: skew);
    }
    if (res.statusCode == HttpStatus.upgradeRequired) {
      return ThoonUpdateResult(status: 'manual_update_required', skew: skew);
    }
    if (res.statusCode < 200 || res.statusCode >= 300) {
      throw ThoonException('Update check failed: $body', statusCode: res.statusCode);
    }

    final decoded = jsonDecode(body) as Map<String, dynamic>;
    final release = ThoonRelease.fromJson(decoded);
    final asset = selectAsset(release.assets, _platform, _arch);
    return ThoonUpdateResult(
      status: 'available',
      release: release,
      asset: asset,
      skew: skew,
    );
  }

  /// Reports a healthy app start (`boot-ok`) to Crash Guard.
  Future<void> reportBootOk() => _postReport('boot-ok', {
        'version': options.currentVersion,
        'channel': _channel,
        'platform': _platform,
        'arch': _arch,
      });

  /// Reports a crash event to Crash Guard.
  Future<void> reportCrash(ThoonCrashReport report) => _postReport(null, {
        'version': options.currentVersion,
        'channel': _channel,
        'platform': _platform,
        'arch': _arch,
        'errorType': report.errorType,
        'message': report.message,
        'signature': report.signature,
      });

  /// Closes the underlying `HttpClient` if created by this instance.
  void close({bool force = false}) {
    if (_ownsHttp) {
      _http.close(force: force);
    }
  }

  String _feedBase(String? channel) {
    final rawChannel = (channel == null || channel.trim().isEmpty) ? _channel : channel.trim();
    final ch = Uri.encodeComponent(rawChannel);
    if (_feedBaseUrl != null && _feedBaseUrl!.isNotEmpty) {
      return '$_feedBaseUrl/ch/$ch';
    }
    return '$_baseUrl/u/${Uri.encodeComponent(options.org)}/${Uri.encodeComponent(options.project)}/ch/$ch';
  }

  void _applyHeaders(HttpClientRequest req, {required bool includeLicense}) {
    final deviceId = options.deviceId;
    if (deviceId != null && deviceId.isNotEmpty) {
      req.headers.set('X-Device-Id', deviceId);
    }
    final licenseKey = options.licenseKey;
    if (includeLicense && licenseKey != null && licenseKey.isNotEmpty) {
      req.headers.set('X-License-Key', licenseKey);
    }
  }

  Future<void> _postReport(String? suffix, Map<String, String> payload) async {
    final project = Uri.encodeComponent(options.project);
    final org = Uri.encodeQueryComponent(options.org);
    final path = suffix == null ? '/c/$project?org=$org' : '/c/$project/$suffix?org=$org';
    final uri = Uri.parse('$_baseUrl$path');
    final req = await _http.postUrl(uri).timeout(_timeout);
    req.headers.contentType = ContentType.json;
    _applyHeaders(req, includeLicense: false);
    req.add(utf8.encode(jsonEncode(payload)));
    final res = await req.close().timeout(_timeout);
    final body = await utf8.decoder.bind(res).join().timeout(_timeout);
    if (res.statusCode < 200 || res.statusCode >= 300) {
      throw ThoonException('Report failed: $body', statusCode: res.statusCode);
    }
  }

  static ThoonSkew? _readSkew(HttpHeaders headers) {
    final min = headers.value('X-Thoon-Min-Version');
    if (min == null || min.isEmpty) return null;
    return ThoonSkew(
      minVersion: min,
      status: headers.value('X-Thoon-Skew-Status'),
    );
  }
}

/// Selects the best full asset matching [platform] and [arch], preferring `main` then `cli`.
ThoonAsset? selectAsset(List<ThoonAsset> assets, String platform, String arch) {
  final targetPlatform = _normalizePlatform(platform);
  final targetArch = _normalizeArch(arch);

  ThoonAsset? pick(String component) {
    for (final a in assets) {
      final ap = _normalizePlatform(a.platform);
      final aa = _normalizeArch(a.arch);
      if (a.kind == 'full' &&
          a.component == component &&
          (ap == targetPlatform || ap == 'any') &&
          aa == targetArch) {
        return a;
      }
    }
    for (final a in assets) {
      final ap = _normalizePlatform(a.platform);
      final aa = _normalizeArch(a.arch);
      if (a.kind == 'full' &&
          a.component == component &&
          (ap == targetPlatform || ap == 'any') &&
          aa == 'universal') {
        return a;
      }
    }
    return null;
  }

  return pick('main') ?? pick('cli');
}

String _normalizePlatform(String value) {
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
    default:
      return value.trim().toLowerCase();
  }
}

String _normalizeArch(String value) {
  switch (value.trim().toLowerCase()) {
    case 'arm64':
    case 'aarch64':
      return 'aarch64';
    case 'x64':
    case 'amd64':
    case 'x86_64':
      return 'x86_64';
    case 'ia32':
    case 'i386':
    case 'i686':
    case '386':
    case 'x86':
      return 'x86';
    case 'armv7':
    case 'armv7l':
    case 'arm':
      return 'armv7';
    default:
      return value.trim().toLowerCase();
  }
}

String _trimTrailingSlash(String value) => value.replaceAll(RegExp(r'/+$'), '');

String _detectPlatform() {
  if (Platform.isMacOS) return 'darwin';
  if (Platform.isWindows) return 'windows';
  if (Platform.isLinux) return 'linux';
  if (Platform.isAndroid) return 'android';
  if (Platform.isIOS) return 'ios';
  return 'any';
}

String _detectArch() {
  final v = Platform.version.toLowerCase();
  if (v.contains('arm64') || v.contains('aarch64')) return 'aarch64';
  if (v.contains('x64') || v.contains('x86_64') || v.contains('amd64')) return 'x86_64';
  if (v.contains('ia32') || v.contains('x86')) return 'x86';
  if (v.contains('arm')) return 'armv7';
  return 'universal';
}
