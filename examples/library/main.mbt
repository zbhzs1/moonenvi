///|
fn main raise {
  let text =
    #|ENVI
    #|samples = 2
    #|lines = 1
    #|bands = 1
    #|header offset = 0
    #|file type = ENVI Standard
    #|data type = 15
    #|interleave = bip
    #|byte order = 0
  let header = @envi.parse_header(text)
  let raster = header.encode_samples((x, _, _) => {
    @envi.Sample::U64(9007199254740992UL + x.to_uint64())
  })
  let big = raster.convert_layout(@envi.Bsq, @envi.BigEndian)
  let reopened = @envi.Raster::open(big.header().encode(), big.payload())
  assert_true(
    reopened.get_sample(1, 0, 0) == @envi.Sample::U64(9007199254740993UL),
  )
  println("Exact uint64 sample: 9007199254740993")
}
