/// Minimal zero-dependency Thoon client for Dart and Flutter apps.
/// Supports `generic.json` update checks (with ETag/304 and structured 426),
/// streaming SHA-256 verified downloads, changelogs, appcast URLs, `boot-ok`,
/// and Crash Guard reporting using `dart:io` only.
library;

export 'src/client.dart' show ThoonClient, defaultBaseUrl;
export 'src/models.dart'
    show
        ThoonAsset,
        ThoonChangelogEntry,
        ThoonChangelogPage,
        ThoonCrashReport,
        ThoonException,
        ThoonFeedUrls,
        ThoonHttpException,
        ThoonManualUpdateRequired,
        ThoonOptions,
        ThoonRelease,
        ThoonSkew,
        ThoonUpdateAvailable,
        ThoonUpdateCurrent,
        ThoonUpdateNotModified,
        ThoonUpdateResult;
export 'src/platform.dart'
    show isTrustedUrl, normalizeArch, normalizePlatform, selectAsset;
export 'src/sha256.dart' show Sha256Digest, sha256Hex;
