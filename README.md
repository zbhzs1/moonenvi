# MoonENVI

MoonENVI reads, validates, rewrites and converts uncompressed ENVI Standard raster pairs in MoonBit. It preserves sample bits and header metadata during full-image layout and byte-order changes. The library operates on bytes supplied by the caller. The command-line launcher uses Node.js for file I/O.

## Build and run

Development uses `moonc v1.0.0-rc2+ca74ebe6d`, `moon 0.1.20261207`, and Node.js 24. Use a fresh destination path for each output.

```sh
moon check --target js
moon test --target js
moon build --debug --target js cmd/moonenvi
node bin/moonenvi.mjs validate image.hdr image.img
node bin/moonenvi.mjs validate-strict image.hdr image.img
node bin/moonenvi.mjs rewrite image.hdr image.img rewritten.hdr rewritten.img
node bin/moonenvi.mjs convert image.hdr image.img converted.hdr converted.img bip little
node bin/moonenvi.mjs spectrum image.hdr image.img 3 4
node bin/moonenvi.mjs crop image.hdr image.img crop.hdr crop.img 3 4 5 6 2,0
```

## Current scope

- ENVI Standard BSQ, BIL and BIP. Structural fields are required and sizes are checked against the payload, including nonzero offsets.
- Data types 1, 2, 3, 4, 5, 6, 9, 12 and 13. Complex endian conversion treats real and imaginary components separately. Compression and type codes 14 and 15 are outside this initial profile.
- Validation checks header structure, supported layout and exact payload length. Unknown metadata fields remain available and are encoded again. The CLI limits UTF-8 headers to 1 MiB. Full rewrites and conversions use 4 MiB tiles and preserve any prefix bytes before the first sample. Use a separate output pair. If a command fails normally, the CLI discards the partial output.
- `spectrum` reads just the band samples at a zero-based `(x, y)` pixel. It prints the ENVI sample type, byte order, band count and sample bytes as hex. Its output-byte budget is 1 MiB, it uses 64-bit file offsets, and the full-payload memory limit does not apply. BIP reads adjacent bands in one range.
- `crop` takes zero-based window coordinates and zero-based band indices. Pass `all` for all bands. It exports BSQ with the original byte order, remaps recognized band metadata, and updates a north-up map tie point. Unsupported positioning models raise a diagnostic before export. `validate-strict` also checks recognized header metadata. Both validation commands check the file length without reading the full payload.
- `stats image.hdr image.img 0` reports source coordinates for extrema and per-band counts, mean and population standard deviation in JSON. Its optional complex component is `real`, `imaginary` or `magnitude`.
- `audit manifest.json` checks a collection with paths relative to the manifest. For example, `{"version":1,"pairs":[{"id":"scene","header":"image.hdr","payload":"image.img"}]}`. The optional top-level `policy` supplies defaults that a pair can override. Supported keys are `expected_bands`, `expected_type`, `required_fields`, `require_wavelengths`, `require_map_info` and `max_file_bytes` (a decimal string). Any failed pair produces exit status 1 after the full report has been written.
- `compare left.hdr left.img right.hdr right.img` verifies decoded-coordinate sample bits, header metadata and prefix bytes. Lay out the files in any supported storage order. It reports mismatch counts and a limited list of pixel coordinates in JSON.
- `bands image.hdr` lists band metadata. Give it lower and upper wavelength bounds and a unit to select good bands in source order. `extract image.hdr image.img 3 4 csv` exports a typed pixel spectrum with the original sample bytes. Use `json` for JSON, `good` to omit bad bands or `calibrated` to include separately computed gain/offset values for real data.

## External round trips

With Python, NumPy and Spectral Python 0.26 installed, run `python tests/interop.py --fetch` after building. The test downloads four unchanged sample pairs from a fixed GDAL revision into `.dev/upstream`, verifies SHA-256, then compares shape, metadata and every pixel through the public CLI. Fixtures stay out of release packages. The parser follows the public [ENVI header documentation](https://www.nv5geospatialsoftware.com/docs/enviheaderfiles.html) and checks interoperability against [GDAL fixtures](https://github.com/OSGeo/gdal/tree/7a56080a6d30bab057ff70d2072eee974c1d2e10/autotest/gdrivers/data/envi) using [Spectral Python](https://github.com/spectralpython/spectral).

Released under the MIT license.
