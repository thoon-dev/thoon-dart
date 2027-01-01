import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:test/test.dart';
import 'package:thoon/thoon.dart';

class _FakeHttpHeaders implements HttpHeaders {
  final Map<String, List<String>> _map;

  _FakeHttpHeaders([Map<String, List<String>>? initial])
      : _map = {
          if (initial != null)
            for (final e in initial.entries) e.key.toLowerCase(): e.value,
        };

  @override
  List<String>? operator [](String name) => _map[name.toLowerCase()];

  @override
  void set(String name, Object value, {bool preserveHeaderCase = false}) {
    _map[name.toLowerCase()] = <String>[value.toString()];
  }

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

class _FakeHttpResponse extends Stream<List<int>>
    implements HttpClientResponse {
  @override
  final int statusCode;
  @override
  final HttpHeaders headers;
  final List<int> _bytes;

  _FakeHttpResponse(this.statusCode, this.headers, [this._bytes = const []]);

  @override
  StreamSubscription<List<int>> listen(
    void Function(List<int> event)? onData, {
    Function? onError,
    void Function()? onDone,
    bool? cancelOnError,
  }) =>
      Stream<List<int>>.fromIterable(
        _bytes.isEmpty ? const <List<int>>[] : <List<int>>[_bytes],
      ).listen(
        onData,
        onError: onError,
        onDone: onDone,
        cancelOnError: cancelOnError,
      );

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

class _FakeHttpRequest implements HttpClientRequest {
  final HttpClientResponse _response;
  @override
  bool followRedirects = true;
  @override
  final HttpHeaders headers = _FakeHttpHeaders();

  _FakeHttpRequest(this._response);

  @override
  Future<HttpClientResponse> close() async => _response;

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

class _FakeHttpClient implements HttpClient {
  final HttpClientResponse Function(String method, Uri url) _responder;

  _FakeHttpClient(this._responder);

  @override
  Future<HttpClientRequest> openUrl(String method, Uri url) async =>
      _FakeHttpRequest(_responder(method, url));

  @override
  void close({bool force = false}) {}

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

void main() {
  group('sha256', () {
    test('matches standard NIST test vectors and streaming chunks', () {
      expect(
        sha256Hex(const []),
        'e3b0c44298fc1c149afbf4c8996fb92427ae41e4649b934ca495991b7852b855',
      );
      expect(
        sha256Hex(utf8.encode('abc')),
        'ba7816bf8f01cfea414140de5dae2223b00361a396177a9cb410ff61f20015ad',
      );

      final longInput = utf8.encode('a' * 1000);
      final sink = Sha256Digest();
      sink.add(longInput.sublist(0, 17));
      sink.add(longInput.sublist(17, 133));
      sink.add(longInput.sublist(133));
      expect(
        sink.digestHex(),
        '41edece42d63e8d9bf515a9ba6932e1c20cbc9f5a5d134645adb5db1b9737ea3',
      );
      expect(sha256Hex(longInput), sink.digestHex());

      final millionA = Sha256Digest();
      final chunk = utf8.encode('a' * 1000);
      for (var i = 0; i < 1000; i++) {
        millionA.add(chunk);
      }
      expect(
        millionA.digestHex(),
        'cdc76e5c9914fb9281a1c7e284d73e67f1809a48a497200e046d39ccc7112cd0',
      );
    });
  });

  group('validation and normalization', () {
    test('trims options, normalizes aliases, and rejects invalid inputs', () {
      expect(
        () => ThoonClient(const ThoonOptions(
          org: '  ',
          project: 'desktop',
          currentVersion: '1.0.0',
        )),
        throwsArgumentError,
      );
      expect(
        () => ThoonClient(const ThoonOptions(
          org: 'acme',
          project: 'desktop',
          currentVersion: ' ',
        )),
        throwsArgumentError,
      );
      expect(
        () => ThoonClient(const ThoonOptions(
          org: 'acme',
          project: 'desktop',
          currentVersion: '1.0.0',
          baseUrl: 'http://evil.example',
        )),
        throwsArgumentError,
      );

      final client = ThoonClient(const ThoonOptions(
        org: ' acme ',
        project: ' desktop ',
        channel: ' ',
        currentVersion: ' 1.2.0+build.7 ',
        platform: 'MacOS',
        arch: 'arm64',
      ));
      addTearDown(client.close);

      expect(
        client.urls().genericJson,
        'https://api.thoon.dev/u/acme/desktop/ch/stable/generic.json',
      );
      expect(
        client.appcastUrl(channel: ' beta ', platform: 'win32'),
        'https://api.thoon.dev/u/acme/desktop/ch/beta/appcast-windows.xml',
      );
      expect(normalizePlatform('osx'), 'darwin');
      expect(normalizePlatform('win32'), 'windows');
      expect(normalizeArch('arm64e'), 'aarch64');
      expect(normalizeArch('x64'), 'x86_64');
      expect(normalizeArch('i686'), 'x86');
      expect(normalizeArch('armv7l'), 'armv7');
      expect(isTrustedUrl('https://api.thoon.dev/x'), isTrue);
      expect(isTrustedUrl('http://127.0.0.1:8080/x'), isTrue);
      expect(isTrustedUrl('https://user:pass@api.thoon.dev/x'), isFalse);
      expect(isTrustedUrl('http://evil.example/x'), isFalse);
    });
  });

  group('HTTP client behavior', () {
    test('handles 200, 304, 204, 426, and multi-value skew headers', () async {
      final server = await HttpServer.bind('127.0.0.1', 0);
      addTearDown(() => server.close(force: true));
      final base = 'http://127.0.0.1:${server.port}';
      var step = 0;
      String? seenIfNoneMatch;
      String? seenQuery;

      server.listen((req) async {
        step++;
        if (step == 1) {
          seenQuery = req.uri.query;
          req.response.statusCode = HttpStatus.ok;
          req.response.headers.contentType = ContentType.json;
          req.response.headers.set('ETag', '"v1"');
          req.response.headers.add('X-Thoon-Min-Version', '1.0.0');
          req.response.headers.add('X-Thoon-Min-Version', '1.0.0');
          req.response.headers.set('X-Thoon-Skew-Status', 'behind');
          req.response.headers.set('X-Thoon-Offered', '1');
          req.response.write(jsonEncode({
            'version': '1.1.0',
            'notes': 'Fix',
            'assets': [
              {
                'id': 'ast_1',
                'platform': 'osx',
                'arch': 'arm64',
                'kind': 'full',
                'component': 'main',
                'fileName': 'app.zip',
                'sha256': 'a' * 64,
                'url': '$base/r/ast_1',
              },
            ],
          }));
        } else if (step == 2) {
          seenIfNoneMatch = req.headers.value('if-none-match');
          req.response.statusCode = HttpStatus.notModified;
        } else if (step == 3) {
          req.response.statusCode = HttpStatus.noContent;
          req.response.headers.set('X-Thoon-Offered', '0');
        } else {
          req.response.statusCode = HttpStatus.upgradeRequired;
          req.response.headers.contentType = ContentType.json;
          req.response.write(jsonEncode({
            'error': {
              'code': 'MANUAL_UPDATE_REQUIRED',
              'details': {
                'minimumVersion': '1.5.0',
                'latestVersion': '2.0.0',
                'notes': 'Manual',
              },
            },
          }));
        }
        await req.response.close();
      });

      final client = ThoonClient(ThoonOptions(
        org: 'acme',
        project: 'desktop',
        currentVersion: '1.0.0+build.7',
        platform: 'macos',
        arch: 'arm64',
        baseUrl: base,
      ));
      addTearDown(client.close);

      final r1 = await client.checkUpdate();
      expect(r1, isA<ThoonUpdateAvailable>());
      final avail = r1 as ThoonUpdateAvailable;
      expect(avail.release.version, '1.1.0');
      expect(avail.asset?.fileName, 'app.zip');
      expect(avail.etag, '"v1"');
      expect(avail.skew?.minVersion, '1.0.0');
      expect(avail.skew?.offered, isTrue);
      expect(seenQuery, contains('currentVersion=1.0.0%2Bbuild.7'));

      final r2 = await client.checkUpdate();
      expect(r2, isA<ThoonUpdateNotModified>());
      expect(seenIfNoneMatch, '"v1"');
      expect((r2 as ThoonUpdateNotModified).release?.version, '1.1.0');

      final r3 = await client.checkUpdate(ifNoneMatch: '"other"');
      expect(r3, isA<ThoonUpdateCurrent>());
      expect(r3.skew?.offered, isFalse);

      final r4 = await client.checkUpdate(ifNoneMatch: '"other"');
      expect(r4, isA<ThoonManualUpdateRequired>());
      final manual = r4 as ThoonManualUpdateRequired;
      expect(manual.minimumVersion, '1.5.0');
      expect(manual.latestVersion, '2.0.0');
      expect(manual.notes, 'Manual');
    });

    test('strips sensitive headers on cross-origin redirect and blocks bad schemes', () async {
      final s1 = await HttpServer.bind('127.0.0.1', 0);
      final s2 = await HttpServer.bind('127.0.0.1', 0);
      addTearDown(() => s1.close(force: true));
      addTearDown(() => s2.close(force: true));

      final base1 = 'http://127.0.0.1:${s1.port}';
      final base2 = 'http://127.0.0.1:${s2.port}';
      String? leakedLicense;
      String? leakedDevice;

      s1.listen((req) async {
        req.response.statusCode = HttpStatus.found;
        if (req.uri.path.contains('/bad/')) {
          req.response.headers.set('location', 'ftp://evil.example/file');
        } else {
          req.response.headers.set('location', '$base2/target');
        }
        await req.response.close();
      });
      s2.listen((req) async {
        leakedLicense = req.headers.value('x-license-key');
        leakedDevice = req.headers.value('x-device-id');
        req.response.statusCode = HttpStatus.noContent;
        await req.response.close();
      });

      final client = ThoonClient(ThoonOptions(
        org: 'acme',
        project: 'desktop',
        currentVersion: '1.0.0',
        baseUrl: base1,
        deviceId: 'dev-1',
        licenseKey: 'lic-1',
      ));
      addTearDown(client.close);

      final res = await client.checkUpdate();
      expect(res, isA<ThoonUpdateCurrent>());
      expect(leakedLicense, isNull);
      expect(leakedDevice, isNull);

      await expectLater(
        () => client.checkUpdate(channel: 'bad'),
        throwsA(isA<ThoonException>()),
      );
    });

    test('downloads verified bytes and writes atomically with cleanup on mismatch', () async {
      final server = await HttpServer.bind('127.0.0.1', 0);
      final tmpDir = await Directory.systemTemp.createTemp('thoon-dart-test-');
      addTearDown(() => server.close(force: true));
      addTearDown(() => tmpDir.delete(recursive: true));

      final base = 'http://127.0.0.1:${server.port}';
      final payload = utf8.encode('verified dart installer');
      final digest = sha256Hex(payload);
      String? sawAuth;

      server.listen((req) async {
        sawAuth = req.headers.value('x-license-key');
        req.response.statusCode = HttpStatus.ok;
        req.response.add(payload);
        await req.response.close();
      });

      final client = ThoonClient(ThoonOptions(
        org: 'acme',
        project: 'desktop',
        currentVersion: '1.0.0',
        baseUrl: base,
        licenseKey: 'secret',
      ));
      addTearDown(client.close);

      final asset = ThoonAsset(
        platform: 'darwin',
        arch: 'aarch64',
        kind: 'full',
        component: 'main',
        fileName: 'app.bin',
        sha256: 'sha256:${digest.toUpperCase()}',
        url: '$base/r/ast_1',
      );

      final bytes = await client.downloadVerified(asset);
      expect(bytes, payload);
      expect(sawAuth, isNull);

      final dest = File('${tmpDir.path}${Platform.pathSeparator}app.bin');
      await client.downloadVerifiedToFile(asset, dest);
      expect(await dest.readAsBytes(), payload);

      final badAsset = ThoonAsset(
        platform: 'darwin',
        arch: 'aarch64',
        kind: 'full',
        component: 'main',
        fileName: 'app.bin',
        sha256: '0' * 64,
        url: '$base/r/ast_1',
      );
      final badDest = File('${tmpDir.path}${Platform.pathSeparator}bad.bin');
      await expectLater(
        () => client.downloadVerifiedToFile(badAsset, badDest),
        throwsA(isA<ThoonException>()),
      );
      expect(await badDest.exists(), isFalse);
      final leftovers = tmpDir
          .listSync()
          .where((e) => e.path.split(Platform.pathSeparator).last.startsWith('.thoon-'));
      expect(leftovers, isEmpty);
    });

    test('fetches changelog with cursor and sends boot-ok/crash telemetry', () async {
      final server = await HttpServer.bind('127.0.0.1', 0);
      addTearDown(() => server.close(force: true));
      final base = 'http://127.0.0.1:${server.port}';
      String? clQuery;
      String? bootBody;
      var crashCalls = 0;

      server.listen((req) async {
        if (req.uri.path.endsWith('/changelog.json')) {
          clQuery = req.uri.query;
          req.response.statusCode = HttpStatus.ok;
          req.response.headers.contentType = ContentType.json;
          req.response.write(jsonEncode({
            'channel': 'stable',
            'releases': [
              {'id': 'r1', 'version': '1.2.0', 'url': 'http://evil.example/x'},
              {'id': 'r2', 'version': '1.1.0', 'url': 'https://thoon.dev/r/2'},
            ],
            'nextCursor': 'cur_2',
          }));
        } else if (req.uri.path.endsWith('/boot-ok')) {
          bootBody = await utf8.decoder.bind(req).join();
          req.response.statusCode = HttpStatus.accepted;
          req.response.headers.contentType = ContentType.json;
          req.response.write('{"accepted":true}');
        } else {
          crashCalls++;
          req.response.statusCode = HttpStatus.noContent;
        }
        await req.response.close();
      });

      final client = ThoonClient(ThoonOptions(
        org: 'acme',
        project: 'desktop',
        currentVersion: '1.0.0',
        baseUrl: base,
      ));
      addTearDown(client.close);

      final page = await client.getChangelog(since: '1.0.0', limit: 5, cursor: 'cur_1');
      expect(clQuery, contains('since=1.0.0'));
      expect(clQuery, contains('limit=5'));
      expect(clQuery, contains('cursor=cur_1'));
      expect(page.nextCursor, 'cur_2');
      expect(page.releases[0].url, isNull);
      expect(page.releases[1].url, 'https://thoon.dev/r/2');

      await client.reportStart(
        rollbackFromVersion: '1.0.1',
        rebootReason: 'ota_rollback',
      );
      expect(bootBody, contains('"rollbackFromVersion":"1.0.1"'));
      expect(bootBody, contains('"rebootReason":"ota_rollback"'));

      await client.reportCrash(const ThoonCrashReport(
        errorType: 'StateError',
        message: 'boom',
      ));
      await client.reportCrash(const ThoonCrashReport(
        errorType: 'StateError',
        message: 'ignored after 204',
      ));
      expect(crashCalls, 1);
    });

    test('enforces redirect hop limit, HTTPS->HTTP downgrade, edge locations, and POST semantics', () async {
      // HTTPS -> HTTP downgrade refused via fake client
      final fakeClient = ThoonClient(
        const ThoonOptions(
          org: 'acme',
          project: 'desktop',
          currentVersion: '1.0.0',
        ),
        httpClient: _FakeHttpClient(
          (method, uri) => _FakeHttpResponse(
            HttpStatus.found,
            _FakeHttpHeaders(<String, List<String>>{
              'location': <String>['http://127.0.0.1/downgrade'],
            }),
          ),
        ),
      );
      await expectLater(
        fakeClient.checkUpdate,
        throwsA(isA<ThoonException>()),
      );

      final server = await HttpServer.bind('127.0.0.1', 0);
      addTearDown(() => server.close(force: true));
      final base = 'http://127.0.0.1:${server.port}';
      final methods302 = <String>[];
      final bodies302 = <String>[];
      final methods307 = <String>[];
      final bodies307 = <String>[];

      server.listen((req) async {
        final path = req.uri.path;
        if (path.contains('/five/')) {
          req.response.statusCode = HttpStatus.found;
          req.response.headers.set('location', '/hop5/1');
        } else if (path.startsWith('/hop5/')) {
          final n = int.parse(path.substring('/hop5/'.length));
          if (n < 5) {
            req.response.statusCode = HttpStatus.found;
            req.response.headers.set('location', '/hop5/${n + 1}');
          } else {
            req.response.statusCode = HttpStatus.noContent;
          }
        } else if (path.contains('/six/')) {
          req.response.statusCode = HttpStatus.found;
          req.response.headers.set('location', '/hop6/1');
        } else if (path.startsWith('/hop6/')) {
          final n = int.parse(path.substring('/hop6/'.length));
          if (n < 6) {
            req.response.statusCode = HttpStatus.found;
            req.response.headers.set('location', '/hop6/${n + 1}');
          } else {
            req.response.statusCode = HttpStatus.noContent;
          }
        } else if (path.contains('/userinfo/')) {
          req.response.statusCode = HttpStatus.found;
          req.response.headers.set('location', 'https://u:p@cdn.example.com/a');
        } else if (path.contains('/remotehttp/')) {
          req.response.statusCode = HttpStatus.found;
          req.response.headers.set('location', 'http://evil.example/a');
        } else if (path == '/c/p302/boot-ok') {
          methods302.add(req.method);
          bodies302.add(await utf8.decoder.bind(req).join());
          req.response.statusCode = HttpStatus.found;
          req.response.headers.set('location', '/final302');
        } else if (path == '/final302') {
          methods302.add(req.method);
          bodies302.add(await utf8.decoder.bind(req).join());
          req.response.statusCode = HttpStatus.accepted;
          req.response.write('{"accepted":true}');
        } else if (path == '/c/p307/boot-ok') {
          methods307.add(req.method);
          bodies307.add(await utf8.decoder.bind(req).join());
          req.response.statusCode = HttpStatus.temporaryRedirect;
          req.response.headers.set('location', '/final307');
        } else if (path == '/final307') {
          methods307.add(req.method);
          bodies307.add(await utf8.decoder.bind(req).join());
          req.response.statusCode = HttpStatus.accepted;
          req.response.write('{"accepted":true}');
        } else {
          req.response.statusCode = HttpStatus.notFound;
        }
        await req.response.close();
      });

      final client = ThoonClient(ThoonOptions(
        org: 'acme',
        project: 'desktop',
        currentVersion: '1.0.0',
        baseUrl: base,
      ));
      addTearDown(client.close);

      expect(await client.checkUpdate(channel: 'five'), isA<ThoonUpdateCurrent>());
      await expectLater(() => client.checkUpdate(channel: 'six'), throwsA(isA<ThoonException>()));
      await expectLater(() => client.checkUpdate(channel: 'userinfo'), throwsA(isA<ThoonException>()));
      await expectLater(() => client.checkUpdate(channel: 'remotehttp'), throwsA(isA<ThoonException>()));

      final c302 = ThoonClient(ThoonOptions(
        org: 'acme',
        project: 'p302',
        currentVersion: '1.0.0',
        baseUrl: base,
      ));
      addTearDown(c302.close);
      await c302.reportStart();
      expect(methods302, <String>['POST', 'GET']);
      expect(bodies302[1], isEmpty);

      final c307 = ThoonClient(ThoonOptions(
        org: 'acme',
        project: 'p307',
        currentVersion: '1.0.0',
        baseUrl: base,
      ));
      addTearDown(c307.close);
      await c307.reportStart();
      expect(methods307, <String>['POST', 'POST']);
      expect(bodies307[1], bodies307[0]);
    });

    test('handles 429 Retry-After, 5xx oversized, malformed JSON, 304 mismatch, changelog 304, zero-telemetry symmetry, and PII scrubbing', () async {
      expect(normalizePlatform('win64'), 'windows');
      expect(isTrustedUrl('  https://api.thoon.dev/x  '), isTrue);

      final server = await HttpServer.bind('127.0.0.1', 0);
      final tmpDir = await Directory.systemTemp.createTemp('thoon-dart-5xx-');
      addTearDown(() => server.close(force: true));
      addTearDown(() => tmpDir.delete(recursive: true));
      final base = 'http://127.0.0.1:${server.port}';
      final futureDate = HttpDate.format(
        DateTime.now().toUtc().add(const Duration(seconds: 120)),
      );
      var clStep = 0;
      var mismatchStep = 0;
      var ztStartCalls = 0;
      var ztCrashCalls = 0;
      String? crashBody;

      server.listen((req) async {
        final path = req.uri.path;
        if (path.contains('/r429sec/')) {
          req.response.statusCode = HttpStatus.tooManyRequests;
          req.response.headers.set('retry-after', '30');
          req.response.write('slow down');
        } else if (path.contains('/r429date/')) {
          req.response.statusCode = HttpStatus.tooManyRequests;
          req.response.headers.set('retry-after', futureDate);
          req.response.write('wait');
        } else if (path.contains('/r500big/')) {
          req.response.statusCode = HttpStatus.internalServerError;
          req.response.add(List<int>.filled((1024 * 1024) + 64, 65));
        } else if (path.contains('/r200big/')) {
          req.response.statusCode = HttpStatus.ok;
          req.response.add(List<int>.filled((1024 * 1024) + 64, 65));
        } else if (path.contains('/badjson/')) {
          req.response.statusCode = HttpStatus.ok;
          req.response.write('{not-json');
        } else if (path.contains('/etagmismatch/')) {
          mismatchStep++;
          if (mismatchStep == 1) {
            req.response.statusCode = HttpStatus.ok;
            req.response.headers.set('etag', '"v1"');
            req.response.write('{"version":"1.1.0","notes":"","assets":[]}');
          } else {
            req.response.statusCode = HttpStatus.notModified;
            req.response.headers.set('etag', '"v2"');
          }
        } else if (path.endsWith('/changelog.json')) {
          clStep++;
          if (clStep == 2) {
            req.response.statusCode = HttpStatus.notModified;
          } else {
            req.response.statusCode = HttpStatus.ok;
            req.response.headers.set('etag', '"cl-1"');
            req.response.write('{"channel":"stable","releases":[],"nextCursor":null}');
          }
        } else if (path == '/r/fail502') {
          req.response.statusCode = HttpStatus.badGateway;
          req.response.write('bad gateway');
        } else if (path == '/c/zt204/boot-ok') {
          ztStartCalls++;
          req.response.statusCode = HttpStatus.noContent;
        } else if (path == '/c/zt202') {
          ztCrashCalls++;
          req.response.statusCode = HttpStatus.accepted;
          req.response.write('{"accepted":false,"reason":"zero_telemetry"}');
        } else if (path == '/c/pii') {
          crashBody = await utf8.decoder.bind(req).join();
          req.response.statusCode = HttpStatus.accepted;
          req.response.write('{"accepted":true}');
        } else {
          req.response.statusCode = HttpStatus.notFound;
        }
        await req.response.close();
      });

      final client = ThoonClient(ThoonOptions(
        org: 'acme',
        project: 'pii',
        currentVersion: '1.0.0',
        baseUrl: base,
      ));
      addTearDown(client.close);

      // 429 delta-seconds
      await expectLater(
        () => client.checkUpdate(channel: 'r429sec'),
        throwsA(
          isA<ThoonHttpException>()
              .having((e) => e.statusCode, 'statusCode', 429)
              .having((e) => e.retryAfter, 'retryAfter', const Duration(seconds: 30)),
        ),
      );

      // 429 HTTP-date
      await expectLater(
        () => client.checkUpdate(channel: 'r429date'),
        throwsA(
          isA<ThoonHttpException>()
              .having((e) => e.statusCode, 'statusCode', 429)
              .having((e) => e.retryAfter?.inSeconds ?? 0, 'retryAfter > 100', greaterThan(100)),
        ),
      );

      // Oversized 500 preserves statusCode 500
      await expectLater(
        () => client.checkUpdate(channel: 'r500big'),
        throwsA(
          isA<ThoonHttpException>().having((e) => e.statusCode, 'statusCode', 500),
        ),
      );

      // Oversized 200 and malformed JSON throw ThoonException
      await expectLater(() => client.checkUpdate(channel: 'r200big'), throwsA(isA<ThoonException>()));
      await expectLater(() => client.checkUpdate(channel: 'badjson'), throwsA(isA<ThoonException>()));

      // 304 with mismatched explicit ifNoneMatch does NOT return stale cached release
      final first = await client.checkUpdate(channel: 'etagmismatch');
      expect(first, isA<ThoonUpdateAvailable>());
      final second = await client.checkUpdate(channel: 'etagmismatch', ifNoneMatch: '"v2"');
      expect(second, isA<ThoonUpdateNotModified>());
      expect((second as ThoonUpdateNotModified).release, isNull);

      // Changelog 304
      final cl1 = await client.getChangelog();
      expect(cl1.notModified, isFalse);
      final cl2 = await client.getChangelog();
      expect(cl2.notModified, isTrue);
      expect(cl2.etag, '"cl-1"');

      // Download preflight and 5xx cleanup
      const badUrlAsset = ThoonAsset(
        platform: 'linux',
        arch: 'x86_64',
        kind: 'full',
        component: 'main',
        fileName: 'a.bin',
        sha256: 'aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa',
        url: 'http://evil.example/a.bin',
      );
      await expectLater(() => client.downloadVerified(badUrlAsset), throwsA(isA<ThoonException>()));

      final fail502Asset = ThoonAsset(
        platform: 'linux',
        arch: 'x86_64',
        kind: 'full',
        component: 'main',
        fileName: 'a.bin',
        sha256: 'a' * 64,
        url: '$base/r/fail502',
      );
      final dest = File('${tmpDir.path}${Platform.pathSeparator}a.bin');
      await expectLater(
        () => client.downloadVerifiedToFile(fail502Asset, dest),
        throwsA(isA<ThoonHttpException>().having((e) => e.statusCode, 'statusCode', 502)),
      );
      expect(tmpDir.listSync(), isEmpty);

      // Symmetric zero-telemetry: 204 on reportStart disables reportCrash; 202 on reportCrash disables reportStart
      final zt204 = ThoonClient(ThoonOptions(
        org: 'acme',
        project: 'zt204',
        currentVersion: '1.0.0',
        baseUrl: base,
      ));
      addTearDown(zt204.close);
      await zt204.reportStart();
      await zt204.reportCrash(const ThoonCrashReport(errorType: 'E', message: 'm'));
      expect(ztStartCalls, 1);

      final zt202 = ThoonClient(ThoonOptions(
        org: 'acme',
        project: 'zt202',
        currentVersion: '1.0.0',
        baseUrl: base,
      ));
      addTearDown(zt202.close);
      await zt202.reportCrash(const ThoonCrashReport(errorType: 'E', message: 'm'));
      await zt202.reportStart();
      expect(ztCrashCalls, 1);

      // Crash PII scrubbing
      await client.reportCrash(const ThoonCrashReport(
        errorType: 'RangeError',
        message: 'User alice@example.com with Bearer tok_999 at /Users/alice/app.dart',
        signature: 'sig:/home/bob/main.dart',
        stack: r'at C:\Users\carol\app.dart:12',
      ));
      expect(crashBody, isNotNull);
      expect(crashBody, isNot(contains('alice@example.com')));
      expect(crashBody, isNot(contains('tok_999')));
      expect(crashBody, isNot(contains('/Users/alice/')));
      expect(crashBody, isNot(contains('/home/bob/')));
      expect(crashBody, isNot(contains('carol')));
      expect(crashBody, contains('[REDACTED_EMAIL]'));
      expect(crashBody, contains('Bearer [REDACTED]'));
    });
  });
}
