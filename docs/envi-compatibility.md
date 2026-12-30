# ENVI Standard Compatibility and Verification

## Target

Read and write uncompressed `ENVI Standard` raster pairs with every sample type listed in the NV5 header reference, all three interleaves, either byte order and any supported nonnegative header offset. Validation checks the eight required fields listed below and the exact raster size. Default rewrite and storage conversion preserve every sample's bit pattern, header metadata values and the binary prefix. Cropping produces a new unpadded BSQ raster and updates the metadata associated with the selected window and bands.

| Format behavior | Coverage | Verification |
| --- | --- | --- |
| Required header fields | `samples`, `lines`, `bands`, `header offset`, `file type`, `data type`, `interleave`, `byte order` | Header and size tests, `validate-strict` on external pairs |
| Scalar sample types | 1 byte, 2 signed 16-bit, 3 signed 32-bit, 4 float32, 5 float64, 12 unsigned 16-bit, 13 unsigned 32-bit, 14 signed 64-bit, 15 unsigned 64-bit | Typed round trips, independent NumPy payloads and Spectral Python rereads |
| Complex sample types | 6 complex float32 pairs, 9 complex float64 pairs | Component-wise endian swapping, exact IEEE bit patterns |
| Storage | BSQ, BIL, BIP and byte order 0 or 1, with zero or nonzero header offset | Known payloads, conversion and comparison, independent rereads |
| Optional metadata | Preserve metadata values across whole-image operations. Validate recognized spectral, display and spatial fields. On crop, remap per-band fields, the north-up tie point and `x start` or `y start` parent-image coordinates, using zero when a start field is absent. | GDAL inputs and synthetic metadata cases, window tests, exact 64-bit NoData tests |

The NV5 [header field reference](https://www.nv5geospatialsoftware.com/docs/enviheaderfiles.html) explicitly lists codes 14 and 15. Its [image file overview](https://www.nv5geospatialsoftware.com/docs/ENVIImageFiles.html) describes more limited 64-bit support. The 64-bit interoperability evidence here applies to Spectral Python 0.26 and NumPy, the independent implementations used in the tests.

This specification targets standard raster pairs. Other ENVI file types, compressed or frame-padded storage, and GIS reprojection require separate format support. Optional metadata can be preserved without interpreting it. Georeferenced crops require north-up map coordinates; rotated or other unsupported models return a diagnostic before creating an output instead of moving a raster while leaving incorrect georeferencing.

## Milestones and acceptance

| Milestone | Deliverable | Check |
| --- | --- | --- |
| `0.1.0` | Original nine data types, layout and endian conversion, bounded windows and spectra, batch intake audit | Four unchanged GDAL sample pairs, independently reopened after rewrite and conversion |
| `0.2.0` | Add exact signed and unsigned 64-bit data types to validation, read/write, exchange, crop, spectral export and quality reports | Independent 64-bit case below, all 11 types run through the full interoperability suite |
| `0.2.1` | Preserve parent-image coordinates on crop and compute 64-bit means from exact integer sums before conversion to `Double` | Regression tests, 66 independent inputs covering every type, layout and byte order, plus the installed library example |
| `0.2.3` | Preserve the parent-image origin on crop even when ENVI start fields default to zero | Crop of four unchanged GDAL inputs, public workflow example, and repeated-crop regression test |
| Final acceptance | Reproduce the three workflow examples and the full compatibility suite on the submitted revision. Verify CI for that revision and install the exact release in an empty consumer. | Public commit, matching Windows and Ubuntu Actions, Mooncakes version and CLI output |

## 64-bit acceptance case

```sh
moon build --debug --target js --deny-warn cmd/moonenvi
python -m pip install numpy==2.5.5 spectral==0.26
python tests/interop.py --int64-only
```

The script constructs 12 input pairs using Spectral Python headers and NumPy payloads. It covers both 64-bit types, each source layout, both byte orders and a nonzero prefix. The values include `-9223372036854775808`, its immediate neighbor, `9223372036854775807`, `18446744073709551615` and neighboring values, and `9007199254740993`.

Each case runs strict validation, exact JSON/CSV extraction, default rewrite, layout and endian conversion, prefix and sample-bit comparison, band-reordered crop and quality statistics. Spectral Python reopens the outputs and compares the integer values exactly. Quality checks confirm the ignore marker and extrema are still distinct at magnitudes where adjacent integers round to the same `Double`.

Run `python tests/interop.py --fetch` for the same case together with the all-type matrix and unchanged GDAL inputs. Run `node examples/workflows.mjs _build/demo` for the three workflow examples after building the CLI.
