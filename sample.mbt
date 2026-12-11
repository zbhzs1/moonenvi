///|
/// Floating point and complex variants store IEEE component bits. This keeps
/// signed zeros and NaN payloads stable across decode and encode.
#derive(Eq, Debug)
pub(all) enum Sample {
  U8(Byte)
  I16(Int32)
  I32(Int32)
  F32(UInt32)
  F64(UInt64)
  C32(UInt32, UInt32)
  C64(UInt64, UInt64)
  U16(UInt32)
  U32(UInt32)
  I64(Int64)
  U64(UInt64)
}

///|
pub fn Sample::sample_type(self : Sample) -> SampleType {
  match self {
    U8(_) => UInt8
    I16(_) => Int16
    I32(_) => Int32
    F32(_) => Float32
    F64(_) => Float64
    C32(_, _) => Complex32
    C64(_, _) => Complex64
    U16(_) => UInt16
    U32(_) => UInt32
    I64(_) => Int64
    U64(_) => UInt64
  }
}

///|
fn bits_at(
  bytes : BytesView,
  start : Int32,
  width : Int32,
  order : ByteOrder,
) -> UInt64 {
  let mut bits = 0UL
  for i in 0..<width {
    let offset = if order == BigEndian {
      start + i
    } else {
      start + width - 1 - i
    }
    bits = (bits << 8) | bytes[offset].to_int().to_uint64()
  }
  bits
}

///|
fn write_bits(
  out : FixedArray[Byte],
  start : Int32,
  width : Int32,
  order : ByteOrder,
  bits : UInt64,
) -> Unit {
  for i in 0..<width {
    let offset = if order == LittleEndian {
      start + i
    } else {
      start + width - 1 - i
    }
    out[offset] = ((bits >> (i * 8)) & 255UL).to_int().to_byte()
  }
}

///|
fn decode_at(
  kind : SampleType,
  order : ByteOrder,
  bytes : BytesView,
  offset : Int32,
) -> Sample {
  let lane = kind.endian_lane_width()
  let bits = bits_at(bytes, offset, lane, order)
  match kind {
    UInt8 => U8(bits.to_int().to_byte())
    UInt16 => U16(bits.to_uint())
    UInt32 => U32(bits.to_uint())
    Int64 => I64(bits.reinterpret_as_int64())
    UInt64 => U64(bits)
    Int16 => {
      let n = bits.to_int()
      I16(if n >= 32768 { n - 65536 } else { n })
    }
    Int32 => I32(bits.to_uint().reinterpret_as_int())
    Float32 => F32(bits.to_uint())
    Float64 => F64(bits)
    Complex32 =>
      C32(bits.to_uint(), bits_at(bytes, offset + lane, lane, order).to_uint())
    Complex64 => C64(bits, bits_at(bytes, offset + lane, lane, order))
  }
}

///|
pub fn SampleType::decode(
  self : SampleType,
  bytes : BytesView,
  order : ByteOrder,
) -> Sample raise EnviError {
  let length = self.width()
  if bytes.length() != length {
    raise PayloadLength(length.to_int64(), bytes.length().to_int64())
  }
  decode_at(self, order, bytes, 0)
}

///|
fn encode_at(
  sample : Sample,
  order : ByteOrder,
  out : FixedArray[Byte],
  offset : Int32,
) -> Unit raise EnviError {
  let kind = sample.sample_type()
  let lane = kind.endian_lane_width()
  let first = match sample {
    U8(n) => n.to_int().to_uint64()
    U16(n) => {
      if n > 65535U {
        raise InvalidField("sample", "UInt16 value out of range")
      }
      n.to_uint64()
    }
    U32(n) | F32(n) => n.to_uint64()
    I16(n) => {
      if n < -32768 || n > 32767 {
        raise InvalidField("sample", "Int16 value out of range")
      }
      (n & 65535).to_uint64()
    }
    I32(n) => n.reinterpret_as_uint().to_uint64()
    I64(n) => n.reinterpret_as_uint64()
    F64(n) | U64(n) => n
    C32(real, imag) => {
      write_bits(out, offset + lane, lane, order, imag.to_uint64())
      real.to_uint64()
    }
    C64(real, imag) => {
      write_bits(out, offset + lane, lane, order, imag)
      real
    }
  }
  write_bits(out, offset, lane, order, first)
}

///|
pub fn Sample::encode(
  self : Sample,
  order : ByteOrder,
) -> Bytes raise EnviError {
  let result = FixedArray::make(self.sample_type().width(), b'\x00')
  encode_at(self, order, result, 0)
  Bytes::from_array(result[:])
}

///|
/// Converts to a numeric scalar. Int64/UInt64 values may round when converted
/// to Double. Match the sample variants to retain their exact values.
pub fn Sample::to_scalar(self : Sample) -> Double raise EnviError {
  match self {
    U8(n) => n.to_int().to_double()
    I16(n) | I32(n) => n.to_double()
    U16(n) | U32(n) => n.to_double()
    I64(n) => n.to_double()
    U64(n) => n.to_double()
    F32(bits) => Float::reinterpret_from_uint(bits).to_double()
    F64(bits) => bits.reinterpret_as_double()
    C32(_, _) | C64(_, _) =>
      raise Unsupported("treating a complex sample as a scalar")
  }
}

///|
fn Sample::integer64_decimal(self : Sample) -> String? {
  match self {
    I64(n) => Some(n.to_string())
    U64(n) => Some(n.to_string())
    _ => None
  }
}

///|
fn Sample::integer64_order(self : Sample) -> UInt64? {
  match self {
    I64(n) => Some(n.reinterpret_as_uint64() ^ 0x8000000000000000UL)
    U64(n) => Some(n)
    _ => None
  }
}

///|
pub fn Sample::components(self : Sample) -> (Double, Double) raise EnviError {
  match self {
    C32(a, b) =>
      (
        Float::reinterpret_from_uint(a).to_double(),
        Float::reinterpret_from_uint(b).to_double(),
      )
    C64(a, b) => (a.reinterpret_as_double(), b.reinterpret_as_double())
    other => (other.to_scalar(), 0.0)
  }
}

///|
pub fn Raster::get_sample(
  self : Raster,
  x : Int32,
  y : Int32,
  band : Int32,
) -> Sample raise EnviError {
  self.header.sample_type.decode(
    self.sample(x, y, band),
    self.header.byte_order,
  )
}

///|
/// Builds an image in the header layout, visiting logical coordinates in
/// line, sample, band order. A nonzero header offset receives a zero prefix.
pub fn Header::encode_samples(
  self : Header,
  sample : (Int32, Int32, Int32) -> Sample raise,
  max_bytes~ : Int32 = 67108864,
) -> Raster raise {
  let bytes = self.file_size()
  if bytes > max_bytes.to_int64() {
    raise InvalidField("raster", "output exceeds the configured byte limit")
  }
  let output = FixedArray::make(bytes.to_int(), b'\x00')
  for y in 0..<self.lines {
    for x in 0..<self.samples {
      for band in 0..<self.bands {
        let value = sample(x, y, band)
        if value.sample_type() != self.sample_type {
          raise InvalidField("sample", "type mismatch at (\{x}, \{y}, \{band})")
        }
        let start = self.sample_offset_unchecked(x, y, band).to_int()
        encode_at(value, self.byte_order, output, start)
      }
    }
  }
  { header: self, bytes: Bytes::from_array(output[:]), }
}
