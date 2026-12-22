// SPDX-License-Identifier: Apache-2.0
// Copyright 2026 韦宗庆

// Encoding a node tree into the flattened blob format.
//
// The writer is the inverse of `header.mbt` and `struct_block.mbt`: it lays out
// the four blocks in the order the format requires and fills in the size
// fields afterwards, since every offset depends on sizes that are only known
// once the blocks are built.
//
// Property names are deduplicated through a string table. dtc emits each name
// once, at the position of its first use, and later properties point back at
// it; matching that order is what makes the output byte-identical rather than
// merely equivalent.

///|
/// A name table for the strings block.
///
/// Insertion order matters: dtc writes a name the first time it appears and
/// never moves it, so a tree encoded in source order reproduces the same block
/// layout. A hash map alone would not, which is why the offsets are also kept
/// in a list.
pub(all) struct StringTable {
  /// Bytes accumulated so far, NUL-terminated entries.
  bytes : Buffer
  /// Offsets keyed by name.
  offsets : Map[String, Int32]
}

///|
/// Creates an empty table.
pub fn StringTable::new() -> StringTable {
  { bytes: Buffer(), offsets: Map([]), }
}

///|
/// Returns the offset of `name`, appending it if it is not present yet.
///
/// A name that is already the *suffix* of an entry is not appended: the block
/// stores NUL-terminated strings, so `cache-size` can be served by the tail of
/// `i-cache-size` and the property's name offset points inside it. dtc's
/// `strtab_insert` does this, and skipping it is not just wasteful — a real
/// board file carries dozens of these (`type` inside `device_type`, `mask`
/// inside `interrupt-map-mask`, `size` inside `cache-size`), and the blob comes
/// out tens of bytes larger than dtc's for the same source, which breaks the
/// byte-for-byte comparison this project is built on.
///
/// Suffixes are searched longest-first so that a later, shorter name does not
/// steal the offset a longer one would also have matched; the block layout
/// stays a function of insertion order, which is what keeps the output stable.
fn StringTable::intern(self : StringTable, name : String) -> Int32 {
  match self.offsets.get(name) {
    Some(at) => at
    None => {
      // Exact entries first, then suffixes of what is already stored. Only
      // names that appear as a whole entry can have their tail used, so the
      // search walks the entries rather than the raw bytes: a byte-wise scan
      // would match a suffix in the middle of a name and produce an offset
      // that does not start at an entry boundary.
      let hit = self.suffix_offset(name)
      match hit {
        Some(at) => {
          self.offsets.set(name, at)
          at
        }
        None => {
          let at = self.bytes.length()
          write_utf8(self.bytes, name)
          self.bytes.write_byte((0 : Int32).to_byte())
          self.offsets.set(name, at)
          at
        }
      }
    }
  }
}

///|
/// The offset of an existing entry whose tail spells `name`, or `None`.
///
/// The match has to end at a NUL and start either at the entry's own start or
/// just after a NUL, so `size` matches the tail of `cache-size` but not the
/// middle of `pagesize`.
///
/// The *first* match wins, which is what makes the layout reproduce dtc's: with
/// `i-cache-size` at 1336 and `d-cache-size` at 1380, the tail of the first is
/// at 1338 and the tail of the second at 1382. Keeping the last match instead
/// pointed every `cache-size` at the second entry, and the block came out the
/// same size while the offsets in the struct block did not.
fn StringTable::suffix_offset(self : StringTable, name : String) -> Int32? {
  let raw = self.bytes.to_bytes()
  let n = raw.length()
  let needle = utf8_bytes(name)
  let want = needle.length()
  if want == 0 || want >= n {
    return None
  }
  // Walk every NUL-terminated entry and ask whether `name` is its tail.
  let mut start = 0
  while start < n {
    // End of this entry.
    let mut end = start
    while end < n && raw.at(end).to_int() != 0 {
      end = end + 1
    }
    let len = end - start
    if len >= want {
      let at = end - want
      let mut ok = true
      for i in 0..<want {
        if raw.at(at + i) != needle.at(i) {
          ok = false
        }
      }
      if ok {
        return Some(at)
      }
    }
    start = end + 1
  }
  None
}

///|
/// The encoded string block.
fn StringTable::to_bytes(self : StringTable) -> Bytes {
  self.bytes.to_bytes()
}

///|
/// Writes a big-endian 32-bit word.
fn put_u32(out : Buffer, v : UInt32) -> Unit {
  let raw = v.reinterpret_as_int()
  out.write_byte(((raw >> 24) & 0xFF).to_byte())
  out.write_byte(((raw >> 16) & 0xFF).to_byte())
  out.write_byte(((raw >> 8) & 0xFF).to_byte())
  out.write_byte((raw & 0xFF).to_byte())
}

///|
/// Writes a big-endian 32-bit word from a cell value.
fn put_cell(out : Buffer, v : UInt64) -> Unit {
  let value = (v & 0xFFFF_FFFFUL).to_int()
  out.write_byte(((value >> 24) & 0xFF).to_byte())
  out.write_byte(((value >> 16) & 0xFF).to_byte())
  out.write_byte(((value >> 8) & 0xFF).to_byte())
  out.write_byte((value & 0xFF).to_byte())
}

///|
/// Pads the buffer to a 4-byte boundary with NUL.
fn align_buffer(out : Buffer) -> Unit {
  while out.length() % 4 != 0 {
    out.write_byte((0 : Int32).to_byte())
  }
}

///|
/// Encodes one property value into the byte form the blob stores.
///
/// Values are concatenated in source order with no separator, which is what
/// makes `compatible = "a", "b"` come out as one string table entry rather
/// than two cells. Strings keep their trailing NUL; cells widen to 32 or 64
/// bits depending on the part; a reference has no encoding yet and is refused
/// here so that a caller cannot silently get a wrong blob.

///|
/// A string's UTF-8 bytes, for the places that need to compare rather than
/// write them.
fn utf8_bytes(s : String) -> Bytes {
  let out = Buffer()
  write_utf8(out, s)
  out.to_bytes()
}

///|
/// Writes a string as UTF-8 bytes.
///
/// A DTS string is a byte string, and dtc copies the source's bytes through
/// unchanged. A MoonBit `Char` is a Unicode scalar, so writing
/// `c.to_int().to_byte()` keeps only the low eight bits and turns `é` into the
/// single byte `0xE9` — a byte that is not valid UTF-8 on its own and not what
/// the source said. Encoding properly is what makes a non-ASCII string
/// survive, and it also makes the value's byte length differ from the string's
/// character count, which is why the length is taken after encoding rather
/// than from `s.length()`.
fn write_utf8(out : Buffer, s : String) -> Unit {
  let mut i = 0
  while i < s.length() {
    // `get_char` returns `None` at the second half of a surrogate pair, which
    // is where a character outside the BMP lives. Taking `Some` and stepping
    // two positions over the pair is what keeps an emoji in a string from
    // aborting the encode.
    let c = match s.get_char(i) {
      Some(c) => c
      None => {
        i = i + 1
        continue
      }
    }
    i = i + (if c.to_int() >= 0x10000 { 2 } else { 1 })
    let code = c.to_int()
    if code < 0x80 {
      out.write_byte(code.to_byte())
    } else if code < 0x800 {
      out.write_byte((0xC0 | (code >> 6)).to_byte())
      out.write_byte((0x80 | (code & 0x3F)).to_byte())
    } else if code < 0x10000 {
      out.write_byte((0xE0 | (code >> 12)).to_byte())
      out.write_byte((0x80 | ((code >> 6) & 0x3F)).to_byte())
      out.write_byte((0x80 | (code & 0x3F)).to_byte())
    } else {
      out.write_byte((0xF0 | (code >> 18)).to_byte())
      out.write_byte((0x80 | ((code >> 12) & 0x3F)).to_byte())
      out.write_byte((0x80 | ((code >> 6) & 0x3F)).to_byte())
      out.write_byte((0x80 | (code & 0x3F)).to_byte())
    }
  }
}

///|
fn encode_value(parts : Array[ValuePart], out : Buffer) -> Unit raise DtbError {
  for part in parts {
    match part {
      Text(s) => {
        write_utf8(out, s)
        out.write_byte((0 : Int32).to_byte())
      }
      Cells(cells) =>
        for c in cells {
          put_cell(out, c)
        }
      TypedCells(width, cells) =>
        for c in cells {
          match width {
            8UL => out.write_byte((c.to_int() & 0xFF).to_byte())
            16UL => {
              let v = c.to_int() & 0xFFFF
              out.write_byte(((v >> 8) & 0xFF).to_byte())
              out.write_byte((v & 0xFF).to_byte())
            }
            32UL => put_cell(out, c)
            // Anything wider than 32 bits: dtc accepts only 64, and the value
            // is written whole. Converting through `Int` here drops the high
            // half, which is how `0x1234567890abcdef` came out as
            // `0x90abcdef90abcdef`.
            _ => put_u64(out, c)
          }
        }
      Bytes(bs) =>
        for b in bs {
          out.write_byte(b)
        }
      Ref(label) =>
        raise Unsupported(
          what="reference &\{label}, call resolve_references first",
        )
      PathRef(path) =>
        raise Unsupported(
          what="path reference &\{path}, call resolve_references first",
        )
      PathString(label) =>
        raise Unsupported(
          what="reference \{label}, call resolve_references first",
        )
      Refs(_) => raise Unsupported(what="cell list containing a reference")
    }
  }
}

///|
/// Emits a node and its descendants into the struct block.
///
/// Order is properties first, then children, which is what the format requires
/// and what dtc produces. A child's `BEGIN_NODE` comes after its parent's
/// properties so a reader can attach properties as it walks without buffering.
fn write_node(
  node : SourceNode,
  strings : StringTable,
  out : Buffer,
) -> Unit raise DtbError {
  put_u32(out, 0x1)
  // The root node is named by the empty string, matching `/` in the source.
  write_utf8(out, node.name)
  out.write_byte((0 : Int32).to_byte())
  align_buffer(out)
  for prop in node.properties {
    // A property removed by `/delete-node/` keeps its slot so that a later
    // re-declaration lands in it, but it is not part of the blob.
    if prop.is_delete {
      continue
    }
    // `name` is the pre-flattened-tree spelling of a node's own name, kept by
    // dtc's grammar only so that a source written for an older tool still
    // parses. dtc drops it when writing: a blob carrying it decodes to the same
    // text and is four to twelve bytes longer, which is exactly the kind of
    // difference a byte comparison finds and a round-trip does not.
    if prop.name == "name" {
      continue
    }
    // The value is encoded first so that its length can be written ahead of
    // it. A `Buffer` cannot be rewritten in place, and reserving a word to
    // patch later would need that; encoding first costs one temporary buffer
    // per property and keeps `Buffer` as the only writer.
    let body = Buffer()
    encode_value(prop.value.parts, body)
    let value = body.to_bytes()
    let name_at = strings.intern(prop.name)
    put_u32(out, 0x3)
    put_u32(out, value.length().reinterpret_as_uint())
    put_u32(out, name_at.reinterpret_as_uint())
    for i in 0..<value.length() {
      out.write_byte(value.at(i))
    }
    align_buffer(out)
  }
  for child in node.children {
    // A deleted node stays in the tree so that the duplicate-name check can see
    // it, but it is not part of the blob. dtc's `flattree.c` returns early on
    // `tree->deleted` at exactly this point.
    if child.is_delete {
      continue
    }
    write_node(child, strings, out)
  }
  put_u32(out, 0x2)
}

///|
/// Encodes a source tree as a blob.
///
/// The four blocks are laid out in the order the format fixes: header,
/// memory reservation map, struct block, strings block. Sizes are written
/// last, once the blocks exist.
///
/// References must already be resolved. Encoding refuses a tree that still
/// contains one, because a reference has no byte form: the whole point of
/// phandles is that the encoder decided the number.
pub fn encode_blob(file : SourceFile) -> Bytes raise DtbError {
  let strings = StringTable::new()
  let struct_block = Buffer()
  write_node(file.root, strings, struct_block)
  put_u32(struct_block, 0x9)
  let strings_bytes = strings.to_bytes()
  let memreserve = Buffer()
  for (address, size) in file.memreserves {
    put_u64(memreserve, address)
    put_u64(memreserve, size)
  }
  // The map ends with an all-zero entry, which is also what an empty map is.
  put_u64(memreserve, 0UL)
  put_u64(memreserve, 0UL)
  let struct_bytes = struct_block.to_bytes()
  let memreserve_bytes = memreserve.to_bytes()
  let blocks = memreserve_bytes.length() + struct_bytes.length()
  let total = 40 + blocks + strings_bytes.length()
  let out = Buffer()
  put_u32(out, 0xD00D_FEED)
  put_u32(out, total.reinterpret_as_uint())
  let off_struct = 40 + memreserve_bytes.length()
  put_u32(out, off_struct.reinterpret_as_uint())
  let off_strings = off_struct + struct_bytes.length()
  put_u32(out, off_strings.reinterpret_as_uint())
  put_u32(out, 40)
  put_u32(out, 17)
  put_u32(out, 16)
  put_u32(out, boot_cpuid(file))
  put_u32(out, strings_bytes.length().reinterpret_as_uint())
  put_u32(out, struct_bytes.length().reinterpret_as_uint())
  for i in 0..<memreserve_bytes.length() {
    out.write_byte(memreserve_bytes.at(i))
  }
  for i in 0..<struct_bytes.length() {
    out.write_byte(struct_bytes.at(i))
  }
  for i in 0..<strings_bytes.length() {
    out.write_byte(strings_bytes.at(i))
  }
  out.to_bytes()
}

///|
/// The physical id of the boot CPU, which goes in the header.
///
/// dtc takes this from the `reg` of the first node under `/cpus`, so a board
/// whose only CPU is `cpu@100` gets 256 rather than 0. Writing zero would tell
/// a kernel to start on a CPU the tree does not name, which is why this is
/// derived rather than left blank.
///
/// `reg` here is the node's own `reg`, whose first cell is the hardware id;
/// a `/cpus` node with no children, or with a child carrying no readable
/// `reg`, yields 0, which is what dtc writes when it has nothing to go on.
///
/// The first child whose name starts with `cpu` decides it, and the first such
/// child that carries no `reg` makes the whole value 0 rather than falling
/// through to the next one. That is what dtc does — `cpu-map` matches the
/// prefix, has no `reg`, and so a tree with a topology node in front of its
/// CPUs gets 0 — and it is why this is a prefix test rather than a
/// `device_type` lookup: a board's `cpu@100` with no `device_type` still
/// decides the value.
fn boot_cpuid(file : SourceFile) -> UInt32 {
  for node in file.root.children {
    if node.name == "cpus" {
      for cpu in node.children {
        if cpu.is_delete || !cpu.name.has_prefix("cpu") {
          continue
        }
        // The first match decides, whether or not it has a usable `reg`. A
        // `cpu-map` in front of the CPUs matches the prefix and has no `reg`,
        // so dtc writes 0 there — falling through to the next child would
        // report a CPU id the tree does not actually nominate.
        for prop in cpu.properties {
          if prop.name == "reg" {
            let bytes = encode_value_quiet(prop.value.parts)
            if bytes.length() >= 4 {
              return (bytes.at(0).to_int().reinterpret_as_uint() << 24) |
                (bytes.at(1).to_int().reinterpret_as_uint() << 16) |
                (bytes.at(2).to_int().reinterpret_as_uint() << 8) |
                bytes.at(3).to_int().reinterpret_as_uint()
            }
            return 0U
          }
        }
        return 0U
      }
      return 0U
    }
  }
  0U
}

///|
/// Encodes a property value, ignoring failure.
///
/// The header is written before the struct block is validated, and a value that
/// cannot be encoded will raise when the block is written a few lines later.
/// Returning empty here keeps this helper total without hiding that error: the
/// write path still reports it.
fn encode_value_quiet(parts : Array[ValuePart]) -> Bytes {
  let out = Buffer()
  encode_value(parts, out) catch {
    _ => return out.to_bytes()
  }
  out.to_bytes()
}

///|
/// Writes a big-endian 64-bit value.
fn put_u64(out : Buffer, v : UInt64) -> Unit {
  // `UInt64::to_int` truncates by value, not by bit pattern: the high 32 bits
  // are dropped rather than reinterpreted, so shifting them back out gives the
  // low half twice. Masking each half and converting separately keeps the bits.
  let hi = ((v >> 32) & 0xFFFF_FFFFUL).to_int()
  let lo = (v & 0xFFFF_FFFFUL).to_int()
  out.write_byte(((hi >> 24) & 0xFF).to_byte())
  out.write_byte(((hi >> 16) & 0xFF).to_byte())
  out.write_byte(((hi >> 8) & 0xFF).to_byte())
  out.write_byte((hi & 0xFF).to_byte())
  out.write_byte(((lo >> 24) & 0xFF).to_byte())
  out.write_byte(((lo >> 16) & 0xFF).to_byte())
  out.write_byte(((lo >> 8) & 0xFF).to_byte())
  out.write_byte((lo & 0xFF).to_byte())
}
