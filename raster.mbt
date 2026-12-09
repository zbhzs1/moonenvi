///|
pub struct Raster {
  priv header : Header
  priv bytes : Bytes
}

///|
pub fn SampleType::width(self : SampleType) -> Int32 {
  match self {
    UInt8 => 1
    Int16 | UInt16 => 2
    Int32 | UInt32 | Float32 => 4
    Float64 | Complex32 => 8
    Complex64 => 16
  }
}

///|
fn mul_size(a : Int64, b : Int64) -> Int64 raise EnviError {
  if a > 9223372036854775807L / b {
    raise SizeOverflow
  }
  a * b
}

///|
pub fn Header::file_size(self : Header) -> Int64 raise EnviError {
  let count = mul_size(self.samples.to_int64(), self.lines.to_int64())
  let count = mul_size(count, self.bands.to_int64())
  let bytes = mul_size(count, self.sample_type.width().to_int64())
  if self.offset > 9223372036854775807L - bytes {
    raise SizeOverflow
  }
  self.offset + bytes
}

///|
fn Header::sample_offset_unchecked(
  self : Header,
  x : Int32,
  y : Int32,
  band : Int32,
) -> Int64 {
  let sx = self.samples.to_int64()
  let sy = self.lines.to_int64()
  let sb = self.bands.to_int64()
  let (x, y, band) = (x.to_int64(), y.to_int64(), band.to_int64())
  let position = match self.interleave {
    Bsq => (band * sy + y) * sx + x
    Bil => (y * sb + band) * sx + x
    Bip => (y * sx + x) * sb + band
  }
  self.offset + position * self.sample_type.width().to_int64()
}

///|
pub fn Header::sample_offset(
  self : Header,
  x : Int32,
  y : Int32,
  band : Int32,
) -> Int64 raise EnviError {
  if x < 0 ||
    x >= self.samples ||
    y < 0 ||
    y >= self.lines ||
    band < 0 ||
    band >= self.bands {
    raise OutOfBounds
  }
  self.sample_offset_unchecked(x, y, band)
}

///|
pub fn Raster::open(
  header_text : String,
  bytes : Bytes,
) -> Raster raise EnviError {
  let header = parse_header(header_text)
  let expected = header.file_size()
  let actual = bytes.length().to_int64()
  if expected != actual {
    raise PayloadLength(expected, actual)
  }
  { header, bytes, }
}

///|
pub fn Raster::header(self : Raster) -> Header {
  self.header
}

///|
pub fn Raster::payload(self : Raster) -> Bytes {
  self.bytes
}

///|
pub fn Raster::sample(
  self : Raster,
  x : Int32,
  y : Int32,
  band : Int32,
) -> BytesView raise EnviError {
  let start = self.header.sample_offset(x, y, band).to_int()
  self.bytes[start:start + self.header.sample_type.width()]
}

///|
pub fn Raster::convert_layout(
  self : Raster,
  interleave : Interleave,
  byte_order : ByteOrder,
) -> Raster {
  let source = self.header
  if interleave == source.interleave && byte_order == source.byte_order {
    return self
  }
  let dest = { ..source, interleave, byte_order, }
  let output = FixedArray::make(self.bytes.length(), b'\x00')
  for i in 0..<source.offset.to_int() {
    output[i] = self.bytes[i]
  }
  let width = source.sample_type.width()
  let lane = match source.sample_type {
    Complex32 | Complex64 => width / 2
    _ => width
  }
  let swap = byte_order != source.byte_order
  for y in 0..<source.lines {
    for x in 0..<source.samples {
      for band in 0..<source.bands {
        let i = source.sample_offset_unchecked(x, y, band).to_int()
        let j = dest.sample_offset_unchecked(x, y, band).to_int()
        for k in 0..<width {
          let source_byte = if swap {
            k / lane * lane + lane - 1 - k % lane
          } else {
            k
          }
          output[j + k] = self.bytes[i + source_byte]
        }
      }
    }
  }
  { header: dest, bytes: Bytes::from_array(output[:]), }
}
