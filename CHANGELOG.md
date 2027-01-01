# Changelog

## 0.1.0

- Initial experimental release of the zero-dependency Thoon Dart & Flutter SDK (`dart:io`).
- Update checks (`generic.json`), bounded ETag/304 caching, structured 426 handling, 429 `Retry-After` parsing, and comma-folded skew headers.
- Streaming SHA-256 verified downloads with atomic file rename and safe 5-hop redirect handling.
- Crash Guard telemetry (`reportStart`, `reportCrash`) with PII scrubbing and symmetric zero-telemetry auto-disable.
