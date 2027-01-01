# Thoon SDK for Dart and Flutter

Update checks, verified downloads, changelogs, appcast URLs, and Crash Guard reports for Dart and Flutter desktop, mobile, and CLI apps distributed with [Thoon](https://thoon.dev). Zero external runtime dependencies (`dart:io` only; not for web).

> [!WARNING]
> Experimental, before v1. The API can still change. There is no tagged version yet.

```yaml
dependencies:
  thoon:
    git: https://github.com/thoon-dev/thoon-dart
```

```dart
import 'dart:io';
import 'package:thoon/thoon.dart';

final client = ThoonClient(const ThoonOptions(
  org: 'acme',
  project: 'desktop',
  channel: 'stable',
  currentVersion: '1.2.0',
  deviceId: 'install-uuid',
));

// For auto_updater / upgrader
final feedUrl = client.appcastUrl();

final result = await client.checkUpdate();
switch (result) {
  case ThoonUpdateAvailable(:final release, :final asset):
    if (asset != null) {
      await client.downloadVerifiedToFile(asset, File('update.zip'));
    }
    stdout.writeln('Update available: ${release.version}');
  case ThoonManualUpdateRequired(:final minimumVersion, :final notes):
    stdout.writeln('Manual update required ($minimumVersion): $notes');
  case ThoonUpdateCurrent():
  case ThoonUpdateNotModified():
    break;
}

final changelog = await client.getChangelog(limit: 10);
await client.reportStart();
client.close();
```

## Test

```bash
dart pub get
dart analyze --fatal-infos
dart test
```

## Other languages

[TypeScript](https://github.com/thoon-dev/thoon-ts) · [Go](https://github.com/thoon-dev/thoon-go) · [Rust](https://github.com/thoon-dev/thoon-rs) · [Swift](https://github.com/thoon-dev/thoon-swift) · [Python](https://github.com/thoon-dev/thoon-python) · [.NET](https://github.com/thoon-dev/thoon-dotnet) · [Java and Kotlin](https://github.com/thoon-dev/thoon-java) · [C++](https://github.com/thoon-dev/thoon-cpp)

[Thoon](https://thoon.dev) · [Docs](https://docs.thoon.dev) · [CLI and GitHub Actions](https://github.com/thoon-dev/thoon) · [Examples](https://github.com/thoon-dev/examples)

## License

[MIT](LICENSE)
