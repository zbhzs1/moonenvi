///|
fn sample_header(
  samples~ : Int32 = 2,
  lines~ : Int32 = 2,
  bands~ : Int32 = 2,
  offset~ : Int64 = 0L,
  code~ : Int32 = 1,
  metadata~ : String = "",
) -> String {
  "ENVI\nsamples = \{samples}\nlines = \{lines}\nbands = \{bands}\nheader offset = \{offset}\nfile type = ENVI Standard\ndata type = \{code}\ninterleave = bsq\nbyte order = 0\n\{metadata}"
}

///|
test "preserve multiline ENVI metadata and normalize CRLF" {
  let header = parse_header(
    sample_header(
      metadata="; note\r\nBand Names = {\r\nred,\r\nblue}\r\nwavelength units = Nanometers\r\n",
    ),
  )
  let reread = parse_header(header.encode())
  assert_true(reread.metadata[0] == ("band names", "{\r\nred,\r\nblue}"))
  assert_true(reread.metadata[1] == ("wavelength units", "Nanometers"))
}

///|
fn[T] error_of(run : () -> T raise EnviError) -> EnviError? {
  try {
    ignore(run())
    None
  } catch {
    error => Some(error)
  }
}

///|
test "reject case insensitive duplicate and unterminated braced values" {
  guard error_of(() => parse_header(sample_header(metadata="SAMPLES = 2\n")))
    is Some(InvalidHeader(_, _)) else {
    fail("expected a duplicate field error")
  }
  guard error_of(() => {
      parse_header(sample_header(metadata="description = {unfinished"))
    })
    is Some(InvalidHeader(_, _)) else {
    fail("expected an unterminated value error")
  }
}

///|
test "reject oversized dimensions and unsupported type" {
  guard error_of(() => {
      parse_header(
        sample_header(samples=2147483647, lines=2147483647, bands=4, code=9),
      )
    })
    is Some(SizeOverflow) else {
    fail("expected checked byte arithmetic")
  }
  guard error_of(() => parse_header(sample_header(code=14)))
    is Some(Unsupported(_)) else {
    fail("type 14 is outside this interoperability profile")
  }
}

///|
test "require exact payload length including the offset" {
  let text = sample_header(offset=2L)
  guard error_of(() => Raster::open(text, b"123456789"))
    is Some(PayloadLength(10L, 9L)) else {
    fail("expected a truncated input error")
  }
  guard error_of(() => Raster::open(text, b"12345678901"))
    is Some(PayloadLength(10L, 11L)) else {
    fail("expected a trailing bytes error")
  }
}

///|
test "convert all layouts with distinct band and line values" {
  let raster = Raster::open(
    sample_header(),
    b"\x01\x02\x03\x04\x11\x12\x13\x14",
  )
  let bip = raster.convert_layout(Bip, LittleEndian)
  let bil = bip.convert_layout(Bil, LittleEndian)
  assert_true(bip.payload() == b"\x01\x11\x02\x12\x03\x13\x04\x14")
  assert_true(bil.payload() == b"\x01\x02\x11\x12\x03\x04\x13\x14")
  assert_true(
    bil.convert_layout(Bsq, LittleEndian).payload() == raster.payload(),
  )
  assert_true(bil.sample(1, 0, 1).to_owned() == b"\x12")
  guard error_of(() => bip.sample(2, 0, 0)) is Some(OutOfBounds) else {
    fail("expected out-of-bounds error")
  }
}

///|
test "complex endian conversion swaps components separately and preserves prefix" {
  let h = sample_header(samples=1, lines=1, bands=1, offset=2L, code=6)
  let raster = Raster::open(h, b"AB\x01\x02\x03\x04\x11\x12\x13\x14")
  let big = raster.convert_layout(Bip, BigEndian)
  assert_true(big.payload() == b"AB\x04\x03\x02\x01\x14\x13\x12\x11")
  let reread = Raster::open(big.header().encode(), big.payload())
  assert_true(reread.header().byte_order == BigEndian)
  assert_true(
    reread.convert_layout(Bsq, LittleEndian).payload() == raster.payload(),
  )
}

///|
test "spectrum ranges read only the selected pixel's bands" {
  let raster = Raster::open(
    sample_header(offset=2L),
    b"AB\x01\x02\x03\x04\x11\x12\x13\x14",
  )
  let expected = [(5L, 9L), (7L, 9L), (8L, 9L)]
  for index, layout in [Bsq, Bil, Bip] {
    let view = raster.convert_layout(layout, LittleEndian)
    let calls = []
    let bytes = view
      .header()
      .read_spectrum(1, 1, (offset, count) => {
        calls.push((offset, count))
        let start = offset.to_int()
        view.payload()[start:start + count].to_owned()
      })
    assert_true(bytes == b"\x04\x14")
    let (first, next) = expected[index]
    if layout == Bip {
      assert_true(calls == [(first, 2)])
    } else {
      assert_true(calls == [(first, 1), (next, 1)])
    }
  }
}

///|
test "bounded reads reject short callback results and keep 64-bit offsets" {
  let header = parse_header(sample_header(offset=5000000000L))
  let mut offset_seen = 0L
  let result = header.read_spectrum(0, 0, (offset, _) => {
    offset_seen = offset
    b""
  }) catch {
    PayloadLength(1L, 0L) => b"short read"
    error => raise error
  }
  assert_true(offset_seen == 5000000000L)
  assert_true(result == b"short read")
  let over_budget = header.read_spectrum(
    0,
    0,
    (_, _) => fail("must not read before checking budget"),
    max_bytes=1,
  ) catch {
    InvalidField("spectrum", _) => b"blocked"
    error => raise error
  }
  assert_true(over_budget == b"blocked")
}
