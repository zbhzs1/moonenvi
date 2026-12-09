///|
/// A zero-based rectangular selection in source coordinates.
#derive(Eq, Debug)
pub(all) struct Window {
  x : Int32
  y : Int32
  width : Int32
  height : Int32
}

///|
/// Limits applied before a window read or output allocation.
#derive(Eq, Debug)
pub(all) struct WindowLimits {
  max_bytes : Int32
  max_requests : Int32
}

///|
pub fn WindowLimits::default() -> WindowLimits {
  { max_bytes: 64 * 1024 * 1024, max_requests: 1000000, }
}

///|
pub fn Header::whole_window(self : Header) -> Window {
  { x: 0, y: 0, width: self.samples, height: self.lines, }
}

///|
fn Header::check_window(self : Header, window : Window) -> Unit raise EnviError {
  if window.width <= 0 || window.height <= 0 {
    raise InvalidField("window", "width and height must be positive")
  }
  if window.x < 0 ||
    window.y < 0 ||
    window.width > self.samples ||
    window.height > self.lines ||
    window.x > self.samples - window.width ||
    window.y > self.lines - window.height {
    raise OutOfBounds
  }
}

///|
pub struct WindowPlan {
  window : Window
  output_bytes : Int32
  request_count : Int32
  band_count : Int32
  priv source : Header
  priv selected : ReadOnlyArray[Int32]
  priv runs : ReadOnlyArray[(Int32, Int32)]
}

///|
/// Builds a bounded plan for reading BSQ output in the requested band order.
/// An absent band selection includes every source band.
pub fn Header::plan_window(
  self : Header,
  window : Window,
  bands? : ArrayView[Int32],
  limits~ : WindowLimits = WindowLimits::default(),
) -> WindowPlan raise EnviError {
  self.check_window(window)
  let n = match bands {
    Some(bands) => bands.length()
    None => self.bands
  }
  if n == 0 || n > self.bands {
    raise InvalidField("bands", "provide at least one distinct source band")
  }
  if limits.max_bytes <= 0 || limits.max_requests <= 0 {
    raise InvalidField("limits", "byte and request limits must be positive")
  }
  let pixels = mul_size(window.width.to_int64(), window.height.to_int64())
  let per_band = mul_size(pixels, self.sample_type.width().to_int64())
  let output_bytes = mul_size(per_band, n.to_int64())
  if output_bytes > limits.max_bytes.to_int64() {
    raise InvalidField("window", "output exceeds the configured byte limit")
  }
  // Even the cheapest legal plan has at least one range per selected row.
  if window.height > limits.max_requests {
    raise InvalidField("window", "exceeds the configured range-request limit")
  }
  let selected = self.window_bands(bands, n)
  let runs = self.window_runs(selected)
  let requests = self.window_requests(window, n, runs.length())
  if requests > limits.max_requests.to_int64() {
    raise InvalidField("window", "exceeds the configured range-request limit")
  }
  {
    window,
    output_bytes: output_bytes.to_int(),
    request_count: requests.to_int(),
    band_count: n,
    source: self,
    selected,
    runs,
  }
}

///|
fn Header::window_bands(
  self : Header,
  bands : ArrayView[Int32]?,
  n : Int32,
) -> ReadOnlyArray[Int32] raise EnviError {
  match bands {
    Some(bands) => {
      let seen : Set[Int32] = Set([])
      let copy = Array(capacity=n)
      for band in bands {
        if band < 0 || band >= self.bands {
          raise OutOfBounds
        }
        if seen.contains(band) {
          raise InvalidField("bands", "duplicate source band: \{band}")
        }
        seen.insert(band)
        copy.push(band)
      }
      ReadOnlyArray::from_array(copy)
    }
    None => ReadOnlyArray::from_array(Array::makei(n, i => i))
  }
}

///|
fn Header::window_runs(
  self : Header,
  selected : ReadOnlyArray[Int32],
) -> ReadOnlyArray[(Int32, Int32)] {
  let n = selected.length()
  let runs = []
  if self.interleave == Bip {
    let mut start = 0
    for i in 1..<n {
      if selected[i] != selected[i - 1] + 1 {
        runs.push((start, i - start))
        start = i
      }
    }
    runs.push((start, n - start))
  }
  ReadOnlyArray::from_array(runs)
}

///|
fn Header::window_requests(
  self : Header,
  window : Window,
  n : Int32,
  runs : Int32,
) -> Int64 raise EnviError {
  match self.interleave {
    Bip if n == self.bands && runs == 1 => window.height.to_int64()
    Bip =>
      mul_size(
        window.width.to_int64() * window.height.to_int64(),
        runs.to_int64(),
      )
    Bsq | Bil => mul_size(n.to_int64(), window.height.to_int64())
  }
}

///|
pub fn WindowPlan::source_band(
  self : WindowPlan,
  destination_band : Int32,
) -> Int32 raise EnviError {
  if destination_band < 0 || destination_band >= self.band_count {
    raise OutOfBounds
  }
  self.selected[destination_band]
}

///|
fn put_range(out : FixedArray[Byte], start : Int32, source : Bytes) -> Unit {
  for i in 0..<source.length() {
    out[start + i] = source[i]
  }
}

///|
fn WindowPlan::read_band_rows(
  self : WindowPlan,
  read : (Int64, Int32) -> Bytes raise,
  output : FixedArray[Byte],
) -> Unit raise {
  let w = self.window
  let row_bytes = w.width * self.source.sample_type.width()
  for band in 0..<self.band_count {
    for line in 0..<w.height {
      let position = self.source.sample_offset_unchecked(
        w.x,
        w.y + line,
        self.selected[band],
      )
      let bytes = read_range(read, position, row_bytes)
      put_range(output, (band * w.height + line) * row_bytes, bytes)
    }
  }
}

///|
fn WindowPlan::read_bip_rows(
  self : WindowPlan,
  read : (Int64, Int32) -> Bytes raise,
  output : FixedArray[Byte],
) -> Unit raise {
  let w = self.window
  let width = self.source.sample_type.width()
  let stride = self.band_count * width
  let plane = w.width * w.height * width
  for line in 0..<w.height {
    let position = self.source.sample_offset_unchecked(w.x, w.y + line, 0)
    let row = read_range(read, position, w.width * stride)
    for x in 0..<w.width {
      let pixel_offset = (line * w.width + x) * width
      for band in 0..<self.band_count {
        let src = x * stride + band * width
        let dst = band * plane + pixel_offset
        for j in 0..<width {
          output[dst + j] = row[src + j]
        }
      }
    }
  }
}

///|
fn WindowPlan::read_partial_bip(
  self : WindowPlan,
  read : (Int64, Int32) -> Bytes raise,
  output : FixedArray[Byte],
) -> Unit raise {
  let w = self.window
  let width = self.source.sample_type.width()
  let plane = w.width * w.height * width
  for line in 0..<w.height {
    for x in 0..<w.width {
      let pixel_offset = (line * w.width + x) * width
      for run in self.runs {
        let (start, count) = run
        let position = self.source.sample_offset_unchecked(
          w.x + x,
          w.y + line,
          self.selected[start],
        )
        let bytes = read_range(read, position, count * width)
        for i in 0..<count {
          let dst = (start + i) * plane + pixel_offset
          for j in 0..<width {
            output[dst + j] = bytes[i * width + j]
          }
        }
      }
    }
  }
}

///|
/// Executes a plan without loading unselected bytes. Output is BSQ, unpadded,
/// bit-exact and in the original byte order.
pub fn WindowPlan::read(
  self : WindowPlan,
  read : (Int64, Int32) -> Bytes raise,
) -> Bytes raise {
  let output = FixedArray::make(self.output_bytes, b'\x00')
  match self.source.interleave {
    Bsq | Bil => self.read_band_rows(read, output)
    Bip if self.band_count == self.source.bands && self.runs.length() == 1 =>
      self.read_bip_rows(read, output)
    Bip => self.read_partial_bip(read, output)
  }
  Bytes::from_array(output[:])
}

///|
pub fn Raster::read_window(
  self : Raster,
  window : Window,
  bands? : ArrayView[Int32],
  limits~ : WindowLimits = WindowLimits::default(),
) -> Bytes raise {
  let plan = self.header.plan_window(window, bands?, limits~)
  plan.read((offset, count) => {
    let start = offset.to_int()
    self.bytes[start:start + count].to_owned()
  })
}
