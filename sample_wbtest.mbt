///|
test "typed samples round trip without losing integer or floating bits" {
  let values : Array[Sample] = [
    U8(b'\xff'),
    I16(-32768),
    I16(32767),
    I32(-2147483648),
    U16(65535U),
    U32(4294967295U),
    I64(-9223372036854775808L),
    I64(9223372036854775807L),
    U64(18446744073709551615UL),
    F32(0x80000000U),
    F32(0x7fc00025U),
    F64(0x7ff8000000000123UL),
    C32(0x3f800000U, 0x40000000U),
    C64(0x8000000000000000UL, 0x7ff0000000000000UL),
  ]
  for value in values {
    for order in [BigEndian, LittleEndian] {
      let encoded = value.encode(order)
      assert_true(value.sample_type().decode(encoded[:], order) == value)
    }
  }
  assert_true(U32(0x01020304U).encode(BigEndian) == b"\x01\x02\x03\x04")
  assert_true(U32(0x01020304U).encode(LittleEndian) == b"\x04\x03\x02\x01")
  assert_true(C32(0x3f800000U, 0x40000000U).components() == (1.0, 2.0))
  guard error_of(() => I16(-32769).encode(LittleEndian))
    is Some(InvalidField("sample", _)) else {
    fail("out of range signed sample accepted")
  }
}

///|
test "typed 64-bit raster writes recover adjacent large integers" {
  let h = parse_header(
    sample_header(samples=2, lines=1, bands=1, code=15, offset=2L),
  )
  let image = h.encode_samples((x, _, _) => {
    U64(9007199254740992UL + x.to_uint64())
  })
  assert_true(image.get_sample(0, 0, 0) == U64(9007199254740992UL))
  assert_true(image.get_sample(1, 0, 0) == U64(9007199254740993UL))
  let converted = image.convert_layout(Bip, BigEndian)
  assert_true(
    converted.payload() ==
    b"\x00\x00\x00\x20\x00\x00\x00\x00\x00\x00\x00\x20\x00\x00\x00\x00\x00\x01",
  )
}

///|
test "encode typed raster through band order and nonzero offset" {
  let h = {
    ..parse_header(sample_header(code=12, offset=3L)),
    interleave: Bip,
    byte_order: BigEndian,
  }
  let raster = h.encode_samples((x, y, band) => {
    U16((256 * (band + 1) + 2 * y + x).reinterpret_as_uint())
  })
  assert_true(raster.payload()[0:3].to_owned() == b"\x00\x00\x00")
  assert_true(raster.get_sample(1, 1, 0) == U16(259U))
  assert_true(raster.get_sample(1, 1, 1) == U16(515U))
}
