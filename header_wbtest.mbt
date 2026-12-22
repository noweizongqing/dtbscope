// SPDX-License-Identifier: Apache-2.0
// Copyright 2026 韦宗庆

// Header tests.
//
// The fixtures under `internal/fixtures` are produced by dtc 1.8.1 and checked
// in, so these tests run without dtc installed. `tools/gen-fixtures.sh`
// regenerates them and asserts the checked-in copy still matches.

///|
/// The smallest blob that dtc emits for a node tree with a couple of
/// properties.
fn fixture_minimal() -> Bytes raise {
  @fs.read_file_to_bytes("internal/fixtures/minimal.dtb")
}

///|
/// Reads the header of a real blob and checks each field against the values a
/// hex dump of the same file shows.
test "header of a dtc-produced blob" {
  let h = parse_header(fixture_minimal())
  inspect(h.totalsize, content="357")
  inspect(h.off_dt_struct, content="56")
  inspect(h.off_dt_strings, content="288")
  inspect(h.off_mem_rsvmap, content="40")
  inspect(h.size_dt_struct, content="232")
  inspect(h.size_dt_strings, content="69")
  inspect(h.version, content="17")
  inspect(h.last_comp_version, content="16")
  inspect(h.boot_cpuid_phys, content="0")
}

///|
/// A blob whose magic is not `0xd00dfeed` has to be refused before any size
/// field is trusted.
test "magic is checked first" {
  let bytes = fixture_minimal()
  let damaged = Buffer(capacity=bytes.length())
  for i in 0..<bytes.length() {
    damaged.write_byte(if i == 0 { 0xAA } else { bytes.at(i) })
  }
  let out = try {
    let _ = parse_header(damaged.to_bytes())
    "accepted"
  } catch {
    e => e.to_string()
  }
  inspect(out, content="not a device tree blob: magic 0xaa0dfeed")
}

///|
/// A buffer shorter than the header must report how much was available, not
/// read past the end.
test "truncated blob" {
  let bytes = fixture_minimal()
  let short = Bounds::of_bytes(bytes).slice(0L, 20L, "prefix")
  let out = try {
    let _ = parse_header(short)
    "accepted"
  } catch {
    e => e.to_string()
  }
  inspect(
    out,
    content="unexpected end at offset 0: needed 40 bytes, 20 available",
  )
}

///|
/// A version 16 header has no `size_dt_struct` field: the struct block runs to
/// the start of the strings block.
///
/// `dtc -V 16` emits exactly this and `dtc -I dtb` reads it back, so refusing
/// version 16 made a blob dtc accepts unreadable here. The conversion is done
/// on a v17 fixture by dropping the 40th header byte and shifting every offset
/// down by four.
fn as_version_16(blob : Bytes) -> Bytes raise {
  let bounds = Bounds::of_bytes(blob)
  let cur = Cursor::big(0L)
  let (magic, cur) = bounds.read_u32(cur)
  let (totalsize, cur) = bounds.read_u32(cur)
  let (off_struct, cur) = bounds.read_u32(cur)
  let (off_strings, cur) = bounds.read_u32(cur)
  let (off_memrsv, cur) = bounds.read_u32(cur)
  ignore(bounds.read_u32(cur))
  let cur = Cursor::big(24L)
  ignore(bounds.read_u32(cur))
  let cur = Cursor::big(28L)
  let (boot_cpuid, cur) = bounds.read_u32(cur)
  let (size_strings, _) = bounds.read_u32(cur)
  let out = Buffer(capacity=blob.length() - 4)
  let put = fn(v : UInt32) {
    let raw = v.reinterpret_as_int()
    out.write_byte(((raw >> 24) & 0xFF).to_byte())
    out.write_byte(((raw >> 16) & 0xFF).to_byte())
    out.write_byte(((raw >> 8) & 0xFF).to_byte())
    out.write_byte((raw & 0xFF).to_byte())
  }
  put(magic)
  put(totalsize - 4U)
  put(off_struct - 4U)
  put(off_strings - 4U)
  put(off_memrsv - 4U)
  put(16U)
  put(16U)
  put(boot_cpuid)
  put(size_strings)
  for i in 40..<blob.length() {
    out.write_byte(blob.at(i))
  }
  out.to_bytes()
}

///|
/// A version 16 blob reads the same as the version 17 one it came from.
test "header: version 16 has no size_dt_struct and reads the same" {
  let v17 = fixture_minimal()
  let v16 = as_version_16(v17)
  let h = parse_header(v16)
  inspect(h.version, content="16")
  inspect(h.size_dt_struct, content="232")
  let a = emit_source(parse_tree(v17))
  let b = emit_source(parse_tree(v16))
  inspect(a == b, content="true")
}

///|
/// A version older than 16 is refused by name rather than parsed on a guess.
test "header: version 15 is refused" {
  let bytes = fixture_minimal()
  let damaged = Buffer(capacity=bytes.length())
  for i in 0..<bytes.length() {
    if i == 23 {
      damaged.write_byte((0x0F : Int32).to_byte())
    } else {
      damaged.write_byte(bytes.at(i))
    }
  }
  let out = try {
    let _ = parse_header(damaged.to_bytes())
    "accepted"
  } catch {
    e => e.to_string()
  }
  inspect(out.contains("header version 15"), content="true")
}
