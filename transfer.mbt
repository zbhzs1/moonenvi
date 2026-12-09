///|
/// Geometry and resource usage of a streaming full-raster transfer.
pub struct TransferPlan {
  output : Header
  tile_width : Int32
  tile_height : Int32
  max_tile_bytes : Int32
  priv source : Header
  priv byte_budget : Int32
}

///|
/// Plans a layout and byte order change without keeping the whole raster in
/// memory. Limits apply to the sample block and individual read callback.
pub fn Header::plan_transfer(
  self : Header,
  interleave : Interleave,
  byte_order : ByteOrder,
  max_tile_bytes~ : Int32 = 4194304,
) -> TransferPlan raise EnviError {
  let width = self.sample_type.width()
  let pixel_bytes = self.bands.to_int64() * width.to_int64()
  if pixel_bytes > max_tile_bytes.to_int64() {
    raise InvalidField("transfer", "tile budget cannot hold a single pixel")
  }
  let pixels = max_tile_bytes / pixel_bytes.to_int()
  let tile_width = @cmp.minimum(self.samples, pixels)
  let tile_height = @cmp.minimum(self.lines, pixels / tile_width)
  {
    source: self,
    output: { ..self, interleave, byte_order, },
    tile_width,
    tile_height,
    max_tile_bytes: tile_width * tile_height * pixel_bytes.to_int(),
    byte_budget: max_tile_bytes,
  }
}

///|
fn TransferPlan::copy_contiguous(
  self : TransferPlan,
  length : Int64,
  read : (Int64, Int32) -> Bytes raise,
  write : (Int64, BytesView) -> Unit raise,
) -> Unit raise {
  let mut start = 0L
  while start < length {
    let count = @cmp.minimum(self.byte_budget.to_int64(), length - start).to_int()
    write(start, read_range(read, start, count)[:])
    start += count.to_int64()
  }
}

///|
fn endian_index(i : Int32, lane : Int32) -> Int32 {
  i / lane * lane + lane - 1 - i % lane
}

///|
fn SampleType::endian_lane_width(self : SampleType) -> Int32 {
  let width = self.width()
  match self {
    Complex32 | Complex64 => width / 2
    _ => width
  }
}

///|
fn TransferPlan::write_bip_tile(
  self : TransferPlan,
  w : Window,
  tile : Bytes,
  write : (Int64, BytesView) -> Unit raise,
) -> Unit raise {
  let width = self.source.sample_type.width()
  let bands = self.source.bands
  let row_length = w.width * width
  let band_length = row_length * w.height
  let out = FixedArray::make(row_length * bands, b'\x00')
  let lane = self.source.sample_type.endian_lane_width()
  let swap = self.source.byte_order != self.output.byte_order && lane > 1
  for row in 0..<w.height {
    for x in 0..<w.width {
      for band in 0..<bands {
        let src = band * band_length + row * row_length + x * width
        let dst = (x * bands + band) * width
        for k in 0..<width {
          let j = if swap { endian_index(k, lane) } else { k }
          out[dst + k] = tile[src + j]
        }
      }
    }
    let offset = self.output.sample_offset_unchecked(w.x, w.y + row, 0)
    write(offset, Bytes::from_array(out[:])[:])
  }
}

///|
fn TransferPlan::write_band_tile(
  self : TransferPlan,
  w : Window,
  tile : Bytes,
  write : (Int64, BytesView) -> Unit raise,
) -> Unit raise {
  let width = self.source.sample_type.width()
  let row_length = w.width * width
  let lane = self.source.sample_type.endian_lane_width()
  let swap = self.source.byte_order != self.output.byte_order && lane > 1
  let buffer = if swap { FixedArray::make(row_length, b'\x00') } else { [] }
  for band in 0..<self.source.bands {
    for row in 0..<w.height {
      let start = (band * w.height + row) * row_length
      let offset = self.output.sample_offset_unchecked(w.x, w.y + row, band)
      if swap {
        for i in 0..<row_length {
          buffer[i] = tile[start + i / lane * lane + lane - 1 - i % lane]
        }
        write(offset, Bytes::from_array(buffer[:])[:])
      } else {
        write(offset, tile[start:start + row_length])
      }
    }
  }
}

///|
/// Writes the original header prefix followed by samples at their destination
/// offsets. The callbacks must support random access. A failed callback may
/// leave a partial output, which the caller must discard.
pub fn TransferPlan::execute(
  self : TransferPlan,
  read : (Int64, Int32) -> Bytes raise,
  write : (Int64, BytesView) -> Unit raise,
) -> Unit raise {
  let source = self.source
  if source.interleave == self.output.interleave &&
    source.byte_order == self.output.byte_order {
    self.copy_contiguous(source.file_size(), read, write)
    return
  }
  self.copy_contiguous(source.offset, read, write)
  let mut y = 0
  while y < source.lines {
    let height = @cmp.minimum(self.tile_height, source.lines - y)
    let mut x = 0
    while x < source.samples {
      let width = @cmp.minimum(self.tile_width, source.samples - x)
      let w = { x, y, width, height, }
      let p = source.plan_window(w, limits={
        max_bytes: self.max_tile_bytes,
        max_requests: self.max_tile_bytes,
      })
      let tile = p.read(read)
      match self.output.interleave {
        Bip => self.write_bip_tile(w, tile, write)
        Bsq | Bil => self.write_band_tile(w, tile, write)
      }
      x += width
    }
    y += height
  }
}
