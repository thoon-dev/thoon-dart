import 'platform.dart';

class ThoonException implements Exception {
  final String message;
  final int? statusCode;

  const ThoonException(this.message, {this.statusCode});

  @override
  String toString() => statusCode == null
      ? 'ThoonException: $message'
      : 'ThoonException($statusCode): $message';
}

class ThoonHttpException extends ThoonException {
  final Duration? retryAfter;
  final String? body;

  const ThoonHttpException(
    super.message, {
    required int super.statusCode,
    this.retryAfter,
    this.body,
  });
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
  final Duration downloadTimeout;

  const ThoonOptions({
    required this.org,
    required this.project,
    this.channel = 'stable',
    required this.currentVersion,
    this.platform,
    this.arch,
    this.deviceId,
    this.licenseKey,
    this.baseUrl = 'https://api.thoon.dev',
    this.feedBaseUrl,
    this.downloadTimeout = const Duration(minutes: 5),
  });
}

class ThoonAsset {
  final String? id;
  final String platform;
  final String arch;
  final String kind;
  final String component;
  final String fileName;
  final int? sizeBytes;
  final String? sha256;
  final String url;

  const ThoonAsset({
    this.id,
    required this.platform,
    required this.arch,
    required this.kind,
    required this.component,
    required this.fileName,
    this.sizeBytes,
    this.sha256,
    required this.url,
  });

  factory ThoonAsset.fromJson(Map<String, dynamic> json) => ThoonAsset(
        id: json['id'] as String?,
        platform: (json['platform'] as String?) ?? 'any',
        arch: (json['arch'] as String?) ?? 'universal',
        kind: (json['kind'] as String?) ?? 'full',
        component: (json['component'] as String?) ?? 'main',
        fileName: (json['fileName'] as String?) ?? '',
        sizeBytes:
            json['sizeBytes'] is num ? (json['sizeBytes'] as num).toInt() : null,
        sha256: json['sha256'] as String?,
        url: (json['url'] as String?) ?? '',
      );
}

class ThoonRelease {
  final String version;
  final String? releaseId;
  final String notes;
  final String? publishedAt;
  final bool? critical;
  final List<ThoonAsset> assets;

  const ThoonRelease({
    required this.version,
    this.releaseId,
    required this.notes,
    this.publishedAt,
    this.critical,
    required this.assets,
  });

  factory ThoonRelease.fromJson(Map<String, dynamic> json) {
    final version = json['version'];
    if (version is! String || version.trim().isEmpty) {
      throw const ThoonException('Invalid release payload: missing version');
    }
    final rawAssets = (json['assets'] as List<dynamic>?) ?? const [];
    final assets = <ThoonAsset>[];
    for (final item in rawAssets) {
      if (item is Map<String, dynamic>) {
        final asset = ThoonAsset.fromJson(item);
        if (isTrustedUrl(asset.url)) {
          assets.add(asset);
        }
      }
    }
    return ThoonRelease(
      version: version,
      releaseId: json['releaseId'] as String?,
      notes: (json['notes'] as String?) ?? '',
      publishedAt: json['publishedAt'] as String?,
      critical: json['critical'] as bool?,
      assets: List.unmodifiable(assets),
    );
  }
}

class ThoonSkew {
  final String? minVersion;
  final String? status;
  final bool? offered;

  const ThoonSkew({this.minVersion, this.status, this.offered});
}

sealed class ThoonUpdateResult {
  final ThoonSkew? skew;
  final String? etag;

  const ThoonUpdateResult({this.skew, this.etag});
}

final class ThoonUpdateAvailable extends ThoonUpdateResult {
  final ThoonRelease release;
  final ThoonAsset? asset;

  const ThoonUpdateAvailable(
    this.release, {
    this.asset,
    super.skew,
    super.etag,
  });
}

final class ThoonUpdateCurrent extends ThoonUpdateResult {
  const ThoonUpdateCurrent({super.skew, super.etag});
}

final class ThoonUpdateNotModified extends ThoonUpdateResult {
  final ThoonRelease? release;
  final ThoonAsset? asset;

  const ThoonUpdateNotModified({
    this.release,
    this.asset,
    super.skew,
    super.etag,
  });
}

final class ThoonManualUpdateRequired extends ThoonUpdateResult {
  final String? minimumVersion;
  final String? latestVersion;
  final String? notes;

  const ThoonManualUpdateRequired({
    this.minimumVersion,
    this.latestVersion,
    this.notes,
    super.skew,
    super.etag,
  });
}

class ThoonCrashReport {
  final String errorType;
  final String message;
  final String? signature;
  final String? stack;

  const ThoonCrashReport({
    required this.errorType,
    required this.message,
    this.signature,
    this.stack,
  });
}

class ThoonChangelogEntry {
  final String id;
  final String version;
  final String? notes;
  final String? publishedAt;
  final bool? critical;
  final String? url;

  const ThoonChangelogEntry({
    required this.id,
    required this.version,
    this.notes,
    this.publishedAt,
    this.critical,
    this.url,
  });

  factory ThoonChangelogEntry.fromJson(Map<String, dynamic> json) {
    final rawUrl = json['url'] as String?;
    return ThoonChangelogEntry(
      id: (json['id'] as String?) ?? '',
      version: (json['version'] as String?) ?? '',
      notes: json['notes'] as String?,
      publishedAt: json['publishedAt'] as String?,
      critical: json['critical'] as bool?,
      url: rawUrl != null && isTrustedUrl(rawUrl) ? rawUrl : null,
    );
  }
}

class ThoonChangelogPage {
  final String channel;
  final List<ThoonChangelogEntry> releases;
  final String? nextCursor;
  final String? etag;
  final bool notModified;

  const ThoonChangelogPage({
    required this.channel,
    required this.releases,
    this.nextCursor,
    this.etag,
    this.notModified = false,
  });
}

class ThoonFeedUrls {
  final String feedBase;
  final String genericJson;
  final String changelogJson;
  final String appcastXml;
  final String appcastWindowsXml;
  final String update4jXml;

  const ThoonFeedUrls({
    required this.feedBase,
    required this.genericJson,
    required this.changelogJson,
    required this.appcastXml,
    required this.appcastWindowsXml,
    required this.update4jXml,
  });
}
