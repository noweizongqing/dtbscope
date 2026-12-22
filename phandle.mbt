// SPDX-License-Identifier: Apache-2.0
// Copyright 2026 韦宗庆

// Reference resolution and phandle assignment.
//
// A source file names nodes two ways: a label (`intc: interrupt-controller {`)
// and a path (`&{/soc/bus}`). Both are turned into a 32-bit number that a
// property can hold, and that number is what the binary form stores.
//
// dtc assigns phandles in the order it walks the tree, numbered from 1. Two
// separate cases have to be handled: a node dtc gives a phandle because
// something refers to it, and a node that already carries an explicit
// `phandle = <N>` property, whose value must be kept rather than reassigned.
// Getting this wrong produces a blob where the references point at the wrong
// node, which still parses and still boots on the wrong hardware.

///|
/// Every way resolution can fail.
///
/// These are separate from `ParseError` because a source file can be perfectly
/// well-formed and still refer to a node that does not exist. That is a
/// linking problem, not a syntax one, and dtc reports it the same way.
pub(all) suberror ResolveError {
  /// A label was referenced but never bound.
  UnknownLabel(label~ : String)
  /// A path reference names a node that is not in the tree.
  UnknownPath(path~ : String)
  /// Two nodes claimed the same label.
  DuplicateLabel(label~ : String, first~ : String, second~ : String)
  /// Two nodes claimed the same explicit phandle number.
  DuplicatePhandle(value~ : UInt32, first~ : String, second~ : String)
  /// A phandle value of 0 or of the two reserved values is not legal.
  BadPhandle(value~ : UInt32, node~ : String)
}

///|
/// Renders a resolution error.
pub impl Show for ResolveError with fn output(self, logger) {
  let text = match self {
    UnknownLabel(label~) => "reference to unknown label '\{label}'"
    UnknownPath(path~) => "reference to unknown path '\{path}'"
    DuplicateLabel(label~, first~, second~) =>
      "label '\{label}' used on both \{first} and \{second}"
    DuplicatePhandle(value~, first~, second~) =>
      "phandle \{value} used on both \{first} and \{second}"
    BadPhandle(value~, node~) => "bad phandle value \{value} on \{node}"
  }
  logger.write_string(text)
}

///|
/// Exposes the resolution error message as a plain method.
pub extend ResolveError with Show::{to_string, output}

///|
/// Where every label points, and where every explicit phandle already is.
///
/// Built in one pass over the tree before any reference is rewritten, so that
/// a forward reference — a node referred to by a node that appears before it —
/// works the same as a backward one. dtc allows both; a streaming resolver
/// would not.
pub(all) struct LabelTable {
  /// Label name to the path of the node it names.
  labels : Map[String, String]
  /// Path to the number an explicit `phandle` property already gave it.
  explicit : Map[String, UInt32]
  /// Every node path in the tree, so a path reference can be checked against
  /// the nodes that exist rather than looked up on demand. dtc resolves a
  /// `&{...}` reference with `get_node_by_ref`, which reports a path naming no
  /// node as an error; without the set a `PathRef` to a typo'd path silently
  /// became a phandle.
  paths : Map[String, Bool]
  /// Whether a reference that resolves to nothing is left in place instead of
  /// raising.
  ///
  /// Building an overlay needs this: a plugin refers to labels the base tree
  /// supplies, and at this point those are exactly the references that resolve
  /// to nothing. dtc behaves the same way — `fixup_phandle_references` records
  /// an unresolved entry instead of failing when the source is a plugin. The
  /// references that survive are what `collect_plugin_fixups` turns into
  /// placeholders.
  lenient : Bool
  /// Where the tree referred to a node it also contains, in the order the
  /// references appear, as `(node path, property, byte offset)`.
  ///
  /// Only a lenient resolution fills this in, because it is only meaningful for
  /// a plugin: a reference the plugin resolves against itself still has to be
  /// relocated once the loader places the overlay's nodes, and the offsets that
  /// says where are exactly these. dtc's `generate_local_fixups_tree` walks the
  /// same markers for the same reason.
  locals : Array[(String, String, Int32)]
}

///|
/// The root node's path, which is how a label table keys nodes.
const ROOT_PATH : String = "/"

///|
/// Walks the tree recording labels and explicit phandles.
///
/// A label is bound to the path of the node that carries it. Two nodes with
/// the same label is an error rather than a last-one-wins, because the
/// references in the file then have no single meaning.
fn collect_labels(
  node : SourceNode,
  path : String,
  table : LabelTable,
) -> Unit raise ResolveError {
  // A removed node is not part of the tree, so a path that only reaches
  // through one names nothing.
  if node.is_delete {
    return
  }
  table.paths.set(path, true)
  for label in node.labels {
    match table.labels.get(label) {
      Some(existing) =>
        if existing != path {
          raise DuplicateLabel(label~, first=existing, second=path)
        }
      None => table.labels.set(label, path)
    }
  }
  match explicit_phandle(node) {
    Some(value) => {
      if value == 0U || value == 0xFFFF_FFFFU {
        raise BadPhandle(value~, node=path)
      }
      match table.explicit.get(path) {
        Some(_) => ()
        None => table.explicit.set(path, value)
      }
    }
    None => ()
  }
  for child in node.children {
    // A deleted node keeps its place in the list so that a later declaration
    // merges into that slot, but it is not part of the tree any more: dtc's
    // `get_node_by_label` skips a node with `deleted` set, so a label that only
    // the removed declaration carried does not resolve.
    if child.is_delete {
      continue
    }
    collect_labels(child, join_path(path, child.name), table)
  }
}

///|
/// Reads an explicit `phandle = <N>` from a node, if it has one.
///
/// Only a single-cell value counts: a multi-part phandle would not be a number
/// and dtc rejects it, and silently taking the first cell would hide that.
fn explicit_phandle(node : SourceNode) -> UInt32? {
  for prop in node.properties {
    if prop.name == "phandle" || prop.name == "linux,phandle" {
      if prop.value.parts.length() == 1 {
        match prop.value.parts[0] {
          Cells(cells) =>
            if cells.length() == 1 && cells[0] <= 0xFFFF_FFFFUL {
              return Some(cells[0].to_int().reinterpret_as_uint())
            }
          _ => ()
        }
      }
    }
  }
  None
}

///|
/// Appends a child name to a path, matching how a node path is spelled.
fn join_path(parent : String, name : String) -> String {
  if parent == "/" {
    "/" + name
  } else {
    parent + "/" + name
  }
}

///|
/// Resolves a `&{...}` reference the way dtc's `get_node_by_ref` does, and
/// returns the path of the node it names, or None when it names none.
///
/// Two spellings arrive here. `&{/a/b}` is an absolute path. `&{label/a/b}`
/// names a label and then walks a path under the node that label is bound to,
/// which is how a patch block reaches a node it declared itself: at the point
/// the reference is written there is no absolute path to it. dtc uses one
/// function for both (`get_node_by_ref`), and the two halves behave slightly
/// differently from the obvious implementation:
///
///   * `/` on its own returns the root, but `""` also does, and
///   * a trailing slash is harmless because `get_node_by_path` recurses into
///     the empty tail, which returns the node it was called on.
///
/// Leaving the relative form unresolved produced a `PathRef` whose key matched
/// no assigned path, so the reference either failed with a confusing "unknown
/// path" or — when the label alone happened to be a node — silently pointed at
/// the wrong one.
fn resolve_reference_path(table : LabelTable, inner : String) -> String? {
  if inner == "/" {
    return Some(ROOT_PATH)
  }
  // A leading slash means the whole thing is a path. Anything else is a label,
  // optionally followed by a path relative to the node it names.
  let (base, rest) = if inner.has_prefix("/") {
    (ROOT_PATH, inner)
  } else {
    let mut cut = inner.length()
    for i in 0..<inner.length() {
      if inner.get_char(i).unwrap() == '/' {
        cut = i
        break
      }
    }
    let label = inner[:cut].to_owned()
    let tail = if cut < inner.length() { inner[cut:].to_owned() } else { "" }
    match table.labels.get(label) {
      Some(path) => (path, tail)
      None => return None
    }
  }
  // `get_node_by_path` returns its own node for an empty path, so an empty
  // tail means the label's node itself.
  if rest == "" {
    return Some(base)
  }
  let joined = normalize_join(base, rest)
  if table.paths.get(joined) is Some(_) {
    Some(joined)
  } else {
    None
  }
}

///|
/// Joins a base path and a possibly multi-segment tail, dropping the repeated
/// and trailing slashes `get_node_by_path` skips over.
fn normalize_join(base : String, rest : String) -> String {
  let pieces : Array[String] = []
  let mut start = 0
  for i in 0..<rest.length() {
    if rest.get_char(i).unwrap() == '/' {
      if i > start {
        pieces.push(rest[start:i].to_owned())
      }
      start = i + 1
    }
  }
  if rest.length() > start {
    pieces.push(rest[start:].to_owned())
  }
  let mut out = base
  for piece in pieces {
    out = if out == "/" { "/" + piece } else { out + "/" + piece }
  }
  out
}

///|
/// Assigns numbers to every node that needs one, and rewrites references into
/// cells.
///
/// The numbering follows the order in which the source first refers to each
/// node, not the order the nodes appear in the tree. That distinction is not
/// cosmetic: dtc numbers references as it resolves them, so a board that
/// refers to its clock before it refers to its interrupt controller gets 1 for
/// the clock even when the controller appears first in the file. A tree walk
/// produces a different assignment, every reference then points at the wrong
/// node, and the blob is still structurally valid — which is why the byte
/// comparison against dtc is the only test that catches it.
///
/// References under `/aliases` do not count. They become path strings rather
/// than phandles, so a node reached only through an alias gets no number.
pub fn resolve_references(file : SourceFile) -> SourceFile raise ResolveError {
  resolve_with(file, false, false)
}

///|
/// Exports the labels the tree carries, the way `dtc -@` does.
///
/// Without this a compiled base tree has no `/__symbols__` node, so nothing can
/// name its nodes by label: an overlay written against it has no `&uart0` to
/// refer to. dtc puts this behind a flag rather than doing it always because
/// the extra node changes the bytes, and every comparison against a blob built
/// without the flag would then fail.
///
/// Under `-@` dtc hands out phandles in two passes: first the nodes some
/// property refers to, in the order those references appear, then every node
/// merely carrying a label, in tree order. The second pass is what frees a
/// labelled node from having to be referenced before an overlay can point at
/// it.
pub fn export_symbols(file : SourceFile) -> SourceFile raise ResolveError {
  resolve_with(file, true, false)
}

///|
/// Resolution for a plugin source, where a reference the tree cannot resolve is
/// left in place rather than failing.
///
/// A plugin names nodes the base tree owns, and those references are exactly
/// the ones that resolve to nothing here. They stay as `Ref` and `PathRef` so
/// that `build_overlay` can turn each into a placeholder and a `__fixups__`
/// entry. dtc draws the same line in `fixup_phandle_references`: a plugin gets
/// an unresolved entry where a normal source gets an error.
pub fn resolve_plugin(file : SourceFile) -> SourceFile raise ResolveError {
  resolve_with(file, false, true)
}

///|
/// Whether any node has been given this phandle already.
///
/// The set is small — a board has tens of phandles — so a linear scan over the
/// map is cheaper than keeping a second boolean set in step with it.
fn any_assigned(assigned : Map[String, UInt32], value : UInt32) -> Bool {
  for (_, v) in assigned {
    if v == value {
      return true
    }
  }
  false
}

///|
/// Resolution, with or without the `/__symbols__` export.
///
/// One function rather than two passes over the result, because the numbering
/// depends on the references and the rewrite destroys them: after
/// `resolve_references` every `&label` is a cell and every referenced node
/// carries a `phandle`, so a second pass starting from that tree cannot recount
/// the references and renumbers from the wrong baseline.
fn resolve_with(
  file : SourceFile,
  symbols : Bool,
  lenient : Bool,
) -> SourceFile raise ResolveError {
  let table : LabelTable = {
    labels: Map([]),
    explicit: Map([]),
    paths: Map([]),
    lenient,
    locals: [],
  }
  collect_labels(file.root, ROOT_PATH, table)
  let order : Array[String] = []
  let assigned : Map[String, UInt32] = Map([])
  for (path, value) in table.explicit {
    assigned.set(path, value)
  }
  collect_reference_order(file.root, table, order)
  if symbols {
    // The labelled nodes nothing referred to, in tree order.
    collect_labelled_paths(file.root, ROOT_PATH, order)
  }
  // An explicit `phandle` keeps its value, and an assigned one takes the lowest
  // number no node holds yet.
  //
  // dtc's `get_node_phandle` keeps a counter and, before using it, advances
  // past every number already in the tree: `while
  // (get_node_by_phandle(root, phandle)) phandle++`. So the sequence is 1, 2, 3
  // with holes filled — a node holding 100 does not push the others to 101.
  // Starting the counter at 1 without that test handed a second node the
  // number an explicit one had claimed, and the blob held two nodes with the
  // same phandle, so a reference to it resolved to whichever came last.
  let mut next = 1U
  for path in order {
    match assigned.get(path) {
      Some(_) => ()
      None => {
        while any_assigned(assigned, next) {
          next = next + 1U
        }
        assigned.set(path, next)
        next = next + 1U
      }
    }
  }
  // Rewriting is where a reference stops existing: a `PathRef` becomes a cell
  // and there is no marker left to say it was ever a reference. The offsets
  // `__local_fixups__` needs are therefore collected here, on the way past.
  let locals : Array[(String, String, Int32)] = []
  if lenient {
    collect_local_offsets(file.root, ROOT_PATH, table, locals)
  }
  let rewritten = rewrite_node(file.root, ROOT_PATH, table, assigned)
  // `/omit-if-no-ref/` is applied last: a node marked with it is dropped when
  // nothing referred to it, and "referred to" is only known once every
  // reference has been resolved. The order matters: dropping first would
  // remove nodes whose references had not been counted yet.
  let referenced : Map[String, Bool] = Map([])
  collect_referenced_paths(file.root, table, referenced)
  let root = drop_unreferenced(rewritten, referenced, ROOT_PATH)
  if !symbols {
    return { ..file, root, locals, }
  }
  // No label anywhere means no `/__symbols__` at all: `generate_label_tree`
  // returns early through `any_label_tree`, so `dtc -@` on a source without
  // labels emits nothing. Writing an empty node instead changed the bytes of
  // every blob built with the flag.
  if table.labels.is_empty() {
    return { ..file, root, locals, }
  }
  let children : Array[SourceNode] = []
  for child in root.children {
    children.push(child)
  }
  children.push(symbols_node(table, assigned))
  { ..file, root: { ..root, children, }, locals, }
}

///|
/// Records where a plugin refers to a node it also declared.
///
/// The walk mirrors `rewrite_node` so that the offsets agree with the bytes
/// that rewrite produces; anything the rewrite turns into a cell has a marker
/// in dtc and an offset here. A reference that resolved to nothing is skipped:
/// it becomes a placeholder in `__fixups__` and is the base tree's business,
/// not a local relocation.
fn collect_local_offsets(
  node : SourceNode,
  path : String,
  table : LabelTable,
  out : Array[(String, String, Int32)],
) -> Unit {
  if node.is_delete {
    return
  }
  let in_aliases = node.name == "aliases"
  for prop in node.properties {
    if prop.is_delete || in_aliases {
      continue
    }
    collect_local_parts(prop.value.parts, path, prop.name, table, out, 0)
  }
  for child in node.children {
    if child.is_delete {
      continue
    }
    collect_local_offsets(child, join_path(path, child.name), table, out)
  }
}

///|
/// Walks one value tracking the byte offset, recording the ones a plugin
/// resolved itself.
fn collect_local_parts(
  parts : Array[ValuePart],
  path : String,
  property : String,
  table : LabelTable,
  out : Array[(String, String, Int32)],
  offset : Int32,
) -> Unit {
  let mut at = offset
  for part in parts {
    match part {
      Ref(_) | PathRef(_) | PathString(_) => {
        // Resolved by the plugin or not, the cell occupies four bytes either
        // way; only a resolved one needs relocating.
        if part_resolves_locally(part, table) {
          out.push((path, property, at))
        }
        at = at + 4
      }
      Cells(cells) => at = at + cells.length() * 4
      Refs(inner) => {
        collect_local_parts(inner, path, property, table, out, at)
        at = at + parts_length(inner)
      }
      other => at = at + value_part_length(other)
    }
  }
}

///|
/// Whether a reference names a node the plugin's own tree contains.
fn part_resolves_locally(part : ValuePart, table : LabelTable) -> Bool {
  match part {
    Ref(label) => table.labels.get(label) is Some(_)
    PathRef(inner) => resolve_reference_path(table, inner) is Some(_)
    PathString(label) =>
      if label.has_prefix("&{") {
        resolve_reference_path(table, label[2:label.length() - 1].to_owned())
        is Some(_)
      } else {
        table.labels.get(label[1:].to_owned()) is Some(_)
      }
    _ => false
  }
}

///|
/// Byte length of a list of value parts.
fn parts_length(parts : Array[ValuePart]) -> Int32 {
  let mut total = 0
  for part in parts {
    total = total + value_part_length(part)
  }
  total
}

///|
/// Appends every labelled node's path to `order` in tree order.
///
/// The walk skips removed nodes and stops descending nowhere: a label on a
/// child of a removed node does not resolve, which `collect_labels` already
/// enforces by not recording it.
fn collect_labelled_paths(
  node : SourceNode,
  path : String,
  order : Array[String],
) -> Unit {
  if node.is_delete {
    return
  }
  if node.labels.length() > 0 {
    push_unique(order, path)
  }
  for child in node.children {
    if child.is_delete {
      continue
    }
    collect_labelled_paths(child, join_path(path, child.name), order)
  }
}

///|
/// Builds the `/__symbols__` node: one string property per label, naming the
/// path of the node that carries it.
///
/// The order is the label table's insertion order, which is the order the
/// labels appear in the source. dtc writes them in that order too, and a
/// different order is a different blob.
fn symbols_node(
  table : LabelTable,
  assigned : Map[String, UInt32],
) -> SourceNode {
  let properties : Array[SourceProperty] = []
  for label, path in table.labels {
    if assigned.get(path) is None {
      continue
    }
    properties.push({
      name: label,
      value: Value::{ parts: [Text(path)], },
      span: Span::{ line: 0, column: 0, },
      is_delete: false,
    })
  }
  {
    name: "__symbols__",
    labels: [],
    properties,
    children: [],
    deletes: [],
    is_delete: false,
    omit_if_no_ref: false,
  }
}

///|
/// Records the path of every node some property refers to.
fn collect_referenced_paths(
  node : SourceNode,
  table : LabelTable,
  acc : Map[String, Bool],
) -> Unit raise ResolveError {
  // An alias value is a path string rather than a reference in the finished
  // blob, but it still names the node, and dtc counts it: a node that only an
  // alias names is not omitted.
  let in_aliases = node.name == "aliases"
  for prop in node.properties {
    // A removed property is not written, so whatever it named is not kept
    // alive against `/omit-if-no-ref/` and a label only it mentioned need not
    // resolve.
    if prop.is_delete {
      continue
    }
    collect_parts(prop.value.parts, table, acc, in_aliases)
  }
  for child in node.children {
    if child.is_delete {
      continue
    }
    collect_referenced_paths(child, table, acc)
  }
}

///|
/// Records the targets of the references in one value.
fn collect_parts(
  parts : Array[ValuePart],
  table : LabelTable,
  acc : Map[String, Bool],
  aliases : Bool,
) -> Unit raise ResolveError {
  ignore(aliases)
  for part in parts {
    match part {
      Ref(label) =>
        match table.labels.get(label) {
          Some(path) => acc.set(path, true)
          None => if !table.lenient { raise UnknownLabel(label~) }
        }
      PathRef(inner) =>
        match resolve_reference_path(table, inner) {
          Some(path) => acc.set(path, true)
          None => if !table.lenient { raise UnknownPath(path=inner) }
        }
      // A bare reference keeps its target alive against `/omit-if-no-ref/`
      // even though it produces a path string rather than a phandle. dtc's
      // `fixup_path_references` calls `reference_node` on the target for
      // exactly this reason.
      PathString(label) =>
        if label.has_prefix("&{") {
          let inner = label[2:label.length() - 1].to_owned()
          match resolve_reference_path(table, inner) {
            Some(path) => acc.set(path, true)
            None => if !table.lenient { raise UnknownPath(path=inner) }
          }
        } else {
          let name = label[1:].to_owned()
          match table.labels.get(name) {
            Some(path) => acc.set(path, true)
            None => if !table.lenient { raise UnknownLabel(label=name) }
          }
        }
      Refs(inner) => collect_parts(inner, table, acc, aliases)
      _ => ()
    }
  }
}

///|
/// Drops the nodes marked `/omit-if-no-ref/` that nothing refers to.
fn drop_unreferenced(
  node : SourceNode,
  referenced : Map[String, Bool],
  path : String,
) -> SourceNode {
  let kept : Array[SourceNode] = []
  for child in node.children {
    let child_path = join_path(path, child.name)
    // The root is never omitted: it has no body to carry the marker, and dtc
    // would have nothing to emit.
    if child.omit_if_no_ref && referenced.get(child_path) is None {
      continue
    }
    kept.push(drop_unreferenced(child, referenced, child_path))
  }
  { ..node, children: kept, }
}

///|
/// Records the path of every reference target in first-use order.
fn collect_reference_order(
  node : SourceNode,
  table : LabelTable,
  order : Array[String],
) -> Unit raise ResolveError {
  // A node removed by `/delete-node/` contributes no references at all, and
  // neither does anything under it. dtc assigns phandle numbers while walking
  // the tree it is going to write, so a reference that only survives inside a
  // removed node never takes a number — counting it shifted every later
  // assignment and pointed references at the wrong nodes.
  if node.is_delete {
    return
  }
  // Neither the aliases nor a node's own labels make a reference. Walking the
  // properties before the children matches source order closely enough: dtc
  // resolves in file order, and properties are written before children in
  // every source this has been checked against.
  if node.name != "aliases" {
    for prop in node.properties {
      // Neither does a removed property: its reference dies with it, and dtc
      // never assigns a number to a target only a removed property named.
      if prop.is_delete {
        continue
      }
      collect_order_value(prop.value.parts, table, order)
    }
  }
  for child in node.children {
    if child.is_delete {
      continue
    }
    collect_reference_order(child, table, order)
  }
}

///|
/// Appends the targets of one value's references to `order`, skipping repeats.
fn collect_order_value(
  parts : Array[ValuePart],
  table : LabelTable,
  order : Array[String],
) -> Unit raise ResolveError {
  for part in parts {
    match part {
      Ref(label) =>
        match table.labels.get(label) {
          Some(path) => push_unique(order, path)
          None => if !table.lenient { raise UnknownLabel(label~) }
        }
      PathRef(inner) =>
        match resolve_reference_path(table, inner) {
          Some(path) => push_unique(order, path)
          None => if !table.lenient { raise UnknownPath(path=inner) }
        }
      // A bare reference does *not* take part in phandle numbering. It becomes
      // a path string, and dtc's `fixup_phandle_references` walks only
      // REF_PHANDLE markers, of which a bare reference has none. The target is
      // still marked referenced, which matters to `/omit-if-no-ref/`, but that
      // is handled by the omit pass rather than by the numbering order.
      PathString(_) => ()
      Refs(inner) => collect_order_value(inner, table, order)
      _ => ()
    }
  }
}

///|
/// Appends a path if it is not already in the list.
///
/// The list is short — a board has tens of referenced nodes, not thousands —
/// so a linear scan is cheaper than keeping a second map in step with it.
fn push_unique(order : Array[String], path : String) -> Unit {
  for existing in order {
    if existing == path {
      return
    }
  }
  order.push(path)
}

///|
/// Produces a copy of the tree with every reference replaced by a cell and
/// every node carrying a phandle property where one was assigned.
fn rewrite_node(
  node : SourceNode,
  path : String,
  table : LabelTable,
  assigned : Map[String, UInt32],
) -> SourceNode raise ResolveError {
  let properties : Array[SourceProperty] = []
  // `/aliases` is the one node where a reference becomes a path string rather
  // than a phandle. dtc writes it that way because an alias names a node for a
  // consumer that has no idea which number the node received; the kernel
  // resolves the path at boot.
  let in_aliases = node.name == "aliases"
  for prop in node.properties {
    // A property a `/delete-node/` removed keeps its slot for ordering but is
    // not written, so its references are never resolved. Rewriting them anyway
    // failed on a label only the removed declaration mentioned, which dtc
    // accepts: the reference dies with the property.
    if prop.is_delete {
      properties.push(prop)
      continue
    }
    let parts = if in_aliases {
      rewrite_alias_parts(prop.value.parts, table)
    } else {
      rewrite_parts(prop.value.parts, table, assigned)
    }
    properties.push({ ..prop, value: Value::{ parts, }, })
  }
  // An assigned phandle becomes a property, placed where dtc puts it: after
  // the properties the source declared, since dtc appends it during the same
  // walk rather than reordering what it read.
  match assigned.get(path) {
    Some(value) =>
      if explicit_phandle(node) is None {
        properties.push({
          name: "phandle",
          value: Value::{
            parts: [Cells([value.reinterpret_as_int().to_uint64()])],
          },
          span: Span::{ line: 0, column: 0, },
          is_delete: false,
        })
      }
    None => ()
  }
  let children : Array[SourceNode] = []
  for child in node.children {
    // A deleted child holds its slot for ordering only; rewriting it would
    // resolve references the blob is not going to contain and fail a file dtc
    // accepts.
    if child.is_delete {
      continue
    }
    children.push(
      rewrite_node(child, join_path(path, child.name), table, assigned),
    )
  }
  { ..node, properties, children, }
}

///|
/// Rewrites the references of a property under `/aliases`.
///
/// An alias value is a path, not a phandle: `serial0 = &uart;` becomes the
/// string `"/soc/serial@1000"`. dtc does this because an alias names a node
/// for a consumer that has no idea which number the node was given, and the
/// kernel resolves the path at boot.
fn rewrite_alias_parts(
  parts : Array[ValuePart],
  table : LabelTable,
) -> Array[ValuePart] raise ResolveError {
  let out : Array[ValuePart] = []
  for part in parts {
    match part {
      Ref(label) =>
        match table.labels.get(label) {
          Some(path) => out.push(Text(path))
          None =>
            if table.lenient {
              out.push(part)
            } else {
              raise UnknownLabel(label~)
            }
        }
      PathRef(inner) =>
        match resolve_reference_path(table, inner) {
          Some(path) => out.push(Text(path))
          None =>
            if table.lenient {
              out.push(part)
            } else {
              raise UnknownPath(path=inner)
            }
        }
      // Already a path string by construction, so the alias and non-alias
      // rewrites agree on it and this case only needs to resolve the label.
      PathString(label) =>
        if label.has_prefix("&{") {
          let inner = label[2:label.length() - 1].to_owned()
          match resolve_reference_path(table, inner) {
            Some(path) => out.push(Text(path))
            None =>
              if table.lenient {
                out.push(part)
              } else {
                raise UnknownPath(path=inner)
              }
          }
        } else {
          let name = label[1:].to_owned()
          match table.labels.get(name) {
            Some(path) => out.push(Text(path))
            None =>
              if table.lenient {
                out.push(part)
              } else {
                raise UnknownLabel(label=name)
              }
          }
        }
      Refs(inner) => {
        let flat = rewrite_alias_parts(inner, table)
        for p in flat {
          out.push(p)
        }
      }
      _ => out.push(part)
    }
  }
  out
}

///|
/// Rewrites references inside a value.
fn rewrite_parts(
  parts : Array[ValuePart],
  table : LabelTable,
  assigned : Map[String, UInt32],
) -> Array[ValuePart] raise ResolveError {
  let out : Array[ValuePart] = []
  for part in parts {
    match part {
      Ref(label) =>
        match table.labels.get(label) {
          Some(path) =>
            match assigned.get(path) {
              Some(v) => out.push(Cells([v.reinterpret_as_int().to_uint64()]))
              None =>
                if table.lenient {
                  out.push(part)
                } else {
                  raise UnknownLabel(label~)
                }
            }
          None =>
            if table.lenient {
              out.push(part)
            } else {
              raise UnknownLabel(label~)
            }
        }
      PathRef(inner) =>
        match resolve_reference_path(table, inner) {
          Some(path) =>
            match assigned.get(path) {
              Some(v) => out.push(Cells([v.reinterpret_as_int().to_uint64()]))
              None =>
                if table.lenient {
                  out.push(part)
                } else {
                  raise UnknownPath(path=inner)
                }
            }
          None =>
            if table.lenient {
              out.push(part)
            } else {
              raise UnknownPath(path=inner)
            }
        }
      // A bare `&label` outside `<...>` is a path string, so it resolves to the
      // target's full path with its NUL, exactly like a string literal. This is
      // the form `/aliases` uses, and emitting a phandle here would produce a
      // number where the kernel expects a path.
      PathString(label) =>
        if label.has_prefix("&{") {
          let inner = label[2:label.length() - 1].to_owned()
          match resolve_reference_path(table, inner) {
            Some(path) => out.push(Text(path))
            None =>
              if table.lenient {
                out.push(part)
              } else {
                raise UnknownPath(path=inner)
              }
          }
        } else {
          let name = label[1:].to_owned()
          match table.labels.get(name) {
            Some(path) => out.push(Text(path))
            None =>
              if table.lenient {
                out.push(part)
              } else {
                raise UnknownLabel(label=name)
              }
          }
        }
      Refs(inner) => {
        // An interleaved list collapses into one cell list once every piece
        // has a byte form. dtc writes it the same way: the parts are
        // contiguous in the output, so there is nothing left to distinguish.
        let flat = rewrite_parts(inner, table, assigned)
        for p in flat {
          match p {
            Cells(cells) => out.push(Cells(cells))
            other => out.push(other)
          }
        }
      }
      _ => out.push(part)
    }
  }
  out
}
