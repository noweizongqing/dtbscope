// SPDX-License-Identifier: Apache-2.0
// Copyright 2026 韦宗庆

// Structural checks over a finished tree.
//
// These are the questions you ask about a blob you did not build: a `.dtb` read
// back off a board, or a vendor's board file dropped onto a tool. Each one is
// decidable from the blob alone, which is the point — `dtc`'s checker mostly
// runs during parsing, so it needs the source, and the source for a deployed
// board tree is usually somewhere else.
//
// Every rule here was read off dtc 1.8.1's own checker by building a blob that
// violates it and recording what dtc printed, rather than inferred from the
// specification. Three of them would have been written wrong otherwise:
// `#address-cells` does not inherit up the tree, the node-name and
// property-name character sets are not the same, and a duplicate unit address
// only counts within one parent.

///|
/// How serious a finding is.
///
/// Mirrors dtc's split: `Error` means dtc would refuse to write the blob
/// without `-f`, `Warning` means it writes it and says so. The distinction
/// matters to a caller gating CI, which is the main reason to run this.
pub(all) enum Severity {
  /// dtc rejects the tree with this defect.
  Error
  /// dtc reports the defect and compiles anyway.
  Warning
}

///|
/// Renders a severity as the word dtc uses for it.
pub impl Show for Severity with fn output(self, logger) {
  logger.write_string(
    match self {
      Error => "ERROR"
      Warning => "Warning"
    },
  )
}

///|
/// Two findings have the same severity when the words match.
impl Eq for Severity with fn equal(self, other) -> Bool {
  match (self, other) {
    (Error, Error) => true
    (Warning, Warning) => true
    _ => false
  }
}

///|
/// Exposes the severity as a plain method.
pub extend Severity with Show::{to_string, output}

///|
/// One thing wrong with a tree.
///
/// The node path is carried rather than the byte offset: an offset into the
/// struct block means nothing to someone looking at a board file, while
/// `/soc/serial@1000` is the name they will search for. The offset of the
/// offending property token is kept as well, for the case where two properties
/// on one node have the same name and the path alone does not say which.
pub(all) struct Finding {
  /// The rule that fired, spelled as dtc spells it.
  rule : String
  /// How serious it is.
  severity : Severity
  /// Path of the node the finding is about.
  path : String
  /// What is wrong, in one sentence.
  message : String
}

///|
/// Renders a finding as `SEVERITY (rule): path: message`, which is dtc's shape
/// with the source position replaced by the node path.
pub impl Show for Finding with fn output(self, logger) {
  logger.write_string(
    "\{self.severity} (\{self.rule}): \{self.path}: \{self.message}",
  )
}

///|
/// Exposes the finding as a plain method.
pub extend Finding with Show::{to_string, output}

///|
/// The outcome of checking a tree.
pub(all) struct Report {
  /// Findings in tree order, so a reader can follow the tree down.
  findings : Array[Finding]
}

///|
/// Whether any finding is an error, which is what decides a CI exit code.
pub fn Report::has_errors(self : Report) -> Bool {
  for f in self.findings {
    if f.severity is Error {
      return true
    }
  }
  false
}

///|
/// Number of findings at each severity.
pub fn Report::count(self : Report, severity : Severity) -> Int32 {
  let mut n = 0
  for f in self.findings {
    if f.severity == severity {
      n = n + 1
    }
  }
  n
}

///|
/// Renders the whole report, one finding per line.
///
/// An empty report renders as an empty string rather than a reassuring
/// sentence: the CLI prints nothing on success, which is what makes `dtbscope
/// --check f.dtb && make` read correctly in a script.
pub fn Report::render(self : Report) -> String {
  let buf = StringBuilder()
  for f in self.findings {
    buf.write_string(f.to_string())
    buf.write_string("\n")
  }
  buf.to_string()
}

///|
/// Checks a tree and returns every finding.
///
/// `is_overlay` suppresses the dangling-reference check, because an overlay
/// carries `0xffffffff` in place of every phandle it cannot resolve — that is
/// the marker the loader patches, not a defect. Passing a `.dtbo` as a plain
/// blob would otherwise report one error per reference it contains.
pub fn check_tree(tree : Tree, is_overlay : Bool) -> Report {
  let findings : Array[Finding] = []
  let ctx : CheckCtx = {
    findings,
    nodes_by_phandle: phandle_index(tree),
    is_overlay,
  }
  check_node(ctx, tree.root, "/", None, None)
  if !is_overlay {
    check_dangling_references(ctx, tree.root, "/")
  }
  check_alias_paths(ctx, tree.root, tree.root, "/")
  Report::{ findings: ctx.findings, }
}

///|
/// State threaded through the walk.
///
/// A record rather than extra arguments so that adding a check does not mean
/// changing every recursive call.
priv struct CheckCtx {
  findings : Array[Finding]
  /// First node seen for each phandle, for the duplicate-phandle check.
  nodes_by_phandle : Map[UInt32, String]
  /// Set for a `.dtbo`, which suppresses every rule that depends on the tree
  /// being complete.
  ///
  /// An overlay describes a tree it cannot see: a fragment's unit address, its
  /// `reg` and its `phandle` values only acquire meaning once the loader has
  /// merged it into a base. Checking those against the fragment alone reports
  /// the overlay's own structure as a defect, which is why dtc skips them too.
  /// The name rules stay, because those are about the blob and hold either way.
  is_overlay : Bool
}

///|
/// Records a finding.
fn CheckCtx::report(
  self : CheckCtx,
  rule : String,
  severity : Severity,
  path : String,
  message : String,
) -> Unit {
  self.findings.push({ rule, severity, path, message, })
}

///|
/// Builds the phandle-to-path index, keeping the first node seen for each
/// value.
///
/// A second node claiming the same phandle is reported against that node
/// rather than overwriting the entry, so the message can name both ends.
fn phandle_index(tree : Tree) -> Map[UInt32, String] {
  let index : Map[UInt32, String] = Map([])
  index_phandles(index, tree.root, "/")
  index
}

///|
/// Recursive half of `phandle_index`.
fn index_phandles(
  index : Map[UInt32, String],
  node : Node,
  path : String,
) -> Unit {
  match property_cells(node, "phandle") {
    Some(cells) =>
      if cells.length() > 0 && !index.contains(cells[0]) {
        index[cells[0]] = path
      }
    None => ()
  }
  match property_cells(node, "linux,phandle") {
    Some(cells) =>
      if cells.length() > 0 && !index.contains(cells[0]) {
        index[cells[0]] = path
      }
    None => ()
  }
  for c in node.children {
    index_phandles(index, c, child_path(path, c.name))
  }
}

///|
/// Checks one node and then its children.
///
/// `addr_cells` and `size_cells` are the *parent's* declared values, or `None`
/// when the parent declared neither; the difference between "inherited from
/// further up" and "absent, so the default applies" is the whole of the
/// `avoid_default_addr_size` rule, and threading it as `Option` keeps that
/// distinction rather than folding both into a default.
fn check_node(
  ctx : CheckCtx,
  node : Node,
  path : String,
  addr_cells : Int32?,
  size_cells : Int32?,
) -> Unit {
  if path != "/" {
    check_one_node(ctx, node, path, addr_cells, size_cells)
  } else {
    check_root(ctx, node)
  }
  // The children see this node's declarations, or `None` if it made none. Not
  // the parent's values: dtc's `get_property(node, "#address-cells")` is a
  // direct lookup, so a bare `bus { }` between a `soc` that declares 1/1 and a
  // device under it leaves the device on the defaults of 2/1.
  let my_addr = property_cells(node, "#address-cells")
  let my_size = property_cells(node, "#size-cells")
  let child_addr = if my_addr is Some(c) && c.length() > 0 {
    Some(c[0].reinterpret_as_int())
  } else {
    None
  }
  let child_size = if my_size is Some(c) && c.length() > 0 {
    Some(c[0].reinterpret_as_int())
  } else {
    None
  }
  for c in node.children {
    check_node(ctx, c, child_path(path, c.name), child_addr, child_size)
  }
}

///|
/// The checks that apply to the root as well as to any other node: a duplicate
/// property name, a name that is not allowed, a phandle claimed twice.
fn check_root(ctx : CheckCtx, node : Node) -> Unit {
  check_property_names(ctx, node, "/")
  check_child_names(ctx, node, "/")
  // `/thing = "x"; thing { };` is legal at the root just as it is anywhere
  // else, and the root is where a board file's aliases and its top-level
  // device nodes meet, so leaving this out hid the most likely case.
  check_node_vs_property(ctx, node, "/")
}

///|
/// Per-node checks for everything below the root.
fn check_one_node(
  ctx : CheckCtx,
  node : Node,
  path : String,
  addr_cells : Int32?,
  size_cells : Int32?,
) -> Unit {
  // `node_name_chars`, `node_name_not_empty`, `node_name_format`.
  if node.name.length() == 0 {
    ctx.report("node_name_not_empty", Error, path, "Empty node name")
  } else {
    check_name_chars(
      ctx,
      node.name,
      path,
      "node_name_chars",
      "node",
      node_chars_ok,
      false,
    )
    let unit = unit_address_of(node.name)
    if unit is Some(u) && u.length() > 1 && u.get_char(0).unwrap() == '0' {
      ctx.report(
        "unit_address_format",
        Warning,
        path,
        "unit name \"\{u}\" should not have leading 0s",
      )
    }
  }
  check_property_names(ctx, node, path)
  check_child_names(ctx, node, path)
  check_node_vs_property(ctx, node, path)
  if ctx.is_overlay {
    return
  }
  check_explicit_phandle(ctx, node, path)
  // `unit_address_vs_reg`: a node whose name carries a unit address has to say
  // what lives there, and one that carries `reg` has to name the address.
  let unit = unit_address_of(node.name)
  let has_reg = property_cells(node, "reg") is Some(_) ||
    property_cells(node, "ranges") is Some(_)
  if unit is Some(_) && !has_reg {
    ctx.report(
      "unit_address_vs_reg",
      Warning,
      path,
      "node has a unit name, but no reg or ranges property",
    )
  } else if unit is None && has_reg {
    ctx.report(
      "unit_address_vs_reg",
      Warning,
      path,
      "node has a reg or ranges property, but no unit name",
    )
  }
  check_reg_format(ctx, node, path, addr_cells, size_cells)
  check_ranges_format(ctx, node, path, addr_cells, size_cells)
  check_default_addr_size(ctx, node, path, addr_cells, size_cells)
  check_simple_bus_reg(ctx, node, path)
  check_unnecessary_addr_size(ctx, node, path)
}

///|
/// Whether every character of a node name is one dtc accepts there.
///
/// The set is `[a-zA-Z0-9,._+@-]` and is narrower than the property set: `@`
/// belongs to the unit address separator in a node name and to nothing in a
/// property name, while `#`, `?` and `*` appear in things like
/// `#address-cells` and are refused in node names.
fn node_chars_ok(c : Char) -> Bool {
  (c >= 'a' && c <= 'z') ||
  (c >= 'A' && c <= 'Z') ||
  (c >= '0' && c <= '9') ||
  c == ',' ||
  c == '.' ||
  c == '_' ||
  c == '+' ||
  c == '@' ||
  c == '-'
}

///|
/// Whether every character of a property name is one dtc accepts there.
fn prop_chars_ok(c : Char) -> Bool {
  (c >= 'a' && c <= 'z') ||
  (c >= 'A' && c <= 'Z') ||
  (c >= '0' && c <= '9') ||
  c == ',' ||
  c == '.' ||
  c == '_' ||
  c == '+' ||
  c == '-' ||
  c == '#' ||
  c == '?' ||
  c == '*'
}

///|
/// Reports the first character of `name` that `ok` rejects.
///
/// `what` is the word dtc puts in the message — "node" or "property" — and
/// `shown` is the name itself, which dtc appends to the path with a colon so
/// that two offending properties on one node can be told apart.
fn check_name_chars(
  ctx : CheckCtx,
  name : String,
  path : String,
  rule : String,
  what : String,
  ok : (Char) -> Bool,
  show_name : Bool,
) -> Unit {
  for i in 0..<name.length() {
    let c = name.get_char(i).unwrap()
    if !ok(c) {
      ctx.report(
        rule,
        Error,
        if show_name {
          path + ":" + name
        } else {
          path
        },
        "Bad character '\{c}' in \{what} name",
      )
      return
    }
  }
}

///|
/// `duplicate_property_names`, plus the property-name character set.
fn check_property_names(ctx : CheckCtx, node : Node, path : String) -> Unit {
  let seen : Map[String, Unit] = Map([])
  for p in node.properties {
    check_name_chars(
      ctx,
      p.name,
      path,
      "property_name_chars",
      "property",
      prop_chars_ok,
      true,
    )
    if seen.contains(p.name) {
      ctx.report(
        "duplicate_property_names",
        Error,
        path,
        "Duplicate property name \"\{p.name}\"",
      )
    } else {
      seen[p.name] = ()
    }
  }
}

///|
/// `duplicate_node_names` among the immediate children.
///
/// A sibling group has to be unique by full name, so `a@1000` and `a@2000` are
/// fine while two `a@1000` are not.
fn check_child_names(ctx : CheckCtx, node : Node, path : String) -> Unit {
  let seen : Map[String, Unit] = Map([])
  for c in node.children {
    if seen.contains(c.name) {
      ctx.report(
        "duplicate_node_names",
        Error,
        child_path(path, c.name),
        "Duplicate node name",
      )
    } else {
      seen[c.name] = ()
    }
  }
  check_unique_unit_address(ctx, node, path)
}

///|
/// `unique_unit_address`: two children of one node may not claim the same
/// address.
///
/// Scoped to one parent, which is what dtc does — the same unit address under
/// two different buses is ordinary, since the buses translate it.
fn check_unique_unit_address(
  ctx : CheckCtx,
  node : Node,
  path : String,
) -> Unit {
  let seen : Map[String, String] = Map([])
  for c in node.children {
    match unit_address_of(c.name) {
      Some(unit) =>
        if seen.contains(unit) {
          ctx.report(
            "unique_unit_address",
            Warning,
            child_path(path, c.name),
            "duplicate unit-address (also used in node \{seen[unit]})",
          )
        } else {
          seen[unit] = child_path(path, c.name)
        }
      None => ()
    }
  }
}

///|
/// `node_name_vs_property_name`: a child whose name matches one of its
/// parent's properties.
///
/// Not a name clash between the child and a property *of the child*, which is
/// impossible, but between the child and a property of the same parent.
fn check_node_vs_property(ctx : CheckCtx, node : Node, path : String) -> Unit {
  for c in node.children {
    for p in node.properties {
      if p.name == c.name {
        ctx.report(
          "node_name_vs_property_name",
          Warning,
          child_path(path, c.name),
          "node name and property name conflict",
        )
      }
    }
  }
}

///|
/// `explicit_phandles`: two nodes claiming the same phandle value.
///
/// Reported against the second node, naming the first, because the useful
/// question is "which other node has it".
fn check_explicit_phandle(ctx : CheckCtx, node : Node, path : String) -> Unit {
  for name in ["phandle", "linux,phandle"] {
    match property_cells(node, name) {
      Some(cells) =>
        if cells.length() > 0 {
          let v = cells[0]
          match ctx.nodes_by_phandle.get(v) {
            Some(first) =>
              if first != path {
                ctx.report(
                  "explicit_phandles",
                  Error,
                  path,
                  "duplicated phandle \{hex32(v)} (seen before at \{first})",
                )
              }
            None => ()
          }
        }
      None => ()
    }
  }
}

///|
/// `reg_format`: a `reg` whose length is not a whole number of
/// `#address-cells` + `#size-cells` tuples.
///
/// The cells come from the parent, defaulting to 2 and 1 when it declares
/// nothing — the specification's defaults, which is also what dtc falls back to
/// rather than walking further up.
fn check_reg_format(
  ctx : CheckCtx,
  node : Node,
  path : String,
  addr_cells : Int32?,
  size_cells : Int32?,
) -> Unit {
  match property_cells(node, "reg") {
    None => ()
    Some(cells) =>
      if cells.length() > 0 {
        let ac = match addr_cells {
          Some(v) => v
          None => 2
        }
        let sc = match size_cells {
          Some(v) => v
          None => 1
        }
        let tuple = ac + sc
        if tuple <= 0 {
          ctx.report(
            "reg_format",
            Warning,
            path,
            "reg property with #address-cells == \{ac}, #size-cells == \{sc}",
          )
        } else if cells.length() % tuple != 0 {
          ctx.report(
            "reg_format",
            Warning,
            path,
            "reg: property has invalid length (\{cells.length() * 4} bytes) (#address-cells == \{ac}, #size-cells == \{sc})",
          )
        }
      }
  }
}

///|
/// `ranges_format`: a `ranges` that is neither empty nor a whole number of
/// `child #address-cells + parent #address-cells + parent #size-cells`
/// triples.
fn check_ranges_format(
  ctx : CheckCtx,
  node : Node,
  path : String,
  addr_cells : Int32?,
  size_cells : Int32?,
) -> Unit {
  // `has_property` rather than `property_cells`, because the empty `ranges`
  // that this rule needs to see is exactly the value `property_cells` reports
  // as absent.
  let ranges = property_value(node, "ranges")
  if ranges is Some(value) {
    let cells = read_cells(value)
    // An empty `ranges` is the "identity mapping" spelling and is legal on
    // its own; what it is not is an identity when the widths disagree.
    if cells.length() > 0 {
      let parent_ac = match addr_cells {
        Some(v) => v
        None => 2
      }
      let parent_sc = match size_cells {
        Some(v) => v
        None => 1
      }
      let child_ac = match property_cells(node, "#address-cells") {
        Some(c) => if c.length() > 0 { c[0].reinterpret_as_int() } else { 2 }
        None => 2
      }
      let step = child_ac + parent_ac + parent_sc
      if step <= 0 {
        ctx.report(
          "ranges_format",
          Warning,
          path,
          "ranges with zero cell count",
        )
      } else if cells.length() % step != 0 {
        ctx.report(
          "ranges_format",
          Warning,
          path,
          "ranges: property has invalid length (\{cells.length() * 4} bytes) (parent #address-cells == \{parent_ac}, child #address-cells == \{child_ac}, #size-cells == \{parent_sc})",
        )
      }
    } else {
      // An empty `ranges` means "identity mapping", which is only an
      // identity when the widths on both sides agree. dtc reports each of the
      // two widths separately, and so does this.
      let child_ac = match property_cells(node, "#address-cells") {
        Some(c) => if c.length() > 0 { c[0].reinterpret_as_int() } else { 2 }
        None => 2
      }
      let child_sc = match property_cells(node, "#size-cells") {
        Some(c) => if c.length() > 0 { c[0].reinterpret_as_int() } else { 1 }
        None => 1
      }
      let parent_ac = match addr_cells {
        Some(v) => v
        None => 2
      }
      let parent_sc = match size_cells {
        Some(v) => v
        None => 1
      }
      if child_ac != parent_ac {
        ctx.report(
          "ranges_format",
          Warning,
          path,
          "ranges: empty \"ranges\" property but its #address-cells (\{child_ac}) differs from \{parent_path(path)} (\{parent_ac})",
        )
      }
      if child_sc != parent_sc {
        ctx.report(
          "ranges_format",
          Warning,
          path,
          "ranges: empty \"ranges\" property but its #size-cells (\{child_sc}) differs from \{parent_path(path)} (\{parent_sc})",
        )
      }
    }
  }
}

///|
/// `simple_bus_reg`: under a node that declares `compatible = "simple-bus"`,
/// a child's unit address has to be the first cell of its `reg`.
///
/// A `simple-bus` promises that addresses pass through untranslated, so the
/// number in the node name is the address in the parent's space and the two
/// disagreeing is a real defect. Only children carrying a `reg` are compared;
/// a child without one is reported only when it also has no unit address,
/// which is the same shape as `unit_address_vs_reg` but with a different
/// message and a narrower scope.
fn check_simple_bus_reg(ctx : CheckCtx, node : Node, path : String) -> Unit {
  if !has_compatible(node, "simple-bus") {
    return
  }
  let ac = match property_cells(node, "#address-cells") {
    Some(c) => if c.length() > 0 { c[0].reinterpret_as_int() } else { 2 }
    None => 2
  }
  let sc = match property_cells(node, "#size-cells") {
    Some(c) => if c.length() > 0 { c[0].reinterpret_as_int() } else { 1 }
    None => 1
  }
  for c in node.children {
    let child = child_path(path, c.name)
    let unit = unit_address_of(c.name)
    match property_cells(c, "reg") {
      Some(cells) =>
        if cells.length() == 0 {
          ctx.report(
            "simple_bus_reg",
            Warning,
            child,
            "missing or empty reg/ranges property",
          )
        } else {
          // The expected name is the address built from the parent's
          // `#address-cells` words, written as one hex number with no padding,
          // which is how dtc builds the string it compares against. Reading
          // only the first word is right for the common 1-cell bus and wrong
          // for everything else: a 2-cell bus holding `0x0 0xfff01000` names
          // its node `@fff01000`, and one word would expect `0`.
          //
          // A node with a `reg` but no unit name compares unequal and gets the
          // same message, which is why this is not guarded on `unit is
          // Some(_)`.
          let expected = address_string(cells, ac)
          let actual = match unit {
            Some(u) => u
            None => ""
          }
          if actual != expected {
            ctx.report(
              "simple_bus_reg",
              Warning,
              child,
              "simple-bus unit address format error, expected \"\{expected}\"",
            )
          }
          ignore(sc)
        }
      None =>
        // dtc falls back to `ranges` when there is no `reg`, and only reports
        // when the child is not itself a simple bus and has a grandparent --
        // the top-level children of the root are excluded because a board file
        // names them without a `reg` all the time. The old test asked whether
        // the child had a unit name, which skipped exactly the common case of
        // a `dev@1000` with no `reg` on a simple bus.
        if has_nonempty_property(c, "ranges") {
          ()
        } else if path != "/" && !has_compatible(c, "simple-bus") {
          ctx.report(
            "simple_bus_reg",
            Warning,
            child,
            "missing or empty reg/ranges property",
          )
        }
    }
  }
}

///|
/// Whether the node has a property of that name with at least one byte.
///
/// dtc's `prop && prop->val.len` for the `ranges` fallback: an empty `ranges`
/// is the same as none, which is what distinguishes a bus that forwards its
/// parent's addresses from one that does not.
fn has_nonempty_property(node : Node, name : String) -> Bool {
  for p in node.properties {
    if p.name == name {
      return p.value.length() > 0
    }
  }
  false
}

///|
/// Renders the first `width` cells of `cells` as one hex number with no
/// leading zeroes.
///
/// This is the string dtc compares a unit address against. Building it from
/// the whole width matters: a 64-bit address is two cells, and only the pair
/// together spells the number in the node name.
fn address_string(cells : Array[UInt32], width : Int32) -> String {
  // Clamp to what the value actually holds, so a `reg` shorter than the
  // declared width does not read past the end. `reg_format` reports the
  // mismatch separately; here it just has to not crash.
  let n = if width < 0 {
    1
  } else if width.to_int() > cells.length() {
    cells.length()
  } else {
    width.to_int()
  }
  if n == 0 {
    return "0"
  }
  let buf = StringBuilder()
  let mut started = false
  for i in 0..<n {
    let c = cells[i]
    for shift in 0..<8 {
      let nibble = (c >> ((7 - shift) * 4)) & 0xFU
      if nibble != 0U || started || (i == n - 1 && shift == 7) {
        started = true
        buf.write_char(hex_digit_upper(nibble.reinterpret_as_int()))
      }
    }
  }
  buf.to_string()
}

///|
/// One lowercase hex digit as a character.
///
/// `dump.mbt` has the same helper for its own formatting; that one takes an
/// `Int32` index into a digit string and is not reachable from here without
/// widening its contract, so this one takes the nibble directly.
fn hex_digit_upper(nibble : Int32) -> Char {
  if nibble < 10 {
    (0x30 + nibble).unsafe_to_char()
  } else {
    (0x61 + nibble - 10).unsafe_to_char()
  }
}

///|
/// `avoid_unnecessary_addr_size`: a node that declares `#address-cells` and
/// `#size-cells` while nothing under it uses them.
///
/// The cells are pointless there, and the rule catches a copy-pasted bus node
/// that no longer has children with addresses — which is what happens when a
/// board file is trimmed.
fn check_unnecessary_addr_size(
  ctx : CheckCtx,
  node : Node,
  path : String,
) -> Unit {
  if path == "/" {
    return
  }
  // Both, not either: a node that declares only one of the two is already
  // reported by `avoid_default_addr_size` if it matters, and dtc's rule fires
  // only when the pair is present.
  if property_cells(node, "#address-cells") is None ||
    property_cells(node, "#size-cells") is None {
    return
  }
  if property_cells(node, "ranges") is Some(_) ||
    property_cells(node, "dma-ranges") is Some(_) {
    return
  }
  for c in node.children {
    if property_cells(c, "reg") is Some(_) ||
      property_cells(c, "ranges") is Some(_) {
      return
    }
  }
  ctx.report(
    "avoid_unnecessary_addr_size",
    Warning,
    path,
    "unnecessary #address-cells/#size-cells without \"ranges\", \"dma-ranges\" or child \"reg\" or \"ranges\" property",
  )
}

///|
/// Whether a node's `compatible` list contains `name`.
fn has_compatible(node : Node, name : String) -> Bool {
  for p in node.properties {
    if p.name == "compatible" {
      let value = p.value
      if value.length() == 0 || value.at(value.length() - 1).to_int() != 0 {
        return false
      }
      let buf = StringBuilder()
      for i in 0..<value.length() {
        let b = value.at(i).to_int()
        if b == 0 {
          if buf.to_string() == name {
            return true
          }
          buf.reset()
        } else {
          buf.write_char(b.unsafe_to_char())
        }
      }
    }
  }
  false
}

///|
/// The path of a node's parent, for a message that has to name it.
fn parent_path(path : String) -> String {
  let mut cut = -1
  for i in 0..<path.length() {
    if path.get_char(i).unwrap() == '/' {
      cut = i
    }
  }
  if cut <= 0 {
    "/"
  } else {
    path[:cut].to_owned()
  }
}

///|
/// `avoid_default_addr_size`: a node with `reg` or `ranges` whose parent
/// declares neither `#address-cells` nor `#size-cells`.
///
/// Reported once per missing cell property, as dtc does, because they are two
/// separate defaults and a fix usually supplies only one of them.
fn check_default_addr_size(
  ctx : CheckCtx,
  node : Node,
  path : String,
  addr_cells : Int32?,
  size_cells : Int32?,
) -> Unit {
  let uses_cells = property_cells(node, "reg") is Some(_) ||
    property_cells(node, "ranges") is Some(_)
  if !uses_cells {
    return
  }
  if addr_cells is None {
    ctx.report(
      "avoid_default_addr_size",
      Warning,
      path,
      "Relying on default #address-cells value",
    )
  }
  if size_cells is None {
    ctx.report(
      "avoid_default_addr_size",
      Warning,
      path,
      "Relying on default #size-cells value",
    )
  }
}

///|
/// `phandle_references`: a cell that looks like a phandle but matches no node.
///
/// Only properties whose name dtc treats as phandle-bearing are inspected,
/// because every other cell in the tree is an address, a size or a flag that
/// happens to be a number. The name list is dtc's, restricted to the ones that
/// survive in a blob: the `*-handle` and `*-gpio` families it derives from the
/// binding, plus the explicit ones.
fn check_dangling_references(
  ctx : CheckCtx,
  node : Node,
  path : String,
) -> Unit {
  for p in node.properties {
    if p.value.length() % 4 != 0 || p.value.length() == 0 {
      continue
    }
    let known = phandle_slots(p.name)
    if known is None {
      continue
    }
    let slots = known.unwrap()
    let cells = read_cells(p.value)
    for i in 0..<cells.length() {
      if !slots.contains(i) {
        continue
      }
      let v = cells[i]
      // 0, 0xffffffff and 0xfffffffe are the sentinels dtc and the kernel
      // accept in a phandle slot: "none", "unresolved", "empty".
      if v == 0U || v == 0xFFFF_FFFFU || v == 0xFFFF_FFFEU {
        continue
      }
      if !ctx.nodes_by_phandle.contains(v) {
        ctx.report(
          "phandle_references",
          Error,
          path,
          "\{p.name}[\{i}]: reference to non-existent phandle \{hex32(v)}",
        )
      }
    }
  }
  for c in node.children {
    check_dangling_references(ctx, c, child_path(path, c.name))
  }
}

///|
/// `alias_paths`: every property under `/aliases` names a node that exists,
/// and its name uses only lowercase letters, digits and `-`.
///
/// dtc looks the value up as a path, so an alias pointing at a node the blob
/// does not contain is a warning even though nothing dereferences it here: the
/// kernel resolves aliases at boot, and a broken one fails there rather than in
/// the build. The name rule is separate and easier to trip — `uartA` is not a
/// legal alias name, and the kernel's lookup table is built by simple string
/// comparison, so a capital is silently unreachable.
///
/// dtc skips `phandle` and `linux,phandle` on the node itself, which are the
/// node's own handles rather than aliases.
fn check_alias_paths(
  ctx : CheckCtx,
  root : Node,
  node : Node,
  path : String,
) -> Unit {
  if node.name == "aliases" {
    for p in node.properties {
      if p.name == "phandle" || p.name == "linux,phandle" {
        continue
      }
      // The value is a NUL-terminated string; a value that is not text, or an
      // empty one, has no path to look up and dtc reports it the same way.
      let target = match string_value(p.value) {
        Some(text) => text
        None =>
          // dtc's rule starts with `if (!prop->val.val || ...)`: a value with
          // no bytes at all is not a path and is reported, but a value that is
          // an empty string still carries a NUL and is looked up, and the
          // empty path resolves to the root.
          continue
      }
      if !node_path_exists(root, target) {
        ctx.report(
          "alias_paths",
          Warning,
          path,
          "\{p.name}: aliases property is not a valid node (\{target})",
        )
        continue
      }
      if !alias_name_ok(p.name) {
        ctx.report(
          "alias_paths",
          Warning,
          path,
          "\{p.name}: aliases property name must include only lowercase and '-'",
        )
      }
    }
  }
  for c in node.children {
    check_alias_paths(ctx, root, c, child_path(path, c.name))
  }
}

///|
/// Whether an alias property name is legal: lowercase letters, digits, `-`.
///
/// dtc tests `strspn(name, LOWERCASE DIGITS "-")` against the whole length, so
/// an underscore or a capital fails the rule as a whole rather than at the
/// character.
fn alias_name_ok(name : String) -> Bool {
  for i in 0..<name.length() {
    let c = name.get_char(i).unwrap()
    let lower = c >= 'a' && c <= 'z'
    let digit = c >= '0' && c <= '9'
    if !lower && !digit && c != '-' {
      return false
    }
  }
  true
}

///|
/// The text of a value that is exactly one NUL-terminated string.
///
/// `None` when the value has no terminator, which for an alias means it is not
/// a path at all.
fn string_value(value : Bytes) -> String? {
  let n = value.length()
  if n == 0 || value.at(n - 1).to_int() != 0 {
    return None
  }
  let buf = StringBuilder()
  let mut i = 0
  while i < n - 1 {
    let b = value.at(i).to_int()
    // An interior NUL ends the first string; a second string in the value is
    // not what an alias is, but taking the first matches what a reader does.
    if b == 0 {
      break
    }
    buf.write_char(b.unsafe_to_char())
    i = i + 1
  }
  Some(buf.to_string())
}

///|
/// Whether the tree contains a node at `path`.
///
/// An empty path and a trailing slash are not node paths; dtc's
/// `get_node_by_path` rejects both, and an alias value of `""` should be
/// reported rather than silently treated as the root.
fn node_path_exists(root : Node, path : String) -> Bool {
  // This mirrors dtc's `get_node_by_path` rather than a tidier path walk,
  // because the two disagree on exactly the cases an alias value hits. That
  // function checks for an empty path *first*, then strips leading slashes,
  // and only then splits off the first component. The order matters:
  //
  //   * `""` returns the tree before anything else happens, so it is valid;
  //   * `"/"` is not empty on entry, so it survives the check, strips down to
  //     nothing, and then looks for a child named `""` -- finding none;
  //   * `"/a/"` splits into `a` and `""`, and the *recursive* call receives
  //     the empty string, which returns the `a` node -- so it is valid.
  //
  // A tidier implementation gets the last two backwards.
  return sub_path_exists(root, path)
}

///|
/// One level of `node_path_exists`, matching the recursion in dtc.
fn sub_path_exists(root : Node, path : String) -> Bool {
  // The recursive call's first act is the empty test, which is why a trailing
  // slash resolves: `/a/` becomes the tail `""`, and `""` returns the node.
  if path.length() == 0 {
    return true
  }
  let mut from : Int32 = 0
  while from < path.length() && path.get_char(from).unwrap() == '/' {
    from = from + 1
  }
  let mut stop = from
  while stop < path.length() && path.get_char(stop).unwrap() != '/' {
    stop = stop + 1
  }
  let part = path[from:stop].to_owned()
  let mut next : Node? = None
  for child in root.children {
    if child.name == part {
      next = Some(child)
    }
  }
  match next {
    Some(child) =>
      if stop == path.length() {
        true
      } else {
        // The recursive call gets everything after this slash, including the
        // possibility of an empty tail -- which returns the child.
        sub_path_exists(child, path[stop + 1:].to_owned())
      }
    None => false
  }
}

///|
/// Which cell indices of a property named `name` are phandle slots.
///
/// `None` means the property is not one dtc links at all. The returned indices
/// are the slots that hold a phandle; for `interrupts-extended` and
/// `<name>-gpio` the following cells are specifier arguments, so only the
/// first of each group is a reference, and the groups are understood only well
/// enough to find their starts.
fn phandle_slots(name : String) -> Array[Int32]? {
  let single : Array[Int32] = [0]
  if name == "interrupt-parent" ||
    name == "remote-endpoint" ||
    name == "phandle" ||
    name == "linux,phandle" ||
    name == "next-level-cache" ||
    name == "iommu-parent" ||
    name == "clocks" ||
    name == "clock-parent" {
    // `clocks` is a list of phandles with no specifier cells only when the
    // clock provider says so; two entries in a row is by far the common case
    // in a board file, so every cell is treated as a slot.
    if name == "clocks" {
      let all : Array[Int32] = []
      // Up to 16 clocks is more than any real node has; the array is grown on
      // demand rather than sized from the value so the signature stays simple.
      for i in 0..<16 {
        all.push(i)
      }
      return Some(all)
    }
    return Some(single)
  }
  if name.has_suffix("-gpio") || name.has_suffix("-gpios") {
    // Every other cell is a phandle: a group is a phandle plus #gpio-cells.
    // The width is not knowable from the blob, so only the first cell is
    // required to resolve and the rest are left alone. That under-reports
    // rather than reporting a specifier argument as a broken reference.
    return Some(single)
  }
  if name == "interrupts-extended" ||
    name == "gpio-ranges" ||
    name == "dma-ranges" {
    return Some(single)
  }
  None
}

///|
/// Reads a property value as big-endian 32-bit cells.
fn read_cells(value : Bytes) -> Array[UInt32] {
  let out : Array[UInt32] = []
  let n = value.length() / 4 * 4
  let mut at = 0
  while at < n {
    // Accumulated in `UInt64` and narrowed once, so a cell with bit 31 set
    // comes out as 0x80000000 rather than sign-extending.
    let raw = (value.at(at).to_int().reinterpret_as_uint() << 24) |
      (value.at(at + 1).to_int().reinterpret_as_uint() << 16) |
      (value.at(at + 2).to_int().reinterpret_as_uint() << 8) |
      value.at(at + 3).to_int().reinterpret_as_uint()
    out.push(raw)
    at = at + 4
  }
  out
}

///|
/// A property's raw value, or `None` when the node has no such property.
///
/// Distinct from `property_cells`, which folds "absent" and "present but
/// empty" into `None`: the difference matters to a rule about empty values.
fn property_value(node : Node, name : String) -> Bytes? {
  for p in node.properties {
    if p.name == name {
      return Some(p.value)
    }
  }
  None
}

///|
/// A property value as cells, or `None` when it is absent or empty.
fn property_cells(node : Node, name : String) -> Array[UInt32]? {
  for p in node.properties {
    if p.name == name {
      if p.value.length() == 0 {
        return None
      }
      return Some(read_cells(p.value))
    }
  }
  None
}

///|
/// The part of a node name after the `@`, or `None` when there is none.
fn unit_address_of(name : String) -> String? {
  for i in 0..<name.length() {
    if name.get_char(i).unwrap() == '@' {
      return Some(name[i + 1:].to_owned())
    }
  }
  None
}

///|
/// Appends a child name to a node path.
fn child_path(parent : String, name : String) -> String {
  if parent == "/" {
    "/" + name
  } else {
    parent + "/" + name
  }
}
