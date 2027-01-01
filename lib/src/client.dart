import 'dart:convert';
import 'dart:io';
import 'dart:math';
import 'dart:typed_data';

import 'models.dart';
import 'platform.dart';
import 'sha256.dart';

const String defaultBaseUrl = 'https://api.thoon.dev';

const int _maxRedirects = 5;
const int _maxJsonBytes = 1024 * 1024;
const int _maxErrorBodyBytes = 4096;
const int _maxCacheEntries = 64;
const Duration _metadataTimeout = Duration(seconds: 10);
const Duration _telemetryTimeout = Duration(seconds: 5);
const Duration _defaultDownloadTimeout = Duration(minutes: 5);

final RegExp _piiBearer = RegExp(r'Bearer\s+[A-Za-z0-9._~+/=-]+', caseSensitive: false);
final RegExp _piiMacHome = RegExp(r'/Users/[^/\s:]+/');
final RegExp _piiLinuxHome = RegExp(r'/home/[^/\s:]+/');
final RegExp _piiWinHome = RegExp(r'[A-Za-z]:\\Users\\[^\\\s:]+\\');
final RegExp _piiEmail = RegExp(r'[A-Za-z0-9._%+-]+@[A-Za-z0-9.-]+\.[A-Za-z]{2,}');

class _CachedRelease {
  final String etag;
  final ThoonRelease release;

  const _CachedRelease(this.etag, this.release);
}

class ThoonClient {
  final ThoonOptions options;
  final HttpClient _http;
  final bool _ownsHttp;
  final Duration _timeout;
  final Duration _downloadTimeout;
  final String _org;
  final String _project;
  final String _currentVersion;
  final String _baseUrl;
  final String? _feedBaseUrl;
  final String _channel;
  final String _platform;
  final String _arch;
  final Map<String, _CachedRelease> _updateCache = <String, _CachedRelease>{};
  final Map<String, String> _changelogEtags = <String, String>{};
  bool _telemetryDisabled = false;

  ThoonClient(
    this.options, {
    HttpClient? httpClient,
    Duration timeout = _metadataTimeout,
    Duration? downloadTimeout,
  })  : _http = httpClient ?? HttpClient(),
        _ownsHttp = httpClient == null,
        _timeout = timeout,
        _downloadTimeout = (downloadTimeout != null && downloadTimeout > Duration.zero)
            ? downloadTimeout
            : (options.downloadTimeout > Duration.zero
                ? options.downloadTimeout
                : _defaultDownloadTimeout),
        _org = options.org.trim(),
        _project = options.project.trim(),
        _currentVersion = options.currentVersion.trim(),
        _baseUrl = _trimTrailingSlash(options.baseUrl.trim().isEmpty
            ? defaultBaseUrl
            : options.baseUrl.trim()),
        _feedBaseUrl = (options.feedBaseUrl == null ||
                options.feedBaseUrl!.trim().isEmpty)
            ? null
            : _trimTrailingSlash(options.feedBaseUrl!.trim()),
        _channel =
            options.channel.trim().isEmpty ? 'stable' : options.channel.trim(),
        _platform = (options.platform == null || options.platform!.trim().isEmpty)
            ? detectPlatform()
            : normalizePlatform(options.platform!),
        _arch = (options.arch == null || options.arch!.trim().isEmpty)
            ? detectArch()
            : normalizeArch(options.arch!) {
    if (_org.isEmpty) {
      throw ArgumentError('org is required');
    }
    if (_project.isEmpty) {
      throw ArgumentError('project is required');
    }
    if (_currentVersion.isEmpty) {
      throw ArgumentError('currentVersion is required');
    }
    if (!isTrustedUrl(_baseUrl)) {
      throw ArgumentError('untrusted baseUrl: ${options.baseUrl}');
    }
    if (_feedBaseUrl != null && !isTrustedUrl(_feedBaseUrl)) {
      throw ArgumentError('untrusted feedBaseUrl: ${options.feedBaseUrl}');
    }
    if (_ownsHttp) {
      _http.connectionTimeout = const Duration(seconds: 15);
    }
  }

  /// Returns all canonical feed URLs for [channel] (defaults to client channel).
  ThoonFeedUrls urls([String? channel]) {
    final base = _feedBase(channel);
    return ThoonFeedUrls(
      feedBase: base,
      genericJson: '$base/generic.json',
      changelogJson: '$base/changelog.json',
      appcastXml: '$base/appcast.xml',
      appcastWindowsXml: '$base/appcast-windows.xml',
      update4jXml: '$base/update4j.xml',
    );
  }

  /// Returns the Sparkle/WinSparkle appcast XML URL for Flutter `auto_updater` and `upgrader`.
  String appcastUrl({String? channel, String? platform}) {
    final target = normalizePlatform(platform ?? _platform);
    final file = target == 'windows' ? 'appcast-windows.xml' : 'appcast.xml';
    return '${_feedBase(channel)}/$file';
  }

  /// Returns the Thoon `generic.json` manifest URL.
  String genericManifestUrl({String? channel, bool includeQuery = false}) {
    final base = '${_feedBase(channel)}/generic.json';
    if (!includeQuery) return base;
    final query = _encodeQueryMap(<String, String>{
      'platform': _platform,
      'arch': _arch,
      'currentVersion': _currentVersion,
    });
    return '$base?$query';
  }

  /// Checks `generic.json` for updates with ETag/304 support and structured 426 parsing.
  Future<ThoonUpdateResult> checkUpdate({
    String? channel,
    String? ifNoneMatch,
  }) async {
    final url = genericManifestUrl(channel: channel, includeQuery: true);
    final cached = _updateCache[url];
    final explicitEtag =
        (ifNoneMatch != null && ifNoneMatch.trim().isNotEmpty) ? ifNoneMatch.trim() : null;
    final etagToSend = explicitEtag ?? cached?.etag;

    final res = await _sendFollowingRedirects(
      Uri.parse(url),
      method: 'GET',
      includeLicense: true,
      includeDeviceId: true,
      ifNoneMatch: etagToSend,
      timeout: _timeout,
    );

    final skew = _readSkew(res.headers);
    final rawEtag = _firstHeader(res.headers, 'etag')?.trim();
    final responseEtag = (rawEtag != null && rawEtag.isNotEmpty) ? rawEtag : null;

    if (res.statusCode == HttpStatus.noContent) {
      await _drainBounded(res, 1024);
      return ThoonUpdateCurrent(skew: skew, etag: responseEtag);
    }
    if (res.statusCode == HttpStatus.notModified) {
      await _drainBounded(res, 1024);
      final matchesCache = cached != null &&
          etagToSend != null &&
          etagToSend == cached.etag &&
          (responseEtag == null || responseEtag == etagToSend);
      final cachedRelease = matchesCache ? cached.release : null;
      final cachedAsset = cachedRelease == null
          ? null
          : selectAsset(cachedRelease.assets, _platform, _arch);
      return ThoonUpdateNotModified(
        release: cachedRelease,
        asset: cachedAsset,
        skew: skew,
        etag: responseEtag ?? etagToSend,
      );
    }

    if (res.statusCode == HttpStatus.upgradeRequired) {
      final body = await _readBoundedUtf8(res, _maxJsonBytes, _timeout);
      return _parseManualUpdate(body, skew: skew, etag: responseEtag);
    }
    if (res.statusCode < 200 || res.statusCode >= 300) {
      final snippet = await _readErrorSnippet(res, _maxErrorBodyBytes, _timeout);
      throw _httpError('Update check failed', res.statusCode, snippet, res.headers);
    }

    final body = await _readBoundedUtf8(res, _maxJsonBytes, _timeout);
    final decoded = _decodeJsonObject(body, 'release');
    final release = ThoonRelease.fromJson(decoded);
    final asset = selectAsset(release.assets, _platform, _arch);
    if (responseEtag != null) {
      _putBounded(_updateCache, url, _CachedRelease(responseEtag, release));
    }
    return ThoonUpdateAvailable(
      release,
      asset: asset,
      skew: skew,
      etag: responseEtag,
    );
  }

  /// Downloads [asset] into memory and verifies its SHA-256 digest.
  Future<Uint8List> downloadVerified(ThoonAsset asset) async {
    final expectedHex = _validateAssetForDownload(asset);
    final res = await _sendFollowingRedirects(
      Uri.parse(asset.url),
      method: 'GET',
      includeLicense: false,
      includeDeviceId: false,
      timeout: _downloadTimeout,
    );
    if (res.statusCode < 200 || res.statusCode >= 300) {
      final snippet = await _readErrorSnippet(res, _maxErrorBodyBytes, _timeout);
      throw _httpError('Download failed', res.statusCode, snippet, res.headers);
    }

    final hasher = Sha256Digest();
    final builder = BytesBuilder(copy: false);
    await for (final chunk in res.timeout(_downloadTimeout)) {
      hasher.add(chunk);
      builder.add(chunk);
    }
    _verifyDigest(hasher.digestHex(), expectedHex);
    return builder.takeBytes();
  }

  /// Streams [asset] to a temp file in [destination]'s directory, verifies SHA-256,
  /// and atomically renames it into place (deleting the temp file on any error).
  Future<void> downloadVerifiedToFile(ThoonAsset asset, File destination) async {
    final expectedHex = _validateAssetForDownload(asset);
    final absDest = destination.absolute;
    final parent = absDest.parent;
    await parent.create(recursive: true);

    final rand = Random.secure().nextInt(1 << 32).toRadixString(16).padLeft(8, '0');
    final tmpFile = File('${parent.path}${Platform.pathSeparator}.thoon-$rand.tmp');
    IOSink? sink;
    var renamed = false;

    try {
      final res = await _sendFollowingRedirects(
        Uri.parse(asset.url),
        method: 'GET',
        includeLicense: false,
        includeDeviceId: false,
        timeout: _downloadTimeout,
      );
      if (res.statusCode < 200 || res.statusCode >= 300) {
        final snippet = await _readErrorSnippet(res, _maxErrorBodyBytes, _timeout);
        throw _httpError('Download failed', res.statusCode, snippet, res.headers);
      }

      sink = tmpFile.openWrite();
      final hasher = Sha256Digest();
      await for (final chunk in res.timeout(_downloadTimeout)) {
        hasher.add(chunk);
        sink.add(chunk);
      }
      await sink.flush();
      await sink.close();
      sink = null;

      _verifyDigest(hasher.digestHex(), expectedHex);
      await tmpFile.rename(absDest.path);
      renamed = true;
    } finally {
      if (sink != null) {
        try {
          await sink.close();
        } catch (_) {
          // Best-effort cleanup.
        }
      }
      if (!renamed && await tmpFile.exists()) {
        try {
          await tmpFile.delete();
        } catch (_) {
          // Best-effort cleanup.
        }
      }
    }
  }

  /// Fetches paginated release changelog entries from `changelog.json`.
  Future<ThoonChangelogPage> getChangelog({
    String? since,
    int? limit,
    String? cursor,
    String? channel,
    String? ifNoneMatch,
  }) async {
    final params = <String, String>{};
    if (since != null && since.trim().isNotEmpty) params['since'] = since;
    if (limit != null) params['limit'] = '$limit';
    if (cursor != null && cursor.trim().isNotEmpty) params['cursor'] = cursor;
    final query = params.isEmpty ? '' : '?${_encodeQueryMap(params)}';
    final url = '${_feedBase(channel)}/changelog.json$query';

    final explicitEtag =
        (ifNoneMatch != null && ifNoneMatch.trim().isNotEmpty) ? ifNoneMatch.trim() : null;
    final etagToSend = explicitEtag ?? _changelogEtags[url];
    final res = await _sendFollowingRedirects(
      Uri.parse(url),
      method: 'GET',
      includeLicense: true,
      includeDeviceId: true,
      ifNoneMatch: etagToSend,
      timeout: _timeout,
    );

    final rawEtag = _firstHeader(res.headers, 'etag')?.trim();
    final responseEtag = (rawEtag != null && rawEtag.isNotEmpty) ? rawEtag : null;
    if (res.statusCode == HttpStatus.notModified) {
      await _drainBounded(res, 1024);
      return ThoonChangelogPage(
        channel: (channel == null || channel.trim().isEmpty)
            ? _channel
            : channel.trim(),
        releases: const [],
        etag: responseEtag ?? etagToSend,
        notModified: true,
      );
    }

    if (res.statusCode < 200 || res.statusCode >= 300) {
      final snippet = await _readErrorSnippet(res, _maxErrorBodyBytes, _timeout);
      throw _httpError('Changelog request failed', res.statusCode, snippet, res.headers);
    }

    final body = await _readBoundedUtf8(res, _maxJsonBytes, _timeout);
    final decoded = _decodeJsonObject(body, 'changelog');
    final rawReleases = (decoded['releases'] as List<dynamic>?) ?? const [];
    final entries = rawReleases
        .whereType<Map<String, dynamic>>()
        .map(ThoonChangelogEntry.fromJson)
        .toList(growable: false);

    if (responseEtag != null) {
      _putBounded(_changelogEtags, url, responseEtag);
    }

    return ThoonChangelogPage(
      channel: (decoded['channel'] as String?) ?? _channel,
      releases: entries,
      nextCursor: decoded['nextCursor'] as String?,
      etag: responseEtag,
    );
  }

  /// Reports a healthy app start (`boot-ok`) to Crash Guard.
  Future<void> reportStart({
    String? campaign,
    String? rollbackFromVersion,
    String? rebootReason,
  }) async {
    if (_telemetryDisabled) return;
    final payload = <String, dynamic>{
      'version': _currentVersion,
      'channel': _channel,
      'platform': _platform,
      'arch': _arch,
    };
    final deviceId = options.deviceId;
    if (deviceId != null && deviceId.isNotEmpty) payload['deviceId'] = deviceId;
    if (campaign != null && campaign.isNotEmpty) payload['campaign'] = campaign;
    if (rollbackFromVersion != null && rollbackFromVersion.isNotEmpty) {
      payload['rollbackFromVersion'] = rollbackFromVersion;
    }
    if (rebootReason != null && rebootReason.isNotEmpty) {
      payload['rebootReason'] = rebootReason;
    }

    await _postReportAndHandle('boot-ok', payload);
  }

  /// Reports a crash event to Crash Guard.
  Future<void> reportCrash(ThoonCrashReport report) async {
    if (_telemetryDisabled) return;
    final payload = <String, dynamic>{
      'version': _currentVersion,
      'channel': _channel,
      'platform': _platform,
      'arch': _arch,
      'errorType': _scrubPii(report.errorType, 256),
      'message': _scrubPii(report.message, 2048),
    };
    if (report.signature != null && report.signature!.isNotEmpty) {
      payload['signature'] = _scrubPii(report.signature!, 256);
    }
    if (report.stack != null && report.stack!.isNotEmpty) {
      payload['stack'] = _scrubPii(report.stack!, 16384);
    }

    await _postReportAndHandle(null, payload);
  }

  /// Closes the underlying `HttpClient` if created by this instance.
  void close({bool force = false}) {
    if (_ownsHttp) {
      _http.close(force: force);
    }
  }

  static void _putBounded<V>(Map<String, V> map, String key, V value) {
    map.remove(key);
    map[key] = value;
    while (map.length > _maxCacheEntries) {
      map.remove(map.keys.first);
    }
  }

  static String _scrubPii(String text, int maxBytes) {
    if (text.isEmpty) return '';
    var cleaned = text.replaceAll(_piiBearer, 'Bearer [REDACTED]');
    cleaned = cleaned.replaceAll(_piiMacHome, '/Users/[REDACTED]/');
    cleaned = cleaned.replaceAll(_piiLinuxHome, '/home/[REDACTED]/');
    cleaned = cleaned.replaceAll(_piiWinHome, r'C:\Users\[REDACTED]\');
    cleaned = cleaned.replaceAll(_piiEmail, '[REDACTED_EMAIL]');

    final bytes = utf8.encode(cleaned);
    if (bytes.length <= maxBytes) return cleaned;
    var len = maxBytes;
    while (len > 0 && (bytes[len - 1] & 0xC0) == 0x80) {
      len--;
    }
    if (len > 0 && (bytes[len - 1] & 0x80) != 0) {
      final lead = bytes[len - 1];
      final seqLen = (lead & 0xE0) == 0xC0
          ? 2
          : (lead & 0xF0) == 0xE0
              ? 3
              : 4;
      if (len - 1 + seqLen > maxBytes) {
        len--;
      }
    }
    return utf8.decode(bytes.sublist(0, len), allowMalformed: true);
  }

  String _feedBase(String? channel) {
    final rawChannel =
        (channel == null || channel.trim().isEmpty) ? _channel : channel.trim();
    final ch = Uri.encodeComponent(rawChannel);
    if (_feedBaseUrl != null) {
      return '$_feedBaseUrl/ch/$ch';
    }
    return '$_baseUrl/u/${Uri.encodeComponent(_org)}/${Uri.encodeComponent(_project)}/ch/$ch';
  }

  Future<void> _postReportAndHandle(
    String? suffix,
    Map<String, dynamic> payload,
  ) async {
    final project = Uri.encodeComponent(_project);
    final org = Uri.encodeComponent(_org);
    final path = suffix == null
        ? '/c/$project?org=$org'
        : '/c/$project/$suffix?org=$org';
    final res = await _sendFollowingRedirects(
      Uri.parse('$_baseUrl$path'),
      method: 'POST',
      bodyBytes: utf8.encode(jsonEncode(payload)),
      includeLicense: false,
      includeDeviceId: true,
      timeout: _telemetryTimeout,
    );

    if (res.statusCode == HttpStatus.noContent) {
      await _drainBounded(res, 1024);
      _telemetryDisabled = true;
      return;
    }
    if (res.statusCode < 200 || res.statusCode >= 300) {
      final snippet = await _readErrorSnippet(res, _maxErrorBodyBytes, _telemetryTimeout);
      throw _httpError('Report failed', res.statusCode, snippet, res.headers);
    }
    final body = await _readBoundedUtf8(res, 16 * 1024, _telemetryTimeout);
    if (res.statusCode == HttpStatus.accepted && body.isNotEmpty) {
      try {
        final decoded = jsonDecode(body);
        if (decoded is Map<String, dynamic> &&
            decoded['accepted'] == false &&
            decoded['reason'] == 'zero_telemetry') {
          _telemetryDisabled = true;
        }
      } catch (_) {
        // Ignore malformed telemetry response bodies.
      }
    }
  }

  Future<HttpClientResponse> _sendFollowingRedirects(
    Uri initialUri, {
    required String method,
    List<int>? bodyBytes,
    required bool includeLicense,
    required bool includeDeviceId,
    String? ifNoneMatch,
    Duration? timeout,
  }) async {
    var currentUri = initialUri;
    var currentMethod = method;
    var currentBody = bodyBytes;
    var sameOrigin = true;

    for (var hops = 0; hops <= _maxRedirects; hops++) {
      final scheme = currentUri.scheme.toLowerCase();
      if (scheme != 'http' && scheme != 'https') {
        throw ThoonException('Refused unsupported URL scheme: $scheme');
      }

      final reqFuture = _http.openUrl(currentMethod, currentUri);
      final req = timeout == null ? await reqFuture : await reqFuture.timeout(timeout);
      req.followRedirects = false;

      if (sameOrigin) {
        final deviceId = options.deviceId;
        if (includeDeviceId && deviceId != null && deviceId.isNotEmpty) {
          req.headers.set('X-Device-Id', deviceId);
        }
        final licenseKey = options.licenseKey;
        if (includeLicense && licenseKey != null && licenseKey.isNotEmpty) {
          req.headers.set('X-License-Key', licenseKey);
        }
      }

      if (ifNoneMatch != null &&
          ifNoneMatch.isNotEmpty &&
          currentMethod == 'GET') {
        req.headers.set('If-None-Match', ifNoneMatch);
      }

      if (currentBody != null && currentMethod != 'GET' && currentMethod != 'HEAD') {
        req.headers.contentType = ContentType.json;
        req.contentLength = currentBody.length;
        req.add(currentBody);
      }

      final closeFuture = req.close();
      final res = timeout == null ? await closeFuture : await closeFuture.timeout(timeout);
      final status = res.statusCode;
      if (status != 301 &&
          status != 302 &&
          status != 303 &&
          status != 307 &&
          status != 308) {
        return res;
      }

      await _drainBounded(res, 1024);
      final location = _firstHeader(res.headers, 'location');
      if (location == null || location.trim().isEmpty) {
        throw ThoonException(
          'Redirect ($status) missing Location header',
          statusCode: status,
        );
      }
      if (hops == _maxRedirects) {
        throw const ThoonException(
          'Exceeded maximum redirect limit ($_maxRedirects)',
        );
      }

      final Uri nextUri;
      try {
        nextUri = currentUri.resolve(location.trim());
      } on FormatException catch (e) {
        throw ThoonException('Malformed redirect Location: ${e.message}');
      }
      final nextScheme = nextUri.scheme.toLowerCase();
      if (nextScheme != 'http' && nextScheme != 'https') {
        throw ThoonException('Refused redirect to unsupported scheme: $nextScheme');
      }
      if (scheme == 'https' && nextScheme != 'https') {
        throw const ThoonException('Refused insecure HTTPS to HTTP redirect');
      }
      if (!isTrustedUrl(nextUri.toString())) {
        throw ThoonException('Refused untrusted redirect URL: $nextUri');
      }
      if (!_isSameOrigin(initialUri, nextUri)) {
        sameOrigin = false;
      }
      if ((status == 303 && currentMethod != 'GET' && currentMethod != 'HEAD') ||
          ((status == 301 || status == 302) && currentMethod == 'POST')) {
        currentMethod = 'GET';
        currentBody = null;
      }
      currentUri = nextUri;
    }

    throw const ThoonException('Exceeded maximum redirect limit ($_maxRedirects)');
  }

  static ThoonHttpException _httpError(
    String op,
    int statusCode,
    String snippet,
    HttpHeaders headers,
  ) {
    final retryAfter = (statusCode == 429 || statusCode == 503)
        ? _parseRetryAfter(headers)
        : null;
    final msg = snippet.isEmpty ? '$op ($statusCode)' : '$op: $snippet';
    return ThoonHttpException(
      msg,
      statusCode: statusCode,
      retryAfter: retryAfter,
      body: snippet,
    );
  }

  static Duration? _parseRetryAfter(HttpHeaders headers) {
    final raw = _firstHeader(headers, 'retry-after')?.trim();
    if (raw == null || raw.isEmpty) return null;
    final first = raw.split(',').first.trim();
    final secs = double.tryParse(first);
    if (secs != null && secs.isFinite) {
      return secs <= 0 ? Duration.zero : Duration(milliseconds: (secs * 1000).round());
    }
    try {
      final dt = HttpDate.parse(raw);
      final diff = dt.difference(DateTime.now().toUtc());
      return diff.isNegative ? Duration.zero : diff;
    } on HttpException {
      return null;
    } on FormatException {
      return null;
    }
  }

  static bool _isSameOrigin(Uri a, Uri b) =>
      a.scheme.toLowerCase() == b.scheme.toLowerCase() &&
      a.host.toLowerCase() == b.host.toLowerCase() &&
      _effectivePort(a) == _effectivePort(b);

  static int _effectivePort(Uri uri) {
    if (uri.hasPort) return uri.port;
    switch (uri.scheme.toLowerCase()) {
      case 'https':
        return 443;
      case 'http':
        return 80;
      default:
        return -1;
    }
  }

  static String _validateAssetForDownload(ThoonAsset asset) {
    if (!isTrustedUrl(asset.url)) {
      throw ThoonException('Untrusted asset URL: ${asset.url}');
    }
    final raw = asset.sha256?.trim() ?? '';
    if (raw.isEmpty) {
      throw const ThoonException('Asset SHA-256 digest is missing');
    }
    final hex = raw.toLowerCase().startsWith('sha256:') ? raw.substring(7) : raw;
    if (hex.length != 64 || !RegExp(r'^[0-9a-fA-F]{64}$').hasMatch(hex)) {
      throw const ThoonException(
        'Asset SHA-256 digest must be 64 hexadecimal characters',
      );
    }
    return hex.toLowerCase();
  }

  static void _verifyDigest(String actualHex, String expectedHex) {
    if (actualHex.length != expectedHex.length) {
      throw ThoonException(
        'SHA-256 mismatch: expected $expectedHex, got $actualHex',
      );
    }
    var diff = 0;
    for (var i = 0; i < actualHex.length; i++) {
      diff |= actualHex.codeUnitAt(i) ^ expectedHex.codeUnitAt(i);
    }
    if (diff != 0) {
      throw ThoonException(
        'SHA-256 mismatch: expected $expectedHex, got $actualHex',
      );
    }
  }

  static Map<String, dynamic> _decodeJsonObject(String body, String label) {
    try {
      final decoded = jsonDecode(body);
      if (decoded is Map<String, dynamic>) {
        return decoded;
      }
      throw ThoonException('Invalid $label payload: expected JSON object');
    } on FormatException catch (e) {
      throw ThoonException('Invalid $label JSON: ${e.message}');
    }
  }

  static ThoonManualUpdateRequired _parseManualUpdate(
    String body, {
    ThoonSkew? skew,
    String? etag,
  }) {
    String? minVersion;
    String? latestVersion;
    String? notes;
    if (body.isNotEmpty) {
      try {
        final decoded = jsonDecode(body);
        if (decoded is Map<String, dynamic>) {
          final error = decoded['error'];
          if (error is Map<String, dynamic>) {
            final details = error['details'];
            if (details is Map<String, dynamic>) {
              minVersion = details['minimumVersion'] as String?;
              latestVersion = details['latestVersion'] as String?;
              notes = details['notes'] as String?;
            }
          }
        }
      } catch (_) {
        // Leave structured fields null when 426 body is malformed.
      }
    }
    return ThoonManualUpdateRequired(
      minimumVersion: minVersion,
      latestVersion: latestVersion,
      notes: notes,
      skew: skew,
      etag: etag,
    );
  }

  static Future<String> _readBoundedUtf8(
    HttpClientResponse res,
    int maxBytes,
    Duration timeout,
  ) async {
    final builder = BytesBuilder(copy: false);
    await for (final chunk in res.timeout(timeout)) {
      if (builder.length + chunk.length > maxBytes) {
        throw ThoonException('Response body exceeds $maxBytes bytes');
      }
      builder.add(chunk);
    }
    return utf8.decode(builder.takeBytes(), allowMalformed: true);
  }

  static Future<String> _readErrorSnippet(
    HttpClientResponse res,
    int maxBytes,
    Duration timeout,
  ) async {
    final builder = BytesBuilder(copy: false);
    try {
      await for (final chunk in res.timeout(timeout)) {
        final remaining = maxBytes - builder.length;
        if (remaining <= 0) break;
        if (chunk.length <= remaining) {
          builder.add(chunk);
        } else {
          builder.add(chunk.sublist(0, remaining));
          break;
        }
      }
    } catch (_) {
      // Best-effort snippet read; never mask the HTTP status code.
    }
    return utf8.decode(builder.takeBytes(), allowMalformed: true);
  }

  static Future<void> _drainBounded(HttpClientResponse res, int maxBytes) async {
    var seen = 0;
    try {
      await for (final chunk in res) {
        seen += chunk.length;
        if (seen > maxBytes) break;
      }
    } catch (_) {
      // Best-effort drain.
    }
  }

  static String? _firstHeader(HttpHeaders headers, String name) {
    final values = headers[name.toLowerCase()];
    if (values == null || values.isEmpty) return null;
    return values.first;
  }

  static String? _firstTokenHeader(HttpHeaders headers, String name) {
    final raw = _firstHeader(headers, name);
    if (raw == null) return null;
    final token = raw.split(',').first.trim();
    return token.isEmpty ? null : token;
  }

  static ThoonSkew? _readSkew(HttpHeaders headers) {
    final min = _firstTokenHeader(headers, 'x-thoon-min-version');
    final status = _firstTokenHeader(headers, 'x-thoon-skew-status');
    final offeredRaw = _firstTokenHeader(headers, 'x-thoon-offered');
    final offered = offeredRaw == '1'
        ? true
        : (offeredRaw == '0' ? false : null);
    if (min == null && status == null && offered == null) return null;
    return ThoonSkew(minVersion: min, status: status, offered: offered);
  }

  static String _encodeQueryMap(Map<String, String> params) => params.entries
      .map((e) => '${Uri.encodeComponent(e.key)}=${Uri.encodeComponent(e.value)}')
      .join('&');
}

String _trimTrailingSlash(String value) => value.replaceAll(RegExp(r'/+$'), '');
