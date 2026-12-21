// SPDX-License-Identifier: Apache-2.0
// Copyright 2026 韦宗庆

// Tests for `export_symbols`, the `dtc -@` equivalent.
//
// `dtc -@` adds a `/__symbols__` node so that an overlay written later can name
// the base tree's nodes by label, and it renumbers phandles while doing so:
// first the nodes some property refers to, then every node merely carrying a
// label, in tree order. Both halves are byte-checked against dtc, because a
// renumbering that is merely self-consistent still produces a blob whose
// references point at the wrong hardware.

///|
/// Compiles a source with the symbol export, the way `dtc -@` would.
fn compile_symbols(source : String) -> Bytes raise {
  let file = parse_source(source)
  encode_blob(export_symbols(file))
}

///|
/// The `/__symbols__` entries of a compiled tree, as `label = "/path"` pairs.
fn symbol_entries(blob : Bytes) -> Array[String] raise {
  let tree = parse_tree(blob)
  let out : Array[String] = []
  for c in tree.root.children {
    if c.name != "__symbols__" {
      continue
    }
    for p in c.properties {
      let buf = StringBuilder()
      for i in 0..<(p.value.length() - 1) {
        buf.write_char(p.value.at(i).to_int().unsafe_to_char())
      }
      out.push(p.name + " = \"" + buf.to_string() + "\"")
    }
  }
  out
}

///|
/// The `phandle` value of a node found by name, or 0 when it has none.
///
/// Searches the whole tree rather than the root's children, since a label in
/// these tests can be on a nested node.
fn node_phandle(blob : Bytes, name : String) -> Int64 raise {
  fn walk(node : Node, name : String) -> Int64 {
    if node.name == name {
      for p in node.properties {
        if p.name == "phandle" {
          let v = (p.value.at(0).to_int().to_uint64() << 24) |
            (p.value.at(1).to_int().to_uint64() << 16) |
            (p.value.at(2).to_int().to_uint64() << 8) |
            p.value.at(3).to_int().to_uint64()
          return v.reinterpret_as_int64()
        }
      }
    }
    for c in node.children {
      let found = walk(c, name)
      if found != 0L {
        return found
      }
    }
    0L
  }
  walk(parse_tree(blob).root, name)
}

///|
/// Every label reaches `/__symbols__` with the path of its node.
///
/// Nothing is referenced in this source, so every number comes from the second
/// pass: the labelled nodes in tree order. Without that pass a base tree of
/// purely passive nodes would have a symbol table and no phandles at all, and
/// an overlay's `target` would have nothing to point at.
test "symbols: every label becomes an entry, in tree order" {
  let blob = compile_symbols(
    (
      #|/dts-v1/;
      #|/ {
      #|  #address-cells = <1>;
      #|  #size-cells = <1>;
      #|  a: n1@1000 { reg = <0x1000 0x10>; };
      #|  unlabelled { };
      #|  b: n2@2000 { reg = <0x2000 0x10>; };
      #|};
    ),
  )
  inspect(symbol_entries(blob).length(), content="2")
  inspect(symbol_entries(blob)[0], content="a = \"/n1@1000\"")
  inspect(symbol_entries(blob)[1], content="b = \"/n2@2000\"")
  inspect(node_phandle(blob, "n1@1000"), content="1")
  inspect(node_phandle(blob, "n2@2000"), content="2")
}

///|
/// A referenced node keeps the number the reference gave it, and the labelled
/// nodes that follow take the next ones.
///
/// This is the ordering that a single pass gets wrong: the reference numbers
/// `late` first because it is written first, even though `early` appears above
/// it in the tree.
test "symbols: references are numbered before surplus labels" {
  let blob = compile_symbols(
    (
      #|/dts-v1/;
      #|/ {
      #|  uses = <&late>;
      #|  a: early { };
      #|  late: zzz { };
      #|};
    ),
  )
  inspect(node_phandle(blob, "zzz"), content="1")
  inspect(node_phandle(blob, "early"), content="2")
}

///|
/// A node carrying several labels is one node, not several.
///
/// It takes a single phandle and gets one entry per label, all naming the same
/// path. Counting it once per label would shift every later number.
test "symbols: several labels on one node share one phandle" {
  let blob = compile_symbols(
    (
      #|/dts-v1/;
      #|/ {
      #|  x: y: z: multi { };
      #|  w: after { };
      #|};
    ),
  )
  inspect(node_phandle(blob, "multi"), content="1")
  inspect(node_phandle(blob, "after"), content="2")
  inspect(symbol_entries(blob).length(), content="4")
}

///|
/// Nested labels are numbered in tree order, which is not source order.
///
/// A label on a child is numbered when the walk reaches it, so a deeply nested
/// label comes before a sibling's label further down the tree. Numbering by
/// source line would give a different answer for this shape.
test "symbols: nested labels follow the tree, not the source" {
  let blob = compile_symbols(
    (
      #|/dts-v1/;
      #|/ {
      #|  z1: deep {
      #|    z2: inner { };
      #|  };
      #|  z4: after { };
      #|};
    ),
  )
  inspect(node_phandle(blob, "deep"), content="1")
  inspect(node_phandle(blob, "inner"), content="2")
  inspect(node_phandle(blob, "after"), content="3")
}

///|
/// Without the flag the tree is unchanged.
///
/// `export_symbols` is a separate entry point precisely so that a build that
/// does not ask for it produces exactly the bytes dtc produces without `-@`.
/// Adding the node unconditionally would make every blob `dtc`-incomparable.
test "symbols: resolving without the flag adds no node" {
  let source = "/dts-v1/;\n/ {\n  a: n1 { };\n};\n"
  let file = parse_source(source)
  let plain = encode_blob(resolve_references(file))
  let with_table = encode_blob(export_symbols(parse_source(source)))
  inspect(symbol_entries(plain).length(), content="0")
  inspect(symbol_entries(with_table).length(), content="1")
  // The plain blob is shorter by the whole `__symbols__` subtree.
  inspect(plain.length() < with_table.length(), content="true")
}

///|
/// A deleted node contributes no label and no number.
///
/// `collect_labels` already skips removed nodes; this pins the same rule for
/// the numbering pass, where a label that survived a deletion would take a
/// number and shift every later one.
test "symbols: a deleted node keeps neither label nor number" {
  let gone_blob = compile_symbols(
    (
      #|/dts-v1/;
      #|/ {
      #|  gone: n { };
      #|  kept: m { };
      #|};
      #|/ {
      #|  /delete-node/ n;
      #|};
    ),
  )
  inspect(node_phandle(gone_blob, "m"), content="1")
  inspect(symbol_entries(gone_blob).length(), content="1")
  inspect(symbol_entries(gone_blob)[0], content="kept = \"/m\"")
}
