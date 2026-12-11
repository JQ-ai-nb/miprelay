///|
fn pick_block(
  mip : Int32,
  layer : UInt32,
  depth : UInt32,
) -> @standard.SubresourceKey {
  { mip, layer, face: 0, depth_block: depth, }
}

///|
fn fetched(file : Bytes, span : @standard.Span) -> Bytes {
  file[span.offset.to_int():(span.offset + span.length).to_int()].to_owned()
}

///|
fn manifest_only(
  file : Bytes,
) -> @standard.Container raise @standard.ContainerError {
  let header = @standard.read_header(file[:80], file.length().to_uint64())
  @standard.open_prefix(file[:header.prelude_size], file.length().to_uint64())
}

///|
test "interleaved array and depth selections read exact raw spans or two independent frames" {
  let keys = [
    pick_block(1, 1, 1),
    pick_block(2, 1, 0),
    pick_block(1, 0, 0),
    pick_block(1, 1, 1),
  ]
  for encoding in [@transform.Raw, Zstd(3), Zlib(6)] {
    let file = if encoding is Raw {
      two_layer_volume()
    } else {
      @transform.rebuild(two_layer_volume(), encoding~)
    }
    let c = manifest_only(file)
    let expected_reads : Array[@standard.Span] = if encoding is Raw {
      [
        { offset: 197, length: 1, },
        { offset: 200, length: 2, },
        { offset: 206, length: 2, },
      ]
    } else {
      [c.level(2).span, c.level(1).span]
    }
    let expected_wire = expected_reads.fold(init=0, (total, s) => {
      total + s.length.to_int()
    })
    let inflated = if encoding is Raw { 0 } else { 10 }
    let plan = @transform.plan_selections(
      c,
      keys,
      wire_limit=expected_wire,
      decoded_limit=inflated,
      output_limit=7,
    )
    assert_eq(
      (plan.wire_bytes, plan.decoded_bytes, plan.output_bytes),
      (expected_wire, inflated, 7),
    )
    assert_eq(plan.read_count(), expected_reads.length())
    for i, span in expected_reads {
      assert_eq(plan.request(i), span)
    }
    let io : Array[@standard.Span] = []
    let result = plan.execute(span => {
      io.push(span)
      fetched(file, span)
    })
    assert_eq(io, expected_reads)
    assert_eq(result, b"dDYaAdD")
    for i, expected in [(0UL, 2UL), (2UL, 1UL), (3UL, 2UL), (5UL, 2UL)] {
      assert_eq(plan.output_span(i), { offset: expected.0, length: expected.1, })
    }
  }
}

///|
test "selection budgets count total work and output amplification separately" {
  let levels = [pick_block(1, 1, 0), pick_block(2, 0, 0), pick_block(1, 1, 0)]
  for enc in [@transform.Zlib(3), Zstd(1)] {
    let file = @transform.rebuild(two_layer_volume(), encoding=enc)
    let texture = manifest_only(file)
    let wire = (texture.level(2).span.length + texture.level(1).span.length).to_int()
    // Only five bytes were requested, but these two frames expand to ten.
    let limits = [(wire - 1, 10, 5), (wire, 9, 5), (wire, 10, 4)]
    for args in limits {
      let (w, d, n) = args
      let mut reads = 0
      let bad = try {
        let p = @transform.plan_selections(
          texture,
          levels,
          wire_limit=w,
          decoded_limit=d,
          output_limit=n,
        )
        ignore(
          p.execute(span => {
            reads += 1
            fetched(file, span)
          }),
        )
        false
      } catch {
        @transform.Limit(_) => true
        _ => false
      }
      assert_true(bad)
      assert_eq(reads, 0)
    }
    let exact = @transform.plan_selections(
      texture,
      levels,
      wire_limit=wire,
      decoded_limit=10,
      output_limit=5,
    )
    assert_eq(exact.execute(span => fetched(file, span)), b"cCXcC")
  }
}

///|
test "asynchronous selection reader can retry damaged or misaddressed responses without advancing" {
  for enc in [@transform.Zstd(3), Zlib(6)] {
    let file = @transform.rebuild(two_layer_volume(), encoding=enc)
    let texture = manifest_only(file)
    let plan = @transform.plan_selections(texture, [
      pick_block(1, 0, 1),
      pick_block(2, 1, 0),
    ])
    let reader = plan.reader()
    assert_true((Ok(reader.finish()) catch { e => Err(e) }) is Err(Invalid(_)))
    let first = reader.next_request().unwrap()
    let bytes = fetched(file, first)
    let short = bytes[:bytes.length() - 1].to_owned()
    let damaged = bytes.to_array()
    damaged[bytes.length() - 1] = damaged[bytes.length() - 1] ^ 0x01
    assert_true(
      (Ok(
        reader.accept(bytes, range={
          offset: first.offset + 1,
          length: first.length,
        }),
      ) catch {
        e => Err(e)
      })
      is Err(Invalid(_)),
    )
    assert_true(
      (Ok(reader.accept(short)) catch { e => Err(e) }) is Err(Invalid(_)),
    )
    assert_true(
      (Ok(reader.accept(Bytes::from_array(damaged))) catch { e => Err(e) })
      is Err(Codec(_)),
    )
    assert_eq(reader.next_request(), Some(first))
    reader.accept(bytes, range=first)
    assert_true((Ok(reader.finish()) catch { e => Err(e) }) is Err(Invalid(_)))
    let second = reader.next_request().unwrap()
    assert_eq(second, texture.level(1).span)
    reader.accept(fetched(file, second))
    assert_eq(reader.next_request(), None)
    assert_eq(reader.finish(), b"bBY")
    assert_eq(reader.finish(), b"bBY")
    assert_true(
      (Ok(reader.accept(bytes)) catch { e => Err(e) }) is Err(Invalid(_)),
    )
  }
}

///|
suberror SourceError {
  Disconnected(String)
}

///|
test "raw callbacks propagate read errors and do not seek past the failed range" {
  let file = two_layer_volume()
  let texture = manifest_only(file)
  let keys = [pick_block(0, 1, 3), pick_block(2, 0, 0), pick_block(1, 1, 1)]
  let plan = @transform.plan_selections(texture, keys, decoded_limit=0)
  let mut requests = 0
  let result = Ok(
    plan.execute(span => {
      requests += 1
      if requests == 2 {
        raise Disconnected("fixture source disconnected")
      }
      fetched(file, span)
    }),
  ) catch {
    err => Err(err)
  }
  guard result is Err(Disconnected(message)) else {
    fail("source error did not propagate")
  }
  assert_eq(message, "fixture source disconnected")
  assert_eq(requests, 2)
  assert_eq(plan.read_count(), 3)
  // A fresh reader of the same plan starts from the beginning. The 4th
  // depth slice (index 3) of the second base layer starts at texel 120.
  let expected = Bytes::makei(15, i => (120 + i).to_byte()) + b"XdD"
  assert_eq(plan.execute(span => fetched(file, span)), expected)
}

///|
test "empty selections incur zero cost, invalid late keys and indices remain typed errors" {
  let file = two_layer_volume()
  let c = manifest_only(file)
  let empty = @transform.plan_selections(
    c,
    [],
    wire_limit=0,
    decoded_limit=0,
    output_limit=0,
  )
  assert_eq(empty.read_count(), 0)
  assert_eq(empty.execute(_span => raise Disconnected("unexpected read")), b"")
  assert_true((Ok(empty.request(0)) catch { e => Err(e) }) is Err(Invalid(_)))
  assert_true(
    (Ok(empty.output_span(-1)) catch { e => Err(e) }) is Err(Invalid(_)),
  )
  assert_true(
    (Ok(@transform.plan_selections(c, [], output_limit=-1)) catch {
      e => Err(e)
    })
    is Err(Invalid(_)),
  )
  let late = [pick_block(2, 1, 0), pick_block(1, 1, 1), pick_block(1, 0, 2)]
  assert_true(
    (Ok(@transform.plan_selections(c, late)) catch { e => Err(e) })
    is Err(Invalid(_)),
  )
  let many = Array::make(65_537, pick_block(2, 0, 0))
  assert_true(
    (Ok(@transform.plan_selections(c, many)) catch { e => Err(e) })
    is Err(Limit(_)),
  )
}
