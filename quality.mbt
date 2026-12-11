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
  integer64 : String?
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
  mut low_order : UInt64
  mut high_order : UInt64
  mut anchor : UInt64
  mut sum_low : UInt64
  mut sum_high : UInt64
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
    low_order: 0UL,
    high_order: 0UL,
    anchor: 0UL,
    sum_low: 0UL,
    sum_high: 0UL,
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
  sample : Sample,
) -> Unit {
  match sample {
    I64(n) => self.add_integer(n.reinterpret_as_uint64(), n < 0L)
    U64(n) => self.add_integer(n, false)
    _ => ()
  }
  let order = sample.integer64_order()
  let key = order.unwrap_or(0UL)
  match self.low {
    Some(extreme) if (if order is Some(_) {
        self.low_order <= key
      } else {
        extreme.value <= value
      }) => ()
    _ => {
      self.low = Some({
        value,
        integer64: sample.integer64_decimal(),
        position,
      })
      self.low_order = key
    }
  }
  match self.high {
    Some(extreme) if (if order is Some(_) {
        self.high_order >= key
      } else {
        extreme.value >= value
      }) => ()
    _ => {
      self.high = Some({
        value,
        integer64: sample.integer64_decimal(),
        position,
      })
      self.high_order = key
    }
  }
  let centered = match order {
    Some(key) => {
      if self.valid == 0L {
        self.anchor = key
      }
      if key >= self.anchor {
        (key - self.anchor).to_double()
      } else {
        -(self.anchor - key).to_double()
      }
    }
    None => value
  }
  self.valid += 1L
  self.update_moments(centered)
}

///|
fn BandAccumulator::add_integer(
  self : BandAccumulator,
  bits : UInt64,
  negative : Bool,
) -> Unit {
  // Every accepted band has fewer than 2^63 samples, so two words hold its sum.
  let low = self.sum_low + bits
  if low < self.sum_low {
    self.sum_high += 1UL
  }
  if negative {
    self.sum_high -= 1UL
  }
  self.sum_low = low
}

///|
fn BandAccumulator::integer_mean(self : BandAccumulator) -> Double {
  let negative = self.sum_high >> 63 != 0UL
  let (high, low) = if negative {
    let low = 0UL - self.sum_low
    let high = 0UL - self.sum_high - (if low == 0UL { 0UL } else { 1UL })
    (high, low)
  } else {
    (self.sum_high, self.sum_low)
  }
  let mean = (high.to_double() * 18446744073709551616.0 + low.to_double()) /
    self.valid.to_double()
  if negative {
    -mean
  } else {
    mean
  }
}

///|
fn BandAccumulator::update_moments(
  self : BandAccumulator,
  value : Double,
) -> Unit {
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
priv enum IgnoreMarker {
  Numeric(Double)
  Signed64(Int64)
  Unsigned64(UInt64)
}

///|
fn Header::ignore_marker(
  self : Header,
  enabled : Bool,
) -> IgnoreMarker? raise EnviError {
  if !enabled {
    return None
  }
  guard self.lookup("data ignore value") is Some(value) else { return None }
  Some(self.parse_ignore_marker(value))
}

///|
fn Header::parse_ignore_marker(
  self : Header,
  value : String,
) -> IgnoreMarker raise EnviError {
  match self.sample_type {
    Int64 =>
      Signed64(
        @string.parse_int64(value) catch {
          _ =>
            raise InvalidField("data ignore value", "expected an Int64 decimal")
        },
      )
    UInt64 =>
      Unsigned64(
        @string.parse_uint64(value) catch {
          _ =>
            raise InvalidField("data ignore value", "expected a UInt64 decimal")
        },
      )
    Float32 | Complex32 =>
      Numeric(
        Float::from_double(number("data ignore value", value)).to_double(),
      )
    _ => Numeric(number("data ignore value", value))
  }
}

///|
fn IgnoreMarker::matches(
  self : IgnoreMarker,
  sample : Sample,
  real : Double,
  imaginary : Double,
) -> Bool {
  match (self, sample) {
    (Signed64(a), I64(b)) => a == b
    (Unsigned64(a), U64(b)) => a == b
    (Numeric(value), _) =>
      imaginary == 0.0 && (real == value || (real.is_nan() && value.is_nan()))
    _ => false
  }
}

///|
fn BandAccumulator::observe(
  self : BandAccumulator,
  sample : Sample,
  position : PixelPosition,
  component : Component,
  marker : IgnoreMarker?,
) -> Unit raise EnviError {
  let (real, imaginary) = sample.components()
  if marker is Some(mark) && mark.matches(sample, real, imaginary) {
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
  self.add(value, position, sample)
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
  marker : IgnoreMarker?,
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
    Some(
      match self.sample_type {
        Int64 | UInt64 => state.integer_mean()
        _ => state.scale * state.average.clamp(min=-1.0, max=1.0)
      },
    )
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
