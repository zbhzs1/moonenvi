# MoonENVI

MoonENVI reads, validates, rewrites and converts uncompressed ENVI Standard raster pairs in MoonBit. It preserves sample bits and header metadata during full-image layout and byte-order changes. The library operates on bytes supplied by the caller. The command-line launcher uses Node.js for file I/O.

## Install the library

From a MoonBit module, run `moon add zbhzs1/moonenvi`. To reproduce version `0.2.3`, declare `"zbhzs1/moonenvi@0.2.3"` in the `import` block of `moon.mod`. The [library example](examples/library) shows the `moon.pkg` import and reads back a value above the JavaScript safe integer range. In this repository, run `moon run examples/library --target js --deny-warn` or `moon run examples/library --target wasm-gc --deny-warn`.

## Build and run the CLI

Development and the December acceptance snapshot require `moonc v1.0.0-rc3` or newer, plus Node.js 24. CI installs the current official MoonBit toolchain and fails if the compiler is below that minimum. Use a fresh destination path for each output.

```sh
moon check --target js --deny-warn
moon test --target js --deny-warn
moon build --debug --target js --deny-warn cmd/moonenvi
node bin/moonenvi.mjs validate image.hdr image.img
node bin/moonenvi.mjs validate-strict image.hdr image.img
node bin/moonenvi.mjs rewrite image.hdr image.img rewritten.hdr rewritten.img
node bin/moonenvi.mjs convert image.hdr image.img converted.hdr converted.img bip little
node bin/moonenvi.mjs spectrum image.hdr image.img 3 4
node bin/moonenvi.mjs crop image.hdr image.img crop.hdr crop.img 3 4 5 6 2,0
```

## Reproduce three workflows

After building, run `node examples/workflows.mjs _build/demo` with a new output directory. The script writes a synthetic raster pair, uses the public CLI, and asserts the outputs.

1. **Raster exchange.** Validate, rewrite and convert BIP little-endian to BIL big-endian. Compare all 12 sample bit patterns and the preserved metadata.
2. **Regional and spectral extraction.** Crop a map-coordinate rectangle, reorder two bands, and extract a pixel spectrum. Check the raster dimensions, source image origin, wavelengths, band names and values.
3. **Intake quality control.** Audit a manifest containing a complete pair and a truncated pair. Check structured diagnostics and the nonzero exit status for a partial failure.

The package API takes bytes or bounded range callbacks. `parse_header`, `Header::plan_transfer`, `Header::plan_crop_transfer`, `Header::spectrum_table` and `Header::scan_quality` are starting points. The Node launcher is available from the repository after a JS build.

## Current scope

- The compatibility target is the complete sample-type and storage-layout matrix for uncompressed ENVI Standard raster pairs. See the [compatibility and verification matrix](docs/envi-compatibility.md) for required fields, version coverage, extension boundaries and the standalone 64-bit acceptance case.
- ENVI Standard BSQ, BIL and BIP. Structural fields are required and sizes are checked against the payload, including nonzero offsets.
- All 11 sample types listed in the ENVI header reference: 1, 2, 3, 4, 5, 6, 9, 12, 13, 14 and 15. Complex endian conversion treats real and imaginary components separately. Types 14 and 15 are exact in the typed sample API and byte-preserving operations. `extract` and `stats` emit their raw values and extrema as decimal strings in JSON. `extract` CSV writes exact integer text. Mean, standard deviation, calibration and interpolation use `Double`.
- Validation checks header structure, supported layout and exact payload length. Unknown metadata fields remain available and are encoded again. The CLI limits UTF-8 headers to 1 MiB. Full rewrites and conversions use 4 MiB tiles and preserve any prefix bytes before the first sample. Use a separate output pair. If a command fails normally, the CLI discards the partial output.
- `spectrum` reads just the band samples at a zero-based `(x, y)` pixel. It prints the ENVI sample type, byte order, band count and sample bytes as hex. Its output-byte budget is 1 MiB, it uses 64-bit file offsets, and the full-payload memory limit does not apply. BIP reads adjacent bands in one range.
- `crop` takes zero-based window coordinates and zero-based band indices. Pass `all` for all bands. It writes BSQ in bounded 4 MiB tiles with the original byte order, remaps recognized band metadata, and updates a north-up map tie point and the parent-image origin (`x start` and `y start`, which default to zero when absent). A plan requiring more than 10 million read ranges or using an unsupported positioning model is rejected before creating an output. `validate-strict` also checks recognized header metadata. Both validation commands check the file length without reading the full payload.
- `stats image.hdr image.img 0` reports source coordinates for extrema and per-band counts, mean and population standard deviation in JSON. Its optional complex component is `real`, `imaginary` or `magnitude`.
- `audit manifest.json` checks a collection with paths relative to the manifest. For example, `{"version":1,"pairs":[{"id":"scene","header":"image.hdr","payload":"image.img"}]}`. The optional top-level `policy` supplies defaults that a pair can override. Supported keys are `expected_bands`, `expected_type`, `required_fields`, `require_wavelengths`, `require_map_info` and `max_file_bytes` (a decimal string). Any failed pair produces exit status 1 after the full report has been written.
- `compare left.hdr left.img right.hdr right.img` verifies decoded-coordinate sample bits, header metadata and prefix bytes. Lay out the files in any supported storage order. It reports mismatch counts and a limited list of pixel coordinates in JSON.
- `bands image.hdr` lists band metadata. Give it lower and upper wavelength bounds and a unit to select good bands in source order. `extract image.hdr image.img 3 4 csv` exports a typed pixel spectrum with the original sample bytes. Use `json` for JSON, `good` to omit bad bands or `calibrated` to include separately computed gain/offset values for real data.
- `grid` reports the bounds of north-up sample positions and maps between continuous pixel indices and coordinates in the header's CRS. `crop-map` selects samples within a closed rectangle given as `west south east north`. Coordinates follow the ENVI tie point. This profile covers forward and inverse coordinates in the same CRS and rejects rotated and non-affine positioning.
- `resample image.hdr image.img 3 4 450 700 51 nm raw 30` interpolates a real spectrum in nanometers on an explicit grid. It returns missing values and a reason at bad bands, NoData, out-of-range targets or intervals wider than the specified nanometer limit. `calibrated` applies per-band gain/offset with identity defaults. This is linear point interpolation.
- `scan image.hdr image.img good` reports per-band and aggregate quality counts with a shared I/O budget. `all` includes bad bands in the report. For complex rasters, choose a component as with `stats`.

## External round trips

With Python, NumPy and Spectral Python 0.26 installed, run `python tests/interop.py --fetch` after building. The test downloads four unchanged sample pairs from a fixed GDAL revision into `.dev/upstream`, verifies SHA-256, then compares shape, metadata and every pixel through the public CLI. Fixtures stay out of release packages. The parser follows the public [ENVI header documentation](https://www.nv5geospatialsoftware.com/docs/enviheaderfiles.html) and checks interoperability against [GDAL fixtures](https://github.com/OSGeo/gdal/tree/7a56080a6d30bab057ff70d2072eee974c1d2e10/autotest/gdrivers/data/envi) using [Spectral Python](https://github.com/spectralpython/spectral).

Released under the MIT license.
