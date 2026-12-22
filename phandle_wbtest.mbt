// SPDX-License-Identifier: Apache-2.0
// Copyright 2026 韦宗庆

// Reference resolution tests.
//
// The numbering has to match dtc's, or a blob that parses fine points at the
// wrong node. The `nested` fixture already covers the common case through the
// byte comparison; these cases cover the ones it does not reach.

///|
/// Parses, resolves and encodes a source string.
fn encode_source(src : String) -> Bytes raise {
  encode_blob(resolve_references(parse_source(src)))
}

///|
/// Reads a `phandle` property from a node of a resolved tree.
fn phandle_of(file : SourceFile, path : Array[String]) -> UInt64 raise {
  let node = navigate(file.root, path, 0)
  for p in node.properties {
    if p.name == "phandle" {
      match p.value.parts[0] {
        Cells(cells) => return cells[0]
        _ => ()
      }
    }
  }
  raise Failure("no phandle at the requested path")
}

///|
/// Walks to a node by name.
fn navigate(
  node : SourceNode,
  path : Array[String],
  at : Int32,
) -> SourceNode raise {
  if at >= path.length() {
    return node
  }
  for c in node.children {
    if c.name == path[at] {
      return navigate(c, path, at + 1)
    }
  }
  raise Failure("no node named \{path[at]}")
}

///|
/// A node nobody refers to gets no phandle. dtc only assigns one where it is
/// needed, and adding one anyway would change the byte output.
test "unreferenced node gets no phandle" {
  let src =
    #|/dts-v1/;
    #|/ {
    #|  lonely { };
    #|};
  let file = resolve_references(parse_source(src))
  let node = navigate(file.root, ["lonely"], 0)
  let mut found = false
  for p in node.properties {
    if p.name == "phandle" {
      found = true
    }
  }
  inspect(found, content="false")
}

///|
/// Numbering starts at 1 and follows the order the source first refers to each
/// node, which is not the same as tree order. dtc numbers references as it
/// resolves them, so a board whose clock is referred to first gets 1 for the
/// clock even when another node appears earlier in the file.
test "phandle numbering follows reference order" {
  let src =
    #|/dts-v1/;
    #|/ {
    #|  a: alpha { };
    #|  b: beta { };
    #|  use {
    #|    x = <&b &a>;
    #|  };
    #|};
  let file = resolve_references(parse_source(src))
  // `beta` is referred to first in the value, so it is numbered first even
  // though `alpha` appears earlier in the file.
  inspect(phandle_of(file, ["beta"]), content="1")
  inspect(phandle_of(file, ["alpha"]), content="2")
}

///|
/// An explicit `phandle` keeps its number and is not reassigned.
test "explicit phandle is kept" {
  let src =
    #|/dts-v1/;
    #|/ {
    #|  a: alpha { phandle = <7>; };
    #|  use { x = <&a>; };
    #|};
  let file = resolve_references(parse_source(src))
  inspect(phandle_of(file, ["alpha"]), content="7")
}

///|
/// A label that is never bound is an error, reported by name.
test "unknown label" {
  let src =
    #|/dts-v1/;
    #|/ { use { x = <&missing>; }; };
  let out = try {
    let _ = resolve_references(parse_source(src))
    "resolved"
  } catch {
    e => e.to_string()
  }
  inspect(out, content="reference to unknown label 'missing'")
}

///|
/// A path reference needs no label and resolves directly.
test "path reference resolves" {
  let src =
    #|/dts-v1/;
    #|/ {
    #|  soc { bus { }; };
    #|  use { x = <&{/soc/bus}>; };
    #|};
  let file = resolve_references(parse_source(src))
  inspect(phandle_of(file, ["soc", "bus"]), content="1")
}

///|
/// Two nodes claiming the same label is rejected: the references in the file
/// would otherwise have no single meaning.
test "duplicate label" {
  let src =
    #|/dts-v1/;
    #|/ {
    #|  a: one { };
    #|  a: two { };
    #|};
  let out = try {
    let _ = resolve_references(parse_source(src))
    "resolved"
  } catch {
    e => e.to_string()
  }
  inspect(out, content="label 'a' used on both /one and /two")
}

///|
/// A resolved reference has to encode, and the resulting blob has to parse
/// back with the phandle visible.
test "resolved tree round-trips" {
  let src =
    #|/dts-v1/;
    #|/ {
    #|  intc: interrupt-controller { interrupt-controller; };
    #|  serial { interrupt-parent = <&intc>; };
    #|};
  let blob = encode_source(src)
  let header = parse_header(blob)
  let struct_bounds = Bounds::of_range(
    blob,
    header.off_dt_struct,
    header.off_dt_struct + header.size_dt_struct,
  )
  let strings_bounds = Bounds::of_range(
    blob,
    header.off_dt_strings,
    header.off_dt_strings + header.size_dt_strings,
  )
  let tree = parse_struct(struct_bounds, strings_bounds)
  inspect(tree.warnings.length(), content="0")
  let serial = tree.root.children[1]
  inspect(serial.name, content="serial")
  let parent = serial.properties[0]
  inspect(parent.name, content="interrupt-parent")
  // One cell holding phandle 1.
  inspect(parent.value.length(), content="4")
  inspect(parent.value.at(3).to_int(), content="1")
}

///|
/// An explicit phandle does not collide with an assigned one.
///
/// dtc keeps a counter and advances it past every number already in the tree
/// before using it, so a node holding 100 leaves the others at 1, 2, 3. The
/// counter here started at 1 and ignored what was already taken, so a node
/// with an explicit 1 and the next auto-numbered one both came out as 1, and a
/// reference to either resolved to whichever the reader found last.
test "phandle: an explicit value does not collide" {
  let blob = compile(
    (
      #|/dts-v1/;
      #|/ {
      #|  x = <&a &b>;
      #|  a: a { phandle = <1>; };
      #|  b: b { };
      #|};
    ),
  )
  let tree = parse_tree(blob)
  let mut a = 0U
  let mut b = 0U
  for c in tree.root.children {
    for p in c.properties {
      if p.name == "phandle" {
        let v = (p.value.at(0).to_int().reinterpret_as_uint() << 24) |
          (p.value.at(1).to_int().reinterpret_as_uint() << 16) |
          (p.value.at(2).to_int().reinterpret_as_uint() << 8) |
          p.value.at(3).to_int().reinterpret_as_uint()
        if c.name == "a" {
          a = v
        } else {
          b = v
        }
      }
    }
  }
  inspect(a, content="1")
  inspect(b, content="2")
}

///|
/// A high explicit value leaves a hole rather than pushing the counter up.
///
/// The counter fills the lowest free number, so an explicit 100 does not make
/// the next node 101 — it makes it 1, which is what dtc produces.
test "phandle: a high explicit value leaves a hole" {
  let blob = compile(
    (
      #|/dts-v1/;
      #|/ {
      #|  x = <&a &b>;
      #|  a: a { phandle = <100>; };
      #|  b: b { };
      #|};
    ),
  )
  let tree = parse_tree(blob)
  for c in tree.root.children {
    for p in c.properties {
      if p.name == "phandle" && c.name == "b" {
        let v = (p.value.at(0).to_int().reinterpret_as_uint() << 24) |
          (p.value.at(1).to_int().reinterpret_as_uint() << 16) |
          (p.value.at(2).to_int().reinterpret_as_uint() << 8) |
          p.value.at(3).to_int().reinterpret_as_uint()
        inspect(v, content="1")
      }
    }
  }
}

///|
/// `&{label/path}` resolves relative to the node the label names.
///
/// The kernel writes this form inside a patch block, where the node a patch
/// declares has no absolute path yet. Treating the whole thing as a single
/// label matched nothing, and dtc resolves it.
test "phandle: a label-relative path reference resolves" {
  let blob = compile(
    (
      #|/dts-v1/;
      #|/ {
      #|  q = <&{a/xx}>;
      #|  a: a { xx: xx { }; };
      #|};
    ),
  )
  let tree = parse_tree(blob)
  for c in tree.root.children {
    if c.name == "a" {
      for inner in c.children {
        if inner.name == "xx" {
          let mut found = false
          for p in inner.properties {
            if p.name == "phandle" {
              found = true
            }
          }
          inspect(found, content="true")
        }
      }
    }
  }
}

///|
/// A path reference that names no node is an error, not a silent phandle.
///
/// dtc's `get_node_by_ref` returns NULL here and the reference check fails the
/// file. Accepting it produced a blob whose cell pointed at whatever number the
/// missing node would have had.
test "phandle: a path reference to a missing node is rejected" {
  let result = try {
    let _ = encode_source(
      (
        #|/dts-v1/;
        #|/ {
        #|  q = <&{/does/not/exist}>;
        #|  a { };
        #|};
      ),
    )
    "accepted"
  } catch {
    UnknownPath(path~) => "unknown path: " + path
    e => "other: " + e.to_string()
  }
  inspect(result, content="unknown path: /does/not/exist")
}

///|
/// A bare `&{...}` alias value goes through the same path resolution.
///
/// The alias rewrite and the phandle rewrite are separate functions, so a fix
/// in one does not reach the other; both now resolve the braced form through
/// `resolve_reference_path`.
test "phandle: a bare path reference in an alias resolves" {
  let blob = compile(
    (
      #|/dts-v1/;
      #|/ {
      #|  aliases { serial = &{soc/uart}; };
      #|  soc: soc { uart: uart { }; };
      #|};
    ),
  )
  let tree = parse_tree(blob)
  for c in tree.root.children {
    if c.name == "aliases" {
      for p in c.properties {
        if p.name == "serial" {
          let bounds = Bounds::of_bytes(p.value)
          let text = bounds.cstr(0L, bounds.length()) catch { _ => ("", 0L) }
          inspect(text.0, content="/soc/uart")
        }
      }
    }
  }
}

///|
/// A bare `&{...}` alias value naming no node is rejected the same way.
test "phandle: a bare path reference to a missing node is rejected" {
  let result = try {
    let _ = encode_source(
      (
        #|/dts-v1/;
        #|/ {
        #|  aliases { serial = &{/nope}; };
        #|  a { };
        #|};
      ),
    )
    "accepted"
  } catch {
    UnknownPath(path~) => "unknown path: " + path
    e => "other: " + e.to_string()
  }
  inspect(result, content="unknown path: /nope")
}

///|
/// `-@` with no label anywhere writes no `/__symbols__` at all.
///
/// dtc's `generate_label_tree` returns early when the tree has no labelled
/// node, so the node is absent rather than present and empty. Writing an empty
/// one changed the bytes of every blob built with the flag.
test "phandle: no symbols node when no node is labelled" {
  let file = export_symbols(parse_source("/dts-v1/;\n/ { a = <1>; c { }; };\n"))
  let mut found = false
  for c in file.root.children {
    if c.name == "__symbols__" {
      found = true
    }
  }
  inspect(found, content="false")
}
