///|
#export_name("staging_layout")
pub fn staging_layout(
  format : UInt32,
  width : Int32,
  height : Int32,
  images : Int32,
  limit : Int32,
) -> @mip.StagingLayout {
  host(() => {
    @mip.lookup_format(format).staging_layout(
      width,
      height,
      images~,
      byte_limit=limit,
    )
  })
}

///|
#export_name("staging_info")
pub fn staging_info(layout : @mip.StagingLayout) -> String {
  let info : Json = {
    "bytesPerRow": layout.bytes_per_row,
    "rowsPerImage": layout.rows_per_image,
    "size": layout.buffer_bytes,
  }
  info.stringify()
}

///|
#export_name("staging_pack")
pub fn staging_pack(layout : @mip.StagingLayout, tight : Bytes) -> Bytes {
  host(() => layout.pack(tight))
}

///|
#export_name("staging_unpack")
pub fn staging_unpack(layout : @mip.StagingLayout, mapped : Bytes) -> Bytes {
  host(() => layout.unpack(mapped))
}
