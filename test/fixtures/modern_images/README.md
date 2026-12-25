# Real AVIF / HEIC fixtures — libheif examples

Source repository: https://github.com/strukturag/libheif
Upstream files: `examples/example.avif` and `examples/example.heic` (master).
License for the upstream project is in `COPYING-libheif.txt`.

| File | Bytes | SHA-256 | Decoded size on this Flutter engine |
|---|---:|---|---|
| `example.avif` | 113,604 | `54a0dc31d02b6f5d9d4b66027d4787861b7af15ffd8fab8eab963d10c5411469` | 800 × 533 |
| `example.heic` | 718,114 | `7f8b363e4936c0666a25f64f3a92fda10bd8e5453be4592530b65a55dd98f3f2` | 1280 × 854 |

These are real encoder outputs (not synthetic ftyp headers). The fixture
test checks that the same bytes sniffed by the app are actually decoded by
the installed Flutter engine. Android device codec availability is a platform
capability and is not implied by this desktop-engine test.

URLs:

- https://raw.githubusercontent.com/strukturag/libheif/master/examples/example.avif
- https://raw.githubusercontent.com/strukturag/libheif/master/examples/example.heic
