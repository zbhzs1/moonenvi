///|
pub struct CropTransfer {
  output : Header
  window : Window
  tile_width : Int32
  tile_height : Int32
  max_tile_bytes : Int32
  read_requests : Int64
  priv source : Header
  priv selected : ReadOnlyArray[Int32]
  priv runs : ReadOnlyArray[(Int32, Int32)]
}

///|
/// Plans a bounded crop without allocating memory proportional to the image.
/// The output is BSQ with the source byte order and no prefix.
pub fn Header::plan_crop_transfer(
  self : Header,
  window : Window,
  bands? : ArrayView[Int32],
  max_tile_bytes~ : Int32 = 4194304,
  max_read_requests~ : Int64 = 10000000L,
) -> CropTransfer raise EnviError {
  self.check_window(window)
  let count = match bands {
    Some(values) => values.length()
    None => self.bands
  }
  if count <= 0 || count > self.bands {
    raise InvalidField("bands", "provide at least one distinct source band")
  }
  let pixel_bytes = count.to_int64() * self.sample_type.width().to_int64()
  if pixel_bytes > max_tile_bytes.to_int64() {
    raise InvalidField("crop", "tile budget cannot hold one output pixel")
  }
  if max_read_requests <= 0L {
    raise InvalidField("crop", "request limit must be positive")
  }
  let pixels = max_tile_bytes / pixel_bytes.to_int()
  let tile_width = @cmp.minimum(window.width, pixels)
  let tile_height = @cmp.minimum(window.height, pixels / tile_width)
  let columns = 1 + (window.width - 1) / tile_width
  let selected = self.window_bands(bands, count)
  let runs = self.window_runs(selected)
  let base_requests = self.window_requests(window, count, runs.length())
  let read_requests = match self.interleave {
    Bip if count != self.bands || runs.length() != 1 => base_requests
    _ => mul_size(base_requests, columns.to_int64())
  }
  if read_requests > max_read_requests {
    raise InvalidField("crop", "exceeds the configured range-request limit")
  }
  let output = self.crop_header(window, selected)
  {
    output,
    window,
    tile_width,
    tile_height,
    max_tile_bytes: tile_width * tile_height * pixel_bytes.to_int(),
    read_requests,
    source: self,
    selected,
    runs,
  }
}

///|
fn CropTransfer::read_tile(
  self : CropTransfer,
  x : Int32,
  y : Int32,
  width : Int32,
  height : Int32,
  read : (Int64, Int32) -> Bytes raise,
) -> Bytes raise {
  let window = { x: self.window.x + x, y: self.window.y + y, width, height, }
  let band_count = self.output.bands
  let plan : WindowPlan = {
    window,
    output_bytes: width * height * band_count * self.output.sample_type.width(),
    request_count: self.source
    .window_requests(window, band_count, self.runs.length())
    .to_int(),
    band_count,
    source: self.source,
    selected: self.selected,
    runs: self.runs,
  }
  plan.read(read)
}

///|
fn CropTransfer::write_tile(
  self : CropTransfer,
  position : Window,
  tile : Bytes,
  write : (Int64, BytesView) -> Unit raise,
) -> Unit raise {
  let row_bytes = position.width * self.output.sample_type.width()
  for band in 0..<self.output.bands {
    for row in 0..<position.height {
      let offset = self.output.sample_offset_unchecked(
        position.x,
        position.y + row,
        band,
      )
      let start = (band * position.height + row) * row_bytes
      write(offset, tile[start:start + row_bytes])
    }
  }
}

///|
/// Executes the crop with random-access callbacks. Discard partial output if
/// either callback fails.
pub fn CropTransfer::execute(
  self : CropTransfer,
  read : (Int64, Int32) -> Bytes raise,
  write : (Int64, BytesView) -> Unit raise,
) -> Unit raise {
  let mut y = 0
  while y < self.output.lines {
    let height = @cmp.minimum(self.tile_height, self.output.lines - y)
    let mut x = 0
    while x < self.output.samples {
      let width = @cmp.minimum(self.tile_width, self.output.samples - x)
      let tile = self.read_tile(x, y, width, height, read)
      self.write_tile({ x, y, width, height, }, tile, write)
      x += width
    }
    y += height
  }
}
