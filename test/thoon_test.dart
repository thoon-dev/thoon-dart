import 'dart:convert';
import 'dart:io';

import 'package:test/test.dart';
import 'package:thoon/thoon.dart';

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
  });
}
