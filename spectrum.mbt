///|
/// Reads a pixel's samples in band order, preserving their original byte order.
/// The callback receives absolute file offsets and must return exactly the
/// requested bytes. Adjacent BIP samples are requested as one range.
pub fn Header::read_spectrum(
  self : Header,
  x : Int32,
  y : Int32,
  read : (Int64, Int32) -> Bytes raise,
  max_bytes~ : Int32 = 1048576,
) -> Bytes raise {
  let first = self.sample_offset(x, y, 0)
  let width = self.sample_type.width()
  let count = self.bands.to_int64() * width.to_int64()
  if count > max_bytes.to_int64() {
    raise InvalidField("spectrum", "output exceeds the configured byte limit")
  }
  let count = count.to_int()
  if self.interleave == Bip || self.bands == 1 {
    return read_range(read, first, count)
  }
  let result = FixedArray::make(count, b'\x00')
  for band in 0..<self.bands {
    let position = self.sample_offset_unchecked(x, y, band)
    let bytes = read_range(read, position, width)
    for i in 0..<width {
      result[band * width + i] = bytes[i]
    }
  }
  Bytes::from_array(result[:])
}

///|
fn read_range(
  read : (Int64, Int32) -> Bytes raise,
  offset : Int64,
  length : Int32,
) -> Bytes raise {
  let bytes = read(offset, length)
  if bytes.length() != length {
    raise PayloadLength(length.to_int64(), bytes.length().to_int64())
  }
  bytes
}
