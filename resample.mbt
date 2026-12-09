///|
#derive(Debug)
pub(all) enum ResampleMode {
  Raw
  GainOffset
}

///|
#derive(Debug)
pub(all) struct ResampleOptions {
  mode : ResampleMode
  max_gap_nm : Double?
  max_targets : Int32
}

///|
pub fn ResampleOptions::default() -> ResampleOptions {
  { mode: Raw, max_gap_nm: None, max_targets: 100000, }
}

///|
#derive(Debug, Eq)
pub(all) enum ResampleStatus {
  Exact
  Interpolated
  OutsideRange
  InvalidEndpoint
  GapTooWide
}

///|
#derive(Debug)
pub struct ResampleRow {
  target : Double
  nanometers : Double
  left_band : Int32?
  right_band : Int32?
  value : Double?
  status : ResampleStatus
}

///|
#derive(Debug)
pub struct ResampledSpectrum {
  x : Int32
  y : Int32
  unit : WavelengthUnit
  mode : ResampleMode
  rows : ReadOnlyArray[ResampleRow]
}

///|
priv struct SpectralAnchor {
  nm : Double
  band : Int32
  value : Double?
}

///|
fn ResampleMode::name(self : ResampleMode) -> String {
  match self {
    Raw => "raw"
    GainOffset => "calibrated"
  }
}

///|
fn WavelengthUnit::symbol(self : WavelengthUnit) -> String {
  match self {
    Nanometers => "nm"
    Micrometers => "um"
    Meters => "m"
    Wavenumber => "cm^-1"
  }
}

///|
fn ResampleStatus::name(self : ResampleStatus) -> String {
  match self {
    Exact => "exact"
    Interpolated => "interpolated"
    OutsideRange => "outside_range"
    InvalidEndpoint => "invalid_endpoint"
    GapTooWide => "gap_too_wide"
  }
}

///|
fn SpectrumRow::resample_value(
  self : SpectrumRow,
  mode : ResampleMode,
) -> Double? {
  if self.band.bad || self.no_data || !self.real.is_finite() {
    return None
  }
  match mode {
    Raw => Some(self.real)
    GainOffset => {
      let value = self.real * self.band.gain.unwrap_or(1.0) +
        self.band.offset.unwrap_or(0.0)
      if value.is_finite() {
        Some(value)
      } else {
        None
      }
    }
  }
}

///|
fn SpectrumTable::anchors(
  self : SpectrumTable,
  mode : ResampleMode,
) -> Array[SpectralAnchor] raise EnviError {
  match self.sample_type {
    Complex32 | Complex64 => raise Unsupported("resampling complex spectra")
    _ => ()
  }
  guard self.units is Some(units) else {
    raise MissingField("wavelength units")
  }
  let unit = parse_wavelength_unit(units)
  let anchors = []
  for row in self.rows {
    guard row.band.wavelength is Some(center) else {
      raise MissingField("wavelength")
    }
    anchors.push({
      nm: unit.nanometers(center),
      band: row.band.index,
      value: row.resample_value(mode),
    })
  }
  if anchors.is_empty() {
    raise MissingField("spectral samples")
  }
  anchors.sort_by_key(anchor => anchor.nm)
  for i in 1..<anchors.length() {
    if anchors[i - 1].nm == anchors[i].nm {
      raise InvalidField("wavelength", "duplicate spectral coordinates")
    }
  }
  anchors
}

///|
fn anchor_lower_bound(
  anchors : ArrayView[SpectralAnchor],
  target : Double,
) -> Int32 {
  let mut lo = 0
  let mut hi = anchors.length()
  while lo < hi {
    let mid = lo + (hi - lo) / 2
    if anchors[mid].nm < target {
      lo = mid + 1
    } else {
      hi = mid
    }
  }
  lo
}

///|
fn interpolate_values(left : Double, right : Double, weight : Double) -> Double {
  if (left < 0.0) != (right < 0.0) {
    // With opposite signs, subtracting endpoints can overflow.
    left * (1.0 - weight) + right * weight
  } else {
    left + (right - left) * weight
  }
}

///|
fn interpolate_anchors(
  left : SpectralAnchor,
  right : SpectralAnchor,
  nm : Double,
  max_gap : Double?,
) -> (Double?, ResampleStatus) {
  match (left.value, right.value) {
    (Some(a), Some(b)) => {
      let gap = right.nm - left.nm
      if max_gap is Some(maximum) && gap > maximum {
        return (None, GapTooWide)
      }
      let weight = (nm - left.nm) / gap
      (Some(interpolate_values(a, b, weight)), Interpolated)
    }
    _ => (None, InvalidEndpoint)
  }
}

///|
fn resample_row(
  anchors : ArrayView[SpectralAnchor],
  target : Double,
  nanometers : Double,
  max_gap : Double?,
) -> ResampleRow {
  let index = anchor_lower_bound(anchors, nanometers)
  if index < anchors.length() && anchors[index].nm == nanometers {
    let entry = anchors[index]
    return {
      target,
      nanometers,
      left_band: Some(entry.band),
      right_band: Some(entry.band),
      value: entry.value,
      status: if entry.value is Some(_) {
        Exact
      } else {
        InvalidEndpoint
      },
    }
  }
  if index == 0 || index == anchors.length() {
    return {
      target,
      nanometers,
      left_band: None,
      right_band: None,
      value: None,
      status: OutsideRange,
    }
  }
  let left = anchors[index - 1]
  let right = anchors[index]
  let (value, status) = interpolate_anchors(left, right, nanometers, max_gap)
  {
    target,
    nanometers,
    left_band: Some(left.band),
    right_band: Some(right.band),
    value,
    status,
  }
}

///|
/// Samples at explicitly supplied wavelengths using linear interpolation in
/// nanometers. Missing values and bad bands block adjacent interpolation.
/// Build the input table with the default option to retain bad-band barriers.
pub fn SpectrumTable::resample(
  self : SpectrumTable,
  targets : ArrayView[Double],
  unit : WavelengthUnit,
  options~ : ResampleOptions = ResampleOptions::default(),
) -> ResampledSpectrum raise EnviError {
  if targets.is_empty() || targets.length() > options.max_targets {
    raise InvalidField("targets", "empty or oversized spectral grid")
  }
  if options.max_gap_nm is Some(gap) && (!gap.is_finite() || gap <= 0.0) {
    raise InvalidField(
      "max gap", "expected a positive finite interval in nanometers",
    )
  }
  let anchors = self.anchors(options.mode)
  let rows = []
  for target in targets {
    let nm = unit.nanometers(target)
    rows.push(resample_row(anchors[:], target, nm, options.max_gap_nm))
  }
  {
    x: self.x,
    y: self.y,
    unit,
    mode: options.mode,
    rows: ReadOnlyArray::from_array(rows),
  }
}

///|
/// Constructs an inclusive regular grid without repeated floating-point addition.
pub fn regular_wavelength_grid(
  first : Double,
  last : Double,
  count : Int32,
  max_targets~ : Int32 = 100000,
) -> Array[Double] raise EnviError {
  if count < 2 || count > max_targets {
    raise InvalidField(
      "targets",
      "regular grid needs between 2 and \{max_targets} targets",
    )
  }
  if !first.is_finite() || !last.is_finite() || first <= 0.0 || last <= first {
    raise InvalidField(
      "targets", "grid bounds must be positive, finite and increasing",
    )
  }
  let grid = [first]
  let step = (last - first) / (count - 1).to_double()
  let end = count - 1
  for index in 1..<end {
    let next = first + step * index.to_double()
    if next <= grid[index - 1] || next >= last {
      raise InvalidField("targets", "grid step is below coordinate precision")
    }
    grid.push(next)
  }
  grid.push(last)
  grid
}

///|
pub impl ToJson for ResampleRow with fn to_json(self) {
  Json::object(
    Map([
      ("target", @json.to_json(self.target)),
      ("nanometers", @json.to_json(self.nanometers)),
      ("left_band", optional_json(self.left_band)),
      ("right_band", optional_json(self.right_band)),
      ("value", optional_json(self.value)),
      ("status", Json::string(self.status.name())),
    ]),
  )
}

///|
pub impl ToJson for ResampledSpectrum with fn to_json(self) {
  let values = []
  for row in self.rows {
    values.push(@json.to_json(row))
  }
  Json::object(
    Map([
      ("x", @json.to_json(self.x)),
      ("y", @json.to_json(self.y)),
      ("unit", Json::string(self.unit.symbol())),
      ("mode", Json::string(self.mode.name())),
      ("values", Json::array(values)),
    ]),
  )
}
