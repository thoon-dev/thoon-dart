# Thoon SDK for Dart and Flutter

Update checks and Crash Guard reports for Dart and Flutter apps that are published with [Thoon](https://thoon-docs.thoon.workers.dev). It uses `dart:io` and no packages, so it does not run on the web.

> [!WARNING]
> Experimental, before v1. The API can still change. The package is not on pub.dev yet.

```yaml
dependencies:
  thoon:
    git: https://github.com/thoon-dev/thoon-dart
```

```dart
import 'package:thoon/thoon.dart';

final client = ThoonClient(const ThoonOptions(
  org: 'acme',
  project: 'desktop',
  channel: 'stable',
  currentVersion: '1.2.0',
  deviceId: 'install-uuid',
  baseUrl: 'https://thoon-api.thoon.workers.dev',
));

// For the auto_updater and upgrader packages
final feedUrl = client.appcastUrl();

final result = await client.checkUpdate();
if (result.status == 'available') {
  print('Update available: ${result.release?.version}');
}

await client.reportBootOk();
await client.reportCrash(const ThoonCrashReport(
  errorType: 'FlutterError',
  message: 'boom',
  signature: 'flutter:main.dart:42',
));
```

`baseUrl` defaults to `https://api.thoon.dev`, which is not live yet. Until it is, set it to `https://thoon-api.thoon.workers.dev`.

## Check

```bash
dart pub get
dart analyze
```

## Other languages

[TypeScript](https://github.com/thoon-dev/thoon-ts) · [Go](https://github.com/thoon-dev/thoon-go) · [Rust](https://github.com/thoon-dev/thoon-rs) · [Swift](https://github.com/thoon-dev/thoon-swift) · [Python](https://github.com/thoon-dev/thoon-python) · [.NET](https://github.com/thoon-dev/thoon-dotnet) · [Java and Kotlin](https://github.com/thoon-dev/thoon-java) · [C++](https://github.com/thoon-dev/thoon-cpp)

[Docs](https://thoon-docs.thoon.workers.dev) · [CLI and GitHub Actions](https://github.com/thoon-dev/thoon) · [Examples](https://github.com/thoon-dev/examples)

## License

[MIT](LICENSE)
