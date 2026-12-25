"""Builds the tiny, fully original EPUB used by the offline parser tests."""

from __future__ import annotations

import binascii
import pathlib
import struct
import zipfile
import zlib


ROOT = pathlib.Path(__file__).resolve().parent.parent
OUT = ROOT / "test" / "fixtures" / "sample_epub.epub"


def png(width: int, height: int, top: tuple[int, int, int], bottom: tuple[int, int, int]) -> bytes:
    rows = bytearray()
    for y in range(height):
        t = y / max(1, height - 1)
        color = bytes(round(top[i] * (1 - t) + bottom[i] * t) for i in range(3))
        rows.append(0)
        rows.extend(color * width)
        # a pale horizon line near the middle
        if y == int(height * 0.62):
            for x in range(int(width * 0.12), int(width * 0.88)):
                rows[-(width - x) * 3] = 0
                rows[-(width - x) * 3 + 1] = 0
                rows[-(width - x) * 3 + 2] = 0
                # simple bright segment
            for x in range(int(width * 0.14), int(width * 0.86)):
                pos = len(rows) - (width - x) * 3
                rows[pos : pos + 3] = bytes((244, 241, 231))

    def chunk(kind: bytes, data: bytes) -> bytes:
        return (
            struct.pack(">I", len(data))
            + kind
            + data
            + struct.pack(">I", binascii.crc32(kind + data) & 0xFFFFFFFF)
        )

    return (
        b"\x89PNG\r\n\x1a\n"
        + chunk(b"IHDR", struct.pack(">IIBBBBB", width, height, 8, 2, 0, 0, 0))
        + chunk(b"IDAT", zlib.compress(bytes(rows), 9))
        + chunk(b"IEND", b"")
    )


CONTAINER = """<?xml version="1.0" encoding="UTF-8"?>
<container version="1.0" xmlns="urn:oasis:names:tc:opendocument:xmlns:container">
  <rootfiles>
    <rootfile full-path="OEBPS/content.opf" media-type="application/oebps-package+xml"/>
  </rootfiles>
</container>
"""

OPF = """<?xml version="1.0" encoding="UTF-8"?>
<package xmlns="http://www.idpf.org/2007/opf" version="3.0" unique-identifier="book-id" xml:lang="zh-CN">
  <metadata xmlns:dc="http://purl.org/dc/elements/1.1/">
    <dc:identifier id="book-id">urn:uuid:moli-test-book</dc:identifier>
    <dc:title>风中书简</dc:title>
    <dc:creator>林栖</dc:creator>
    <dc:language>zh-CN</dc:language>
    <meta property="dcterms:modified">2026-01-01T00:00:00Z</meta>
  </metadata>
  <manifest>
    <item id="nav" href="nav.xhtml" media-type="application/xhtml+xml" properties="nav"/>
    <item id="cover-image" href="images/cover.png" media-type="image/png" properties="cover-image"/>
    <item id="leaf" href="images/leaf.png" media-type="image/png"/>
    <item id="ch1" href="chapter1.xhtml" media-type="application/xhtml+xml"/>
    <item id="ch2" href="chapter2.xhtml" media-type="application/xhtml+xml"/>
    <item id="ch3" href="chapter3.xhtml" media-type="application/xhtml+xml"/>
  </manifest>
  <spine>
    <itemref idref="ch1"/>
    <itemref idref="ch2"/>
    <itemref idref="ch3"/>
  </spine>
</package>
"""

NAV = """<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE html>
<html xmlns="http://www.w3.org/1999/xhtml" xmlns:epub="http://www.idpf.org/2007/ops" xml:lang="zh-CN">
<head><title>目录</title></head>
<body>
  <nav epub:type="toc"><h1>风中书简</h1><ol>
    <li><a href="chapter1.xhtml">第一章 风起</a></li>
    <li><a href="chapter2.xhtml">第二章 海边的信</a></li>
    <li><a href="chapter3.xhtml">第三章 归途</a></li>
  </ol></nav>
</body>
</html>
"""

CH1 = """<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE html>
<html xmlns="http://www.w3.org/1999/xhtml" xml:lang="zh-CN">
<head><title>第一章 风起</title><link rel="stylesheet" href="styles/main.css"/></head>
<body>
  <section>
    <h1>第一章 风起</h1>
    <p>清晨的风从窗缝里进来，带着一点海盐的味道。她把桌上的信纸压好，听见远处的钟敲了七下。</p>
    <p>这是一封没有寄出的信。<br/>写它的时候，院子里的桂花还没有开。</p>
    <blockquote><p>有些路，要一个人慢慢走。</p><p>有些话，要等很多年才说得出口。</p></blockquote>
    <script>throw new Error("must never execute");</script>
    <p>她合上本子，把窗帘拉开了一半。</p>
  </section>
</body>
</html>
"""

CH2 = """<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE html>
<html xmlns="http://www.w3.org/1999/xhtml" xml:lang="zh-CN">
<head><title>第二章 海边的信</title></head>
<body>
  <h1>第二章 海边的信</h1>
  <p>午后，她带着那张淡蓝色的纸去了海边。</p>
  <figure><img src="images/leaf.png" alt="一片叶子"/><figcaption>潮水留下的痕迹</figcaption></figure>
  <h2>傍晚</h2>
  <p>潮水退去以后，沙滩上留下细细的纹路，像一封写给天空的回信。</p>
  <p>她把信折成一只小船，轻轻放进水里。</p>
</body>
</html>
"""

CH3 = """<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE html>
<html xmlns="http://www.w3.org/1999/xhtml" xml:lang="zh-CN">
<head><title>第三章 归途</title></head>
<body>
  <h1>第三章 归途</h1>
  <p>夜色落下来的时候，小镇的灯一盏接一盏亮了。</p>
  <hr/>
  <p>她走在回家的路上，口袋里装着那只被海水打湿的纸船。风停了，而她忽然觉得，明天会是一个好天气。</p>
</body>
</html>
"""


def main() -> None:
    OUT.parent.mkdir(parents=True, exist_ok=True)
    with zipfile.ZipFile(OUT, "w") as z:
        # EPUB requires the mimetype entry first and uncompressed.
        z.writestr("mimetype", "application/epub+zip", compress_type=zipfile.ZIP_STORED)
        z.writestr("META-INF/container.xml", CONTAINER, compress_type=zipfile.ZIP_DEFLATED)
        z.writestr("OEBPS/content.opf", OPF, compress_type=zipfile.ZIP_DEFLATED)
        z.writestr("OEBPS/nav.xhtml", NAV, compress_type=zipfile.ZIP_DEFLATED)
        z.writestr("OEBPS/chapter1.xhtml", CH1, compress_type=zipfile.ZIP_DEFLATED)
        z.writestr("OEBPS/chapter2.xhtml", CH2, compress_type=zipfile.ZIP_DEFLATED)
        z.writestr("OEBPS/chapter3.xhtml", CH3, compress_type=zipfile.ZIP_DEFLATED)
        z.writestr(
            "OEBPS/images/cover.png",
            png(60, 90, (36, 36, 34), (12, 12, 11)),
            compress_type=zipfile.ZIP_DEFLATED,
        )
        z.writestr(
            "OEBPS/images/leaf.png",
            png(96, 64, (169, 179, 160), (114, 131, 111)),
            compress_type=zipfile.ZIP_DEFLATED,
        )
    print(f"wrote {OUT} ({OUT.stat().st_size} bytes)")


if __name__ == "__main__":
    main()
