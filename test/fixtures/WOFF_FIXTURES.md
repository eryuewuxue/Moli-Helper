# WOFF decoder test fonts

These are tiny, modified subsets of Quicksand, used only to exercise
`lib/import/woff2_decoder.dart`. They are not the original, complete font.

Original: Quicksand (https://github.com/andrew-paglinawan/QuicksandFamily),
Copyright 2019 The Quicksand Project Authors, SIL Open Font License 1.1.
The complete license and copyright notice are in `OFL-quicksand.txt`.

The modified test font is renamed to "Woff2 Decoder Fixture" (away from
the OFL Reserved Font Name). It was produced with fontTools 4.63.0:
instantiate the variable font at `wght=400`, subset it to the test text
below, and save it as WOFF1/WOFF2. It keeps 92 glyphs (35 composite glyphs,
89 hMetrics, short loca, indexToLocFormat 0) and contains no glyph
instructions.

```text
Hola! WÖFF2 0123456789 AÁÉÍÓÚáéíóúÑñÇçÅåÄäÖöÜüßİı—…“”‘’ éñ
```

- `woff2_fixture.woff2`: Brotli-compressed WOFF2; glyf and loca use the
  standard WOFF2 transform, hmtx is stored unchanged.
- `woff2_hmtx_fixture.woff2`: the same font, with the WOFF2 hmtx transform
  additionally enabled (transformedTables = {'glyf', 'loca', 'hmtx'}).
- `woff1_fixture.woff`: the same font wrapped in WOFF 1.0 zlib streams.

Use only these fixtures for decoding tests; replace them rather than
adding a full-size font to the repository.
