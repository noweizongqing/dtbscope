// SPDX-License-Identifier: Apache-2.0
// Copyright 2026 韦宗庆

// Overlay tests.
//
// Building an overlay is the half of the feature that dtc can check directly:
// the plugin source compiles to a blob with `__fixups__` in it, and dtc
// produces the same bytes for the same source with -@.

///|
/// Builds an overlay from a fixture and encodes it.
fn build_fixture(name : String) -> Bytes raise {
  let src = @fs.read_file_to_string("internal/fixtures/" + name)
  let file = parse_source(src)
  encode_blob(build_overlay(file))
}

///|
/// The overlay fixture, byte for byte against `dtc -@ -I dts -O dtb`.
///
/// This is the one test that says the fixup layout is right: an overlay whose
/// `__fixups__` entries name the wrong property or the wrong byte offset still
/// loads, and patches the wrong word.
test "overlay: byte-identical to dtc" {
  let mine = build_fixture("overlay-uart.dts")
  let theirs = @fs.read_file_to_bytes("internal/fixtures/overlay-uart.dtbo")
  inspect(first_difference(mine, theirs), content="identical")
}

///|
/// A plugin that is not marked `/plugin/` is not an overlay.
test "not a plugin" {
  let out = try {
    let file = parse_source("/dts-v1/; / { };")
    let _ = build_overlay(file)
    "built"
  } catch {
    e => e.to_string()
  }
  inspect(out, content="bad fixup: source is not marked /plugin/")
}

///|
/// Reads the base and overlay fixtures and applies the second to the first.
fn apply_fixtures() -> Tree raise {
  let base_bytes = @fs.read_file_to_bytes("internal/fixtures/overlay-base.dtb")
  let base = read_tree(base_bytes)
  let over_bytes = @fs.read_file_to_bytes("internal/fixtures/overlay-uart.dtbo")
  let over = parse_overlay(read_tree(over_bytes))
  apply_overlay(base, over)
}

///|
/// Decodes a blob into a tree.
fn read_tree(blob : Bytes) -> Tree raise {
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
  parse_struct(struct_bounds, strings_bounds)
}

///|
/// Walks to a node by path.
fn node_at(tree : Tree, path : String) -> Node raise {
  let mut current = tree.root
  for segment in split_segments(path) {
    let mut found = false
    for child in current.children {
      if child.name == segment {
        current = child
        found = true
      }
    }
    if !found {
      raise Failure("no node at \{path}")
    }
  }
  current
}

///|
/// Splits a path into its segments.
fn split_segments(path : String) -> Array[String] {
  let out : Array[String] = []
  let mut start = 0
  for i in 0..<path.length() {
    if path.get_char(i).unwrap() == '/' {
      if i > start {
        out.push(path[start:i].to_owned())
      }
      start = i + 1
    }
  }
  if path.length() > start {
    out.push(path[start:].to_owned())
  }
  out
}

///|
/// Reads a property value as a string.
fn prop_text(node : Node, name : String) -> String raise {
  for prop in node.properties {
    if prop.name == name {
      let value = Bounds::of_bytes(prop.value)
      let text = value.cstr(0L, value.length())
      return text.0
    }
  }
  raise Failure("no property \{name}")
}

///|
/// Reads a property value as one cell.
fn prop_cell(node : Node, name : String) -> Int32 raise {
  for prop in node.properties {
    if prop.name == name {
      let value = Bounds::of_bytes(prop.value)
      let read = value.read_u32(Cursor::big(0L))
      return read.0.reinterpret_as_int()
    }
  }
  raise Failure("no property \{name}")
}

///|
/// The whole point of an overlay: the base tree disabled the UART and the
/// overlay enables it, adding properties the base did not have.
test "applying the overlay enables the uart" {
  let merged = apply_fixtures()
  let uart = node_at(merged, "/soc/serial@2000")
  inspect(prop_text(uart, "status"), content="okay")
  inspect(prop_cell(uart, "clock-frequency"), content="115200")
  inspect(prop_cell(uart, "interrupts"), content="5")
}

///|
/// Properties the base tree set that the overlay did not mention have to
/// survive: this is what separates merging from replacing.
test "unmentioned properties survive the merge" {
  let merged = apply_fixtures()
  let uart = node_at(merged, "/soc/serial@2000")
  inspect(prop_text(uart, "compatible"), content="test,uart")
  // `reg` is two cells; check the first.
  inspect(prop_cell(uart, "reg"), content="8192")
}

///|
/// The reference to the interrupt controller resolves through the base tree's
/// `__symbols__` and the phandle it already had.
test "cross references resolve into the base tree" {
  let merged = apply_fixtures()
  let uart = node_at(merged, "/soc/serial@2000")
  let intc = node_at(merged, "/soc/interrupt-controller@1000")
  let intc_phandle = prop_cell(intc, "phandle")
  inspect(prop_cell(uart, "interrupt-parent"), content="1")
  inspect(intc_phandle, content="1")
}

///|
/// A base tree built without -@ has no `__symbols__`, so an overlay cannot be
/// resolved against it.
test "base without symbols is rejected" {
  let src = "/dts-v1/; / { soc { uart0: serial@2000 { }; }; };"
  let out = try {
    let base = read_tree(encode_blob(parse_source(src)))
    let over_bytes = @fs.read_file_to_bytes(
      "internal/fixtures/overlay-uart.dtbo",
    )
    let over = parse_overlay(read_tree(over_bytes))
    let _ = apply_overlay(base, over)
    "applied"
  } catch {
    e => e.to_string()
  }
  inspect(
    out,
    content="base tree has no /__symbols__; build it with -@ to export its labels",
  )
}

///|
/// An overlay's properties are merged the way libfdt merges them: one the base
/// already has is replaced where it stands, and a new one is inserted ahead of
/// everything the base declared.
///
/// This is not a cosmetic ordering choice. `fdt_setprop` resizes in place on a
/// name it finds and otherwise calls `fdt_add_property_`, which splices the new
/// property tag at the position of the node's first property. Appending new
/// properties to the end instead produces the same set of properties in a
/// different order — a different blob, with a different struct block and a
/// different strings block.
test "overlay properties are inserted ahead of the base's" {
  let merged = apply_fixtures()
  let uart = node_at(merged, "/soc/serial@2000")
  // The base declared `compatible`, `reg`, `status`. `status` is replaced in
  // place; the two properties the overlay adds go in front of all three.
  let names : Array[String] = []
  for prop in uart.properties {
    names.push(prop.name)
  }
  // `interrupts` and `interrupt-parent` come from the overlay in that source
  // order, so the insert puts the last one it reads at the very front.
  inspect(names.length(), content="7")
  // The overlay's source order is status, clock-frequency, interrupt-parent,
  // interrupts. Each new one is inserted at the front, so the last one read
  // ends up first and the order comes out reversed ahead of the base.
  inspect(names[0], content="interrupts")
  inspect(names[1], content="interrupt-parent")
  inspect(names[2], content="clock-frequency")
  inspect(names[3], content="compatible")
}

///|
/// A patch written against a path emits `target-path`, not a phandle target.
///
/// dtc draws the line by how the target was spelled: `&label` needs a fixup and
/// becomes `target`, while `&{/path}` is resolvable as text and becomes
/// `target-path`. Emitting `target` for the path form produced a phandle the
/// loader had no fixup to fill, so the overlay patched nothing.
test "overlay: a path target becomes target-path" {
  let src =
    #|/dts-v1/;
    #|/plugin/;
    #|&{/soc/i2c@10} { clock = <100>; };
  let file = parse_source(src)
  let built = build_overlay(file)
  let mut found = false
  for child in built.root.children {
    if child.name == "fragment@0" {
      for prop in child.properties {
        if prop.name == "target-path" {
          found = true
        }
        inspect(prop.name == "target", content="false")
      }
    }
  }
  inspect(found, content="true")
}

///|
/// A plugin that needs no fixups has no `__fixups__` node.
///
/// The node is only written when at least one label is unresolved. An empty one
/// is a longer blob for the same source, and dtc does not produce it.
test "overlay: no __fixups__ node when nothing is unresolved" {
  let src =
    #|/dts-v1/;
    #|/plugin/;
    #|&{/soc/i2c@10} { clock = <100>; };
  let built = build_overlay(parse_source(src))
  let mut has_fixups = false
  for child in built.root.children {
    if child.name == "__fixups__" {
      has_fixups = true
    }
  }
  inspect(has_fixups, content="false")
}

///|
/// A label target still produces `target` and a fixup, so the two forms are
/// told apart rather than both being changed.
test "overlay: a label target still produces a fixup" {
  let src =
    #|/dts-v1/;
    #|/plugin/;
    #|&uart { status = "okay"; };
  let built = build_overlay(parse_source(src))
  let mut saw_target = false
  let mut saw_fixups = false
  for child in built.root.children {
    if child.name == "fragment@0" {
      for prop in child.properties {
        if prop.name == "target" {
          saw_target = true
        }
      }
    }
    if child.name == "__fixups__" {
      saw_fixups = true
    }
  }
  inspect(saw_target, content="true")
  inspect(saw_fixups, content="true")
}

///|
/// Applying an overlay fills in the placeholder words a fixup names.
///
/// This never worked: the map from fragment to merged path was keyed on the
/// fixup's label, which names the node that was *referenced* inside the patch.
/// That is a different node from the one the fragment *patched*, so every
/// remapped path missed its target and the references stayed at 0xffffffff.
/// The merge reported success either way, which is what made it silent.
test "overlay: apply patches the placeholders" {
  let base_src =
    #|/dts-v1/;
    #|/ {
    #|  #address-cells = <1>;
    #|  #size-cells = <1>;
    #|  soc { uart0: uart@0 { reg = <0 1>; }; };
    #|};
  let over_src =
    #|/dts-v1/;
    #|/plugin/;
    #|&{/soc} { a { x = <&uart0>; }; };
  let base = encode_blob(export_symbols(parse_source(base_src)))
  let over = encode_blob(build_overlay(parse_source(over_src)))
  let merged = apply_overlay(parse_tree(base), parse_overlay(parse_tree(over)))
  let a = node_at(merged, "/soc/a")
  for p in a.properties {
    if p.name == "x" {
      let v = (p.value.at(0).to_int().reinterpret_as_uint() << 24) |
        (p.value.at(1).to_int().reinterpret_as_uint() << 16) |
        (p.value.at(2).to_int().reinterpret_as_uint() << 8) |
        p.value.at(3).to_int().reinterpret_as_uint()
      // The base tree's uart is its first phandle, so 1.
      inspect(v, content="1")
    }
  }
}

///|
/// Two references to one label produce two NUL-separated strings in
/// `__fixups__`, not one string with a separator.
///
/// The value is a list of strings; joining them with `:` lost every location
/// after the first, and this project's own reader splits on NUL, so it could
/// not read back what it wrote.
test "overlay: a repeated label keeps both locations" {
  let src =
    #|/dts-v1/;
    #|/plugin/;
    #|&{/soc} { a { x = <&uart0>; y = <&uart0 1>; }; };
  let built = build_overlay(parse_source(src))
  for child in built.root.children {
    if child.name == "__fixups__" {
      for prop in child.properties {
        if prop.name == "uart0" {
          // Two parts, each carrying its own NUL.
          inspect(prop.value.parts.length(), content="2")
        }
      }
    }
  }
}

///|
/// A plugin that refers to a node it declares itself writes
/// `/__local_fixups__`.
///
/// The reference resolves inside the plugin, so it becomes a real phandle — but
/// the loader still has to relocate that cell once the overlay's nodes are
/// placed, and this node is what tells it where. A plugin with no internal
/// reference gets no such node, which is dtc's `any_local_fixup_tree` test.
test "overlay: a plugin with an internal reference writes local fixups" {
  let file = parse_source(
    (
      #|/dts-v1/;
      #|/plugin/;
      #|&base { q = <&xx>; l: l { xx: xx { }; }; };
    ),
  )
  let built = build_overlay(file)
  let mut found = false
  for child in built.root.children {
    if child.name == "__local_fixups__" {
      found = true
      // The shadow mirrors the path to the property: the reference sits in
      // `/fragment@0/__overlay__`, so the offset is recorded there.
      let mut inner = false
      for frag in child.children {
        if frag.name == "fragment@0" {
          for over in frag.children {
            if over.name == "__overlay__" {
              for prop in over.properties {
                if prop.name == "q" {
                  inner = true
                  match prop.value.parts[0] {
                    Cells(cells) => inspect(cells[0], content="0")
                    _ => inspect("not cells", content="cells")
                  }
                }
              }
            }
          }
        }
      }
      inspect(inner, content="true")
    }
  }
  inspect(found, content="true")
}

///|
/// A plugin that only names base-tree labels writes no `/__local_fixups__`.
test "overlay: no local fixups without an internal reference" {
  let file = parse_source(
    (
      #|/dts-v1/;
      #|/plugin/;
      #|&base { q = <&zz>; };
    ),
  )
  let built = build_overlay(file)
  let mut found = false
  for child in built.root.children {
    if child.name == "__local_fixups__" {
      found = true
    }
  }
  inspect(found, content="false")
}

///|
/// Internal references in one property record one offset each, in order.
///
/// The offsets are byte positions, so two references to the same node are two
/// entries: `<&x &y &x>` is `0x00 0x04 0x08`, which is what dtc writes.
test "overlay: local fixup offsets follow the reference order" {
  let file = parse_source(
    (
      #|/dts-v1/;
      #|/plugin/;
      #|&base { q = <&x &y &x>; x: x { }; y: y { }; };
    ),
  )
  let built = build_overlay(file)
  for child in built.root.children {
    if child.name != "__local_fixups__" {
      continue
    }
    for frag in child.children {
      for over in frag.children {
        for prop in over.properties {
          if prop.name == "q" {
            match prop.value.parts[0] {
              Cells(cells) => {
                inspect(cells.length(), content="3")
                inspect(cells[0], content="0")
                inspect(cells[1], content="4")
                inspect(cells[2], content="8")
              }
              _ => inspect("not cells", content="cells")
            }
          }
        }
      }
    }
  }
}

///|
/// A local reference under a nested node mirrors the nesting.
test "overlay: local fixups mirror the node nesting" {
  let file = parse_source(
    (
      #|/dts-v1/;
      #|/plugin/;
      #|&top { s { q = <&a>; }; a: a { }; };
    ),
  )
  let built = build_overlay(file)
  for child in built.root.children {
    if child.name != "__local_fixups__" {
      continue
    }
    for frag in child.children {
      for over in frag.children {
        if over.name != "__overlay__" {
          continue
        }
        let mut seen = false
        for inner in over.children {
          if inner.name == "s" {
            for prop in inner.properties {
              if prop.name == "q" {
                seen = true
              }
            }
          }
        }
        inspect(seen, content="true")
      }
    }
  }
}
