///|
/// Quantities that can be inspected in a complex image.
#derive(Debug, Eq)
pub(all) enum Component {
  Real
  Imaginary
  Magnitude
}

///|
#derive(Debug)
pub(all) struct QualityOptions {
  component : Component
  max_chunk_bytes : Int32
  max_reads : Int32
  respect_ignore_value : Bool
}

///|
pub fn QualityOptions::default() -> QualityOptions {
  {
    component: Real,
    max_chunk_bytes: 1048576,
    max_reads: 1000000,
    respect_ignore_value: true,
  }
}

///|
#derive(Debug, Eq)
pub struct PixelPosition {
  x : Int32
  y : Int32
}

///|
#derive(Debug)
pub struct Extrema {
  value : Double
  position : PixelPosition
}

///|
#derive(Debug)
pub struct BandQuality {
  band : Int32
  visited : Int64
  valid : Int64
  no_data : Int64
  nan : Int64
  infinite : Int64
  minimum : Extrema?
  maximum : Extrema?
  mean : Double?
  stddev : Double?
  label : String?
  wavelength : Double?
  wavelength_units : String?
  bad_band : Bool
}

///|
priv struct BandAccumulator {
  mut valid : Int64
  mut no_data : Int64
  mut nan : Int64
  mut infinite : Int64
  mut low : Extrema?
  mut high : Extrema?
  mut scale : Double
  mut average : Double
  mut sum_deviation : Double
}

///|
fn BandAccumulator::empty() -> BandAccumulator {
  {
    valid: 0L,
    no_data: 0L,
    nan: 0L,
    infinite: 0L,
    low: None,
    high: None,
    scale: 0.0,
    average: 0.0,
    sum_deviation: 0.0,
  }
}

///|
fn BandAccumulator::add(
  self : BandAccumulator,
  value : Double,
  position : PixelPosition,
) -> Unit {
  self.valid += 1L
  match self.low {
    Some(extreme) if extreme.value <= value => ()
    _ => self.low = Some({ value, position, })
  }
  match self.high {
    Some(extreme) if extreme.value >= value => ()
    _ => self.high = Some({ value, position, })
  }
  // Normalize before the Welford update so opposite finite extremes do not
  // overflow while calculating differences or squared deviations.
  let absolute = value.abs()
  if absolute > self.scale {
    let factor = self.scale / absolute
    self.average *= factor
    self.sum_deviation *= factor * factor
    self.scale = absolute
  }
  let normalized = if self.scale == 0.0 { 0.0 } else { value / self.scale }
  let delta = normalized - self.average
  self.average += delta / self.valid.to_double()
  self.sum_deviation += delta * (normalized - self.average)
}

///|
fn stable_magnitude(real : Double, imaginary : Double) -> Double {
  let limit = @cmp.maximum(real.abs(), imaginary.abs())
  if limit == 0.0 {
    return 0.0
  }
  let real = real / limit
  let imaginary = imaginary / limit
  limit * (real * real + imaginary * imaginary).sqrt()
}

///|
fn Header::is_complex(self : Header) -> Bool {
  match self.sample_type {
    Complex32 | Complex64 => true
    _ => false
  }
}

///|
fn Header::ignore_marker(
  self : Header,
  enabled : Bool,
) -> Double? raise EnviError {
  if !enabled {
    return None
  }
  guard self.lookup("data ignore value") is Some(value) else { return None }
  let marker = number("data ignore value", value)
  Some(
    match self.sample_type {
      Float32 | Complex32 => Float::from_double(marker).to_double()
      _ => marker
    },
  )
}

///|
fn same_marker(value : Double, marker : Double) -> Bool {
  value == marker || (value.is_nan() && marker.is_nan())
}

///|
fn BandAccumulator::observe(
  self : BandAccumulator,
  sample : Sample,
  position : PixelPosition,
  component : Component,
  marker : Double?,
) -> Unit raise EnviError {
  let (real, imaginary) = sample.components()
  if marker is Some(mark) && same_marker(real, mark) && imaginary == 0.0 {
    self.no_data += 1L
    return
  }
  if real.is_nan() || imaginary.is_nan() {
    self.nan += 1L
    return
  }
  if !real.is_finite() || !imaginary.is_finite() {
    self.infinite += 1L
    return
  }
  let value = match component {
    Real => real
    Imaginary => imaginary
    Magnitude => stable_magnitude(real, imaginary)
  }
  if !value.is_finite() {
    self.infinite += 1L
    return
  }
  self.add(value, position)
}

///|
priv struct BandReadPlan {
  chunk_pixels : Int32
  read_width : Int32
  stride : Int32
  requests : Int64
}

///|
fn Header::quality_plan(
  self : Header,
  window : Window,
  options : QualityOptions,
) -> BandReadPlan raise EnviError {
  let read_width = self.sample_type.width()
  let stride = if self.interleave == Bip {
    self.bands.to_int64() * read_width.to_int64()
  } else {
    read_width.to_int64()
  }
  if options.max_chunk_bytes < read_width || options.max_reads <= 0 {
    raise InvalidField(
      "quality limits", "provide a positive budget that holds one sample",
    )
  }
  // The last selected sample ends one sample width after its start, so a
  // BIP inspection can still read one sample when the pixel stride is huge.
  let chunk_pixels = ((
    options.max_chunk_bytes.to_int64() - read_width.to_int64()
  ) /
  stride +
  1L).to_int()
  let chunks_per_row = (window.width - 1) / chunk_pixels + 1
  let requests = chunks_per_row.to_int64() * window.height.to_int64()
  if requests > options.max_reads.to_int64() {
    raise InvalidField(
      "quality limits", "band inspection exceeds the configured read count",
    )
  }
  {
    chunk_pixels,
    read_width,
    requests,
    stride: if chunk_pixels == 1 {
      read_width
    } else {
      stride.to_int()
    },
  }
}

///|
fn Header::band_text(
  self : Header,
  key : String,
  band : Int32,
) -> String? raise EnviError {
  match self.lookup(key) {
    Some(text) => Some(band_entries(self, key, text)[band])
    None => None
  }
}

///|
/// Inspects a single band in a window using bounded reads and constant
/// statistical state. Complex NoData applies to (marker, 0).
pub fn Header::inspect_band(
  self : Header,
  window : Window,
  band : Int32,
  read : (Int64, Int32) -> Bytes raise,
  options~ : QualityOptions = QualityOptions::default(),
) -> BandQuality raise {
  self.check_window(window)
  ignore(self.sample_offset(window.x, window.y, band))
  if !self.is_complex() && options.component != Real {
    raise InvalidField("component", "a complex sample type is required")
  }
  let plan = self.quality_plan(window, options)
  let label = self.band_text("band names", band)
  let wavelength = match self.band_text("wavelength", band) {
    Some(value) => Some(finite_number("wavelength", value))
    None => None
  }
  let bad = self.band_text("bbl", band) == Some("0")
  let marker = self.ignore_marker(options.respect_ignore_value)
  self.scan_band(window, read, options.component, plan, marker, {
    index: band,
    name: label,
    wavelength,
    bad,
    fwhm: None,
    gain: None,
    offset: None,
  })
}

///|
fn Header::scan_band(
  self : Header,
  window : Window,
  read : (Int64, Int32) -> Bytes raise,
  component : Component,
  plan : BandReadPlan,
  marker : Double?,
  descriptor : BandDescriptor,
) -> BandQuality raise {
  let band = descriptor.index
  let state = BandAccumulator::empty()
  for row in 0..<window.height {
    let y = window.y + row
    let mut col = 0
    while col < window.width {
      let count = @cmp.minimum(plan.chunk_pixels, window.width - col)
      let x = window.x + col
      let start = self.sample_offset_unchecked(x, y, band)
      let bytes = read_range(
        read,
        start,
        (count - 1) * plan.stride + plan.read_width,
      )
      for i in 0..<count {
        let sample = decode_at(
          self.sample_type,
          self.byte_order,
          bytes[:],
          i * plan.stride,
        )
        state.observe(sample, { x: x + i, y, }, component, marker)
      }
      col += count
    }
  }
  let mean = if state.valid == 0L {
    None
  } else {
    Some(state.scale * state.average.clamp(min=-1.0, max=1.0))
  }
  let stddev = if state.valid == 0L {
    None
  } else {
    let normalized = (state.sum_deviation / state.valid.to_double()).clamp(
      min=0.0,
      max=1.0,
    )
    Some(state.scale * normalized.sqrt())
  }
  {
    band,
    visited: window.width.to_int64() * window.height.to_int64(),
    valid: state.valid,
    no_data: state.no_data,
    nan: state.nan,
    infinite: state.infinite,
    minimum: state.low,
    maximum: state.high,
    mean,
    stddev,
    label: descriptor.name,
    wavelength: descriptor.wavelength,
    wavelength_units: self.lookup("wavelength units"),
    bad_band: descriptor.bad,
  }
}

///|
pub fn Raster::inspect_band(
  self : Raster,
  window : Window,
  band : Int32,
  options~ : QualityOptions = QualityOptions::default(),
) -> BandQuality raise {
  self.header.inspect_band(
    window,
    band,
    (offset, count) => {
      let start = offset.to_int()
      self.bytes[start:start + count].to_owned()
    },
    options~,
  )
}
