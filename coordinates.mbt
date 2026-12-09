///|
#derive(Debug)
pub(all) struct MapPoint {
  east : Double
  north : Double
}

///|
#derive(Debug)
pub(all) struct SamplePoint {
  x : Double
  y : Double
}

///|
#derive(Debug)
pub(all) struct MapBounds {
  west : Double
  south : Double
  east : Double
  north : Double
}

///|
#derive(Debug)
pub struct MapGrid {
  reference : MapReference
  columns : Int32
  rows : Int32
}

///|
/// Coordinates follow the ENVI tie point and the original coordinate system.
/// Rotated and non-affine positioning are outside this grid profile.
pub fn Header::map_grid(self : Header) -> MapGrid raise EnviError {
  for entry in self.metadata {
    let (key, _) = entry
    if key.contains("rpc") || key.contains("rsm") || key == "geo points" {
      raise Unsupported("map grid with positioning field: " + key)
    }
  }
  guard self.map_reference() is Some(reference) else {
    raise MissingField("map info")
  }
  if map_rotation(reference) != 0.0 {
    raise Unsupported("rotated map grid")
  }
  { reference, columns: self.samples, rows: self.lines, }
}

///|
fn finite_pair(a : Double, b : Double) -> Unit raise EnviError {
  if !a.is_finite() || !b.is_finite() {
    raise InvalidField("map coordinates", "expected finite coordinates")
  }
}

///|
fn MapReference::project(
  self : MapReference,
  point : SamplePoint,
) -> MapPoint raise EnviError {
  finite_pair(point.x, point.y)
  let east = self.east + (point.x + 1.0 - self.sample) * self.pixel_width
  let north = self.north - (point.y + 1.0 - self.line) * self.pixel_height
  finite_pair(east, north)
  { east, north, }
}

///|
pub fn MapGrid::project(
  self : MapGrid,
  point : SamplePoint,
) -> MapPoint raise EnviError {
  self.reference.project(point)
}

///|
pub fn MapGrid::unproject(
  self : MapGrid,
  point : MapPoint,
) -> SamplePoint raise EnviError {
  finite_pair(point.east, point.north)
  let r = self.reference
  let x = (point.east - r.east) / r.pixel_width + r.sample - 1.0
  let y = (r.north - point.north) / r.pixel_height + r.line - 1.0
  finite_pair(x, y)
  { x, y, }
}

///|
/// Bounds of the first through last sample coordinates, in the header's CRS.
pub fn MapGrid::sample_bounds(self : MapGrid) -> MapBounds raise EnviError {
  let first = self.project({ x: 0.0, y: 0.0, })
  let last = self.project({
    x: (self.columns - 1).to_double(),
    y: (self.rows - 1).to_double(),
  })
  { west: first.east, north: first.north, east: last.east, south: last.north, }
}

///|
fn bounded_axis(
  first : Double,
  last : Double,
  size : Int32,
  clip : Bool,
  coordinate : (Int32) -> Double,
) -> (Int32, Int32) raise EnviError {
  let low = coordinate(0)
  let high = coordinate(size - 1)
  finite_pair(low, high)
  if !clip && (first < low || last > high) {
    raise OutOfBounds
  }
  let start = axis_bound(size, first, coordinate, false)
  let stop = axis_bound(size, last, coordinate, true)
  if start == stop {
    raise OutOfBounds
  }
  (start, stop - start)
}

///|
fn axis_bound(
  size : Int32,
  value : Double,
  coordinate : (Int32) -> Double,
  upper : Bool,
) -> Int32 {
  let mut lo = 0
  let mut hi = size
  while lo < hi {
    let mid = lo + (hi - lo) / 2
    let position = coordinate(mid)
    if position < value || (upper && position == value) {
      lo = mid + 1
    } else {
      hi = mid
    }
  }
  lo
}

///|
/// Returns integer samples whose coordinates lie in the closed rectangle.
/// Clipping permits overlap with only part of the raster.
pub fn MapGrid::window(
  self : MapGrid,
  bounds : MapBounds,
  clip~ : Bool = false,
) -> Window raise EnviError {
  if bounds.west > bounds.east || bounds.south > bounds.north {
    raise InvalidField("map bounds", "expected west <= east and south <= north")
  }
  finite_pair(bounds.west, bounds.east)
  finite_pair(bounds.north, bounds.south)
  let r = self.reference
  // Compare forward coordinates to keep project -> window stable on edges.
  let (x, width) = bounded_axis(bounds.west, bounds.east, self.columns, clip, i => {
    r.east + (i.to_double() + 1.0 - r.sample) * r.pixel_width
  })
  let (y, height) = bounded_axis(
    -bounds.north,
    -bounds.south,
    self.rows,
    clip,
    i => -(r.north - (i.to_double() + 1.0 - r.line) * r.pixel_height),
  )
  { x, y, width, height, }
}

///|
pub impl ToJson for MapPoint with fn to_json(self) {
  Json::object(
    Map([
      ("east", @json.to_json(self.east)),
      ("north", @json.to_json(self.north)),
    ]),
  )
}

///|
pub impl ToJson for SamplePoint with fn to_json(self) {
  Json::object(
    Map([("x", @json.to_json(self.x)), ("y", @json.to_json(self.y))]),
  )
}

///|
pub impl ToJson for MapBounds with fn to_json(self) {
  Json::object(
    Map([
      ("west", @json.to_json(self.west)),
      ("south", @json.to_json(self.south)),
      ("east", @json.to_json(self.east)),
      ("north", @json.to_json(self.north)),
    ]),
  )
}
