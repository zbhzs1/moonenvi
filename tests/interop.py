"""Verify public CLI outputs with an independent ENVI reader."""

import argparse
import hashlib
import json
import shutil
from pathlib import Path
import subprocess
import tempfile
from urllib.request import urlopen

import numpy as np
from spectral.io import envi


ROOT = Path(__file__).resolve().parents[1]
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
        with urlopen(SOURCE + name, timeout=20) as response:
            content = response.read(64 * 1024)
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
    np.testing.assert_array_equal(cropped.open_memmap(), expected)
    assert cropped.metadata["band names"] == [image.metadata["band names"][i] for i in ordered]
    source = image.metadata["map info"]
    target = cropped.metadata["map info"]
    assert target[:3] == [source[0], "1", "1"]
    np.testing.assert_allclose([float(target[3]), float(target[4])], [
        float(source[3]) + (4 - float(source[1])) * float(source[5]),
        float(source[4]) - (5 - float(source[2])) * float(source[6]),
    ])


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


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--fixtures", type=Path, default=ROOT / ".dev/upstream")
    parser.add_argument("--fetch", action="store_true", help="fetch missing upstream fixtures")
    options = parser.parse_args()
    options.fixtures.mkdir(parents=True, exist_ok=True)
    work = ROOT / "_build"
    with tempfile.TemporaryDirectory(prefix="interop-", dir=work) as temp:
        out = Path(temp)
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
        print("Truncation rejected and existing outputs preserved")


if __name__ == "__main__":
    main()
