"""Verify public CLI outputs with an independent ENVI reader."""

import argparse
import csv
import hashlib
from itertools import product
import json
import shutil
import time
from pathlib import Path
import subprocess
import tempfile
from urllib.error import HTTPError, URLError
from urllib.request import urlopen

import numpy as np
from spectral.io import envi


ROOT = Path(__file__).resolve().parents[1]
LAYOUT_AXES = {"bsq": (2, 0, 1), "bil": (0, 2, 1), "bip": (0, 1, 2)}
NEXT_LAYOUT = {"bsq": "bil", "bil": "bip", "bip": "bsq"}
ORDERS = ("little", "big")
GDAL_REV = "7a56080a6d30bab057ff70d2072eee974c1d2e10"
SOURCE = f"https://raw.githubusercontent.com/OSGeo/gdal/{GDAL_REV}/autotest/gdrivers/data/envi/"
PAIRS = (
    ("envi_rgbsmall_bsq", "img", "7f60ad61ab601bec10d05dddd3b3378269cecca3ce4c968697c24354c7fd9822", "1841dccf4d13624823bb6e97c4dc6496d8533a592e895d37dc5798b51863cb1f"),
    ("envi_rgbsmall_bil", "img", "0864aeac64c77cc89f967fc5534d5f14de95db189295eab7ad10956e29b9f123", "116fcf915852e5dbde609ca9aa756e5f68cdace4aeaa257f2cbb49c7cc5a358d"),
    ("envi_rgbsmall_bip", "img", "a0ae91b0ede4f7080ec87f1f7dc9dfb88443f2850aae60381f5cb0c1e026bf7e", "5437753dd0d2bbf8b0b392317c2268fc97cc3474010b5b31c7e6da0a69141c24"),
    ("uint16_envi_bigendian", "dat", "f25f2c82faa6253b1e299087b1cc078c6fefed76ce529f0d13e72c5c47d1f04c", "81642289441081bbca0a8bcb8214a825bb44ec0b2279f079c7a2129cae507e8e"),
)


def fixture(directory, name, checksum, download):
    path = directory / name
    if not path.exists() and download:
        for attempt in range(5):
            try:
                with urlopen(SOURCE + name, timeout=20) as response:
                    content = response.read(64 * 1024)
                break
            except (HTTPError, URLError, TimeoutError, OSError):
                if attempt == 4:
                    raise
                time.sleep(2**attempt)
        if hashlib.sha256(content).hexdigest() != checksum:
            raise ValueError(f"unexpected upstream bytes for {name}")
        path.write_bytes(content)
    if hashlib.sha256(path.read_bytes()).hexdigest() != checksum:
        raise ValueError(f"fixture checksum mismatch: {path}")
    return path


def cli(*args, expected=0):
    result = subprocess.run(
        ["node", "bin/moonenvi.mjs", *map(str, args)],
        cwd=ROOT, capture_output=True, text=True, timeout=20,
    )
    if result.returncode != expected:
        raise RuntimeError(f"{args[0]}: exit {result.returncode}, expected {expected}\n{result.stderr}")
    return result.stdout


def compare(before, out_hdr, out_data, layout, order):
    after = envi.open(str(out_hdr), str(out_data))
    np.testing.assert_array_equal(before.open_memmap(), after.open_memmap())
    assert before.shape == after.shape
    assert after.metadata["interleave"] == layout
    assert after.metadata["byte order"] == str(order)
    for key in before.metadata.keys() - {"interleave", "byte order"}:
        assert before.metadata[key] == after.metadata[key], key


def compare_spectrum(hdr, data):
    image = envi.open(str(hdr), str(data))
    values = image.open_memmap()
    positions = np.argwhere(np.any(values != values[0, 0], axis=2))
    y, x = map(int, positions[-1])
    result = dict(field.split("=") for field in cli("spectrum", hdr, data, x, y).split())
    byte_order = "big" if image.metadata["byte order"] == "1" else "little"
    assert result["order"] == byte_order
    assert int(result["bands"]) == image.shape[2]
    assert result["type"] == image.metadata["data type"]
    dtype = values.dtype.newbyteorder(">" if byte_order == "big" else "<")
    assert result["bytes"] == values[y, x].astype(dtype, copy=False).tobytes().hex()


def compare_crop(hdr, data, out, stem, image):
    out_hdr = out / f"{stem}-crop.hdr"
    out_data = out_hdr.with_suffix(".bin")
    ordered = list(reversed(range(image.shape[2])))
    cli("crop", hdr, data, out_hdr, out_data, 3, 4, 5, 6, ",".join(map(str, ordered)))
    cli("validate-strict", out_hdr, out_data)
    cropped = envi.open(str(out_hdr), str(out_data))
    expected = image.open_memmap()[4:10, 3:8, ordered]
    np.testing.assert_array_equal(np.array(cropped.open_memmap(), copy=True), expected)
    assert cropped.metadata["band names"] == [image.metadata["band names"][i] for i in ordered]
    source = image.metadata["map info"]
    target = cropped.metadata["map info"]
    assert target[:3] == [source[0], "1", "1"]
    np.testing.assert_allclose([float(target[3]), float(target[4])], [
        float(source[3]) + (4 - float(source[1])) * float(source[5]),
        float(source[4]) - (5 - float(source[2])) * float(source[6]),
    ])
    northwest = json.loads(cli("grid", hdr, "project", 3, 4))
    southeast = json.loads(cli("grid", hdr, "project", 7, 9))
    inverse = json.loads(cli("grid", hdr, "unproject", northwest["east"], northwest["north"]))
    np.testing.assert_allclose([inverse["x"], inverse["y"]], [3, 4])
    map_hdr = out / f"{stem}-map.hdr"
    map_data = map_hdr.with_suffix(".bin")
    cli("crop-map", hdr, data, map_hdr, map_data, northwest["east"], southeast["north"],
        southeast["east"], northwest["north"], ",".join(map(str, ordered)))
    mapped = envi.open(str(map_hdr), str(map_data))
    np.testing.assert_array_equal(np.array(mapped.open_memmap(), copy=True), expected)
    for child in (cropped, mapped):
        assert int(child.metadata["x start"]) == int(image.metadata.get("x start", 0)) + 3
        assert int(child.metadata["y start"]) == int(image.metadata.get("y start", 0)) + 4


def compare_quality(hdr, data, image):
    values = image.open_memmap()[:, :, 0]
    report = json.loads(cli("stats", hdr, data, 0))
    assert int(report["visited"]) == values.size
    assert int(report["valid"]) == values.size
    assert report["minimum"]["value"] == np.min(values)
    assert report["maximum"]["value"] == np.max(values)
    np.testing.assert_allclose(report["mean"], np.mean(values))
    np.testing.assert_allclose(report["standard_deviation"], np.std(values))


def check_batch(hdr, data, root):
    shutil.copyfile(hdr, root / "batch.hdr")
    shutil.copyfile(data, root / "batch.bin")
    (root / "short.bin").write_bytes(b"\x00")
    manifest = root / "batch.json"
    manifest.write_text(json.dumps({"version": 1, "pairs": [
        {"id": "valid", "header": "batch.hdr", "payload": "batch.bin"},
        {"id": "short", "header": "batch.hdr", "payload": "short.bin"},
        {"id": "missing", "header": "missing.hdr", "payload": "batch.bin"},
    ]}), encoding="utf-8")
    report = json.loads(cli("audit", manifest, expected=1))
    assert report["passed"] == 1 and report["failed"] == 2
    assert report["pairs"][0]["report"]["ok"]
    assert report["pairs"][1]["report"]["problems"][0]["code"] == "length_mismatch"
    assert report["pairs"][2]["io_problem"] == "ENOENT"


def check_wire_types(root):
    prefix = b"\x00ENVI\xff\x01"
    types = {1: "u1", 2: "i2", 3: "i4", 4: "f4", 5: "f8", 6: "c8", 9: "c16", 12: "u2", 13: "u4", 14: "i8", 15: "u8"}
    rng = np.random.default_rng(1209)
    for code, kind in types.items():
        dtype = np.dtype(kind)
        bits = bytearray(rng.bytes(24 * dtype.itemsize))
        if dtype.kind in "fc":
            lane = dtype.itemsize // (2 if dtype.kind == "c" else 1)
            words = np.frombuffer(bits, dtype=f"<u{lane}")
            exponent = 0x7FC00000 if lane == 4 else 0x7FF8000000000000
            words[:3] = [exponent | 0x1234, 1 << (lane * 8 - 1), 0]
        values = np.frombuffer(bits, dtype=dtype.newbyteorder("<")).reshape(2, 4, 3)
        for source_layout, (endian, source_order) in product(LAYOUT_AXES, enumerate(ORDERS)):
            letter = "<" if endian == 0 else ">"
            source = values.astype(dtype.newbyteorder(letter), copy=False)
            hdr = root / f"type-{code}-{source_layout}-{endian}.hdr"
            data = hdr.with_suffix(".raw")
            envi.write_envi_header(str(hdr), {
                "samples": 4, "lines": 2, "bands": 3, "file type": "ENVI Standard",
                "data type": code, "interleave": source_layout, "header offset": len(prefix),
                "byte order": endian, "band names": ["first", "second", "third"],
            })
            data.write_bytes(prefix + source.transpose(LAYOUT_AXES[source_layout]).tobytes())
            cli("validate-strict", hdr, data)
            for method, layout, order in (("rewrite", source_layout, source_order),
                                           ("convert", NEXT_LAYOUT[source_layout], ORDERS[1 - endian])):
                out_hdr = hdr.with_suffix(f".{method}.hdr")
                out_data = out_hdr.with_suffix(".raw")
                args = (layout, order) if method == "convert" else ()
                cli(method, hdr, data, out_hdr, out_data, *args)
                cli("validate-strict", out_hdr, out_data)
                actual = np.array(envi.open(str(out_hdr), str(out_data)).open_memmap(), copy=True)
                assert actual.dtype.str == np.dtype(kind).newbyteorder(
                    ">" if order == "big" else "<").str
                wire = actual.tobytes(order="C")
                assert wire == values.astype(actual.dtype, copy=False).tobytes(order="C")
                assert out_data.read_bytes()[:len(prefix)] == prefix
                expected_hex = actual[0, 0, :].tobytes().hex()
                assert cli("spectrum", out_hdr, out_data, 0, 0).strip().endswith("bytes=" + expected_hex)
                assert json.loads(cli("compare", hdr, data, out_hdr, out_data))["equal"]
    print("66 input combinations: every sample type, layout and byte order matched independent payloads")


def check_wide_integers(root):
    prefix = b"wide\x00\xff"
    signed = [-(1 << 63), -(1 << 63) + 1, (1 << 63) - 1, (1 << 53) + 1, -1, 0]
    unsigned = [(1 << 64) - 1, (1 << 64) - 2, (1 << 64) - 3, (1 << 53) + 1, 0, 1]
    for code, kind, samples in ((14, "i8", signed), (15, "u8", unsigned)):
        values = np.array(samples, dtype=kind).reshape(1, 3, 2)
        for layout, axis in LAYOUT_AXES.items():
            for order, letter in enumerate(("<", ">")):
                hdr = root / f"wide-{code}-{layout}-{order}.hdr"
                data = hdr.with_suffix(".bin")
                source = values.astype(np.dtype(letter + kind))
                envi.write_envi_header(str(hdr), {
                    "samples": 3, "lines": 1, "bands": 2, "file type": "ENVI Standard",
                    "data type": code, "interleave": layout, "header offset": len(prefix),
                    "byte order": order, "band names": ["A", "B"], "data ignore value": samples[0],
                    "x start": 100, "y start": 200, "pixel size": [30, 30],
                })
                data.write_bytes(prefix + source.transpose(axis).tobytes())
                cli("validate-strict", hdr, data)
                expected = [str(n) for n in samples[:2]]
                rows = json.loads(cli("extract", hdr, data, 0, 0, "json"))["spectrum"]
                assert [row["real"] for row in rows] == expected
                assert [row["no_data"] for row in rows] == [True, False]
                assert [row["real"] for row in csv.DictReader(cli("extract", hdr, data, 0, 0, "csv").splitlines())] == expected
                dest_layout = NEXT_LAYOUT[layout]
                for action, target_layout, endian in (("rewrite", layout, order), ("convert", dest_layout, 1 - order)):
                    dst = hdr.with_suffix(f".{action}.hdr")
                    raw = dst.with_suffix(".bin")
                    extra = (target_layout, ORDERS[endian]) if action == "convert" else ()
                    cli(action, hdr, data, dst, raw, *extra)
                    cli("validate-strict", dst, raw)
                    result = envi.open(str(dst), str(raw))
                    assert result.metadata["interleave"] == target_layout
                    assert result.metadata["byte order"] == str(endian)
                    assert result.metadata["data ignore value"] == str(samples[0])
                    assert np.array(result.open_memmap(), copy=True).reshape(-1).tolist() == samples
                    assert raw.read_bytes()[:len(prefix)] == prefix
                    assert json.loads(cli("compare", hdr, data, dst, raw))["equal"]
                    assert cli("spectrum", dst, raw, 0, 0).strip().endswith("bytes=" + source[0, 0].astype(
                        np.dtype(("<", ">")[endian] + kind)).tobytes().hex())
                dst = hdr.with_suffix(".crop.hdr")
                raw = dst.with_suffix(".bin")
                cli("crop", hdr, data, dst, raw, 1, 0, 2, 1, "1,0")
                cli("validate-strict", dst, raw)
                actual = envi.open(str(dst), str(raw))
                assert actual.metadata["band names"] == ["B", "A"]
                assert actual.metadata["x start"] == "101"
                assert actual.metadata["y start"] == "200"
                assert actual.metadata["pixel size"] == ["30", "30"]
                assert np.array(actual.open_memmap(), copy=True).tolist() == values[:, 1:, ::-1].tolist()
                stats = json.loads(cli("stats", hdr, data, 0))
                assert stats["no_data"] == "1"
                assert stats["minimum"]["value"] == str(min(samples[2::2]))
                assert stats["maximum"]["value"] == str(max(samples[2::2]))
                mean = float(stats["mean"])
                expected_mean = sum(samples[2::2]) / 2
                assert mean == expected_mean, (code, layout, order, mean, expected_mean)
        print(f"ENVI type {code}: all three input layouts and both byte orders passed exact 64-bit round trips")


def check_spectral_metadata(root):
    hdr, data = root / "spectral.hdr", root / "spectral.bin"
    values = np.array([[[30, -9999, 6]]], dtype="<i2")
    envi.write_envi_header(str(hdr), {
        "samples": 1, "lines": 1, "bands": 3, "file type": "ENVI Standard",
        "data type": 2, "interleave": "bip", "header offset": 0, "byte order": 0,
        "band names": ["Red", "Green", 'Blue "visible"'], "wavelength": [0.65, 0.55, 0.47],
        "wavelength units": "Micrometers", "fwhm": [0.03, 0.02, 0.01], "bbl": [1, 0, 1],
        "data ignore value": -9999, "data gain values": [0.5, 0.1, 2], "data offset values": [1, 2, -3],
    })
    data.write_bytes(values.tobytes())
    cli("validate-strict", hdr, data)
    assert json.loads(cli("bands", hdr, 465, 660, "nm")) == [0, 2]
    result = json.loads(cli("extract", hdr, data, 0, 0, "json", "calibrated"))
    assert [row["calibrated"] for row in result["spectrum"]] == [16, None, 9]
    assert [row["no_data"] for row in result["spectrum"]] == [False, True, False]
    expected = [values[0, 0, i:i+1].tobytes().hex() for i in (0, 2)]
    csv_rows = list(csv.DictReader(cli("extract", hdr, data, 0, 0, "csv", "good").splitlines()))
    assert [row["wire_hex"] for row in csv_rows] == expected
    assert csv_rows[1]["name"] == 'Blue "visible"'
    scan = json.loads(cli("scan", hdr, data, "all"))
    assert scan["total_samples"] == "3" and scan["no_data_samples"] == "1"
    assert [band["band"] for band in json.loads(cli("scan", hdr, data, "good"))["bands"]] == [0, 2]
    resampled = json.loads(cli("resample", hdr, data, 0, 0, 470, 650, 3, "nm", "calibrated"))
    assert [row["status"] for row in resampled["values"]] == ["exact", "invalid_endpoint", "exact"]
    assert [row["value"] for row in resampled["values"]] == [9, None, 16]
    print("Band selection, CSV quoting, calibration and NoData checked")


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--fixtures", type=Path, default=ROOT / ".dev/upstream")
    parser.add_argument("--fetch", action="store_true", help="fetch missing upstream fixtures")
    parser.add_argument("--int64-only", action="store_true", help="run the 64-bit acceptance case without downloads")
    options = parser.parse_args()
    work = ROOT / "_build"
    with tempfile.TemporaryDirectory(prefix="interop-", dir=work) as temp:
        out = Path(temp)
        if options.int64_only:
            check_wide_integers(out)
            return
        options.fixtures.mkdir(parents=True, exist_ok=True)
        for stem, ext, hdr_hash, data_hash in PAIRS:
            hdr = fixture(options.fixtures, stem + ".hdr", hdr_hash, options.fetch)
            data = fixture(options.fixtures, stem + "." + ext, data_hash, options.fetch)
            before = envi.open(str(hdr), str(data))
            assert cli("validate-strict", hdr, data).startswith("OK ")
            rewritten_hdr = out / "rewritten.hdr"
            rewritten_data = out / "rewritten.bin"
            cli("rewrite", hdr, data, rewritten_hdr, rewritten_data)
            cli("validate", rewritten_hdr, rewritten_data)
            assert data.read_bytes() == rewritten_data.read_bytes()
            compare(before, rewritten_hdr, rewritten_data, before.metadata["interleave"], before.metadata["byte order"])
            rewritten_hdr.unlink()
            rewritten_data.unlink()
            compare_crop(hdr, data, out, stem, before)
            compare_quality(hdr, data, before)
            for layout in ("bsq", "bil", "bip"):
                for order, target in enumerate(("little", "big")):
                    converted_hdr = out / f"{stem}-{layout}-{target}.hdr"
                    converted_data = converted_hdr.with_suffix(".bin")
                    cli("convert", hdr, data, converted_hdr, converted_data, layout, target)
                    cli("validate", converted_hdr, converted_data)
                    compare(before, converted_hdr, converted_data, layout, order)
                    compare_spectrum(converted_hdr, converted_data)
                    report = json.loads(cli("compare", hdr, data, converted_hdr, converted_data))
                    assert report["equal"] and int(report["compared_samples"]) == np.prod(before.shape)
            print(f"{stem}: default rewrite, six conversions and six spectra matched")
        existing = out / "existing.hdr"
        partial = out / "partial.bin"
        existing.write_text("keep me", encoding="utf-8")
        cli("rewrite", hdr, data, existing, partial, expected=1)
        assert existing.read_text(encoding="utf-8") == "keep me"
        assert not partial.exists()
        truncated = out / "truncated.bin"
        truncated.write_bytes(data.read_bytes()[:-1])
        cli("validate", hdr, truncated, expected=1)
        cli("spectrum", hdr, truncated, 0, 0, expected=1)
        check_batch(hdr, data, out)
        check_wire_types(out)
        check_wide_integers(out)
        check_spectral_metadata(out)
        print("Truncation rejected and existing outputs preserved")


if __name__ == "__main__":
    main()
