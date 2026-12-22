// SPDX-License-Identifier: Apache-2.0
// Copyright 2026 韦宗庆

// Token scanning for the device tree source format.
//
// Kept apart from the token types so that the types can be read without the
// scanning rules in the way, and so that the parser only ever imports the
// token vocabulary.

///|
/// Every way the scanner can reject a source file.
///
/// These are syntax defects, distinct from `DtbError` which describes a damaged
/// binary blob. Keeping them separate means a caller can tell "the file I was
/// given is not valid DTS" from "the tree I was given is inconsistent".
pub(all) suberror LexerError {
  /// A character that cannot appear outside a string or comment.
  UnexpectedChar(char~ : Char, span~ : Span)
  /// A `/*` with no matching `*/`.
  UnterminatedComment(start~ : Span)
  /// A `"` with no closing quote on the same logical string.
  UnterminatedString(start~ : Span)
  /// A backslash inside a string followed by something with no meaning.
  BadEscape(char~ : Char, span~ : Span)
  /// A number literal that does not fit in 64 bits or has a bad digit.
  BadNumber(text~ : String, span~ : Span)
}

///|
/// Renders a scanner error with its position.
pub impl Show for LexerError with fn output(self, logger) {
  let text = match self {
    UnexpectedChar(char~, span~) => "\{span}: unexpected character '\{char}'"
    UnterminatedComment(start~) => "\{start}: unterminated block comment"
    UnterminatedString(start~) => "\{start}: unterminated string"
    BadEscape(char~, span~) => "\{span}: unknown escape '\\\{char}'"
    BadNumber(text~, span~) => "\{span}: bad number '\{text}'"
  }
  logger.write_string(text)
}

///|
/// Exposes the scanner error message as a plain method.
pub extend LexerError with Show::{to_string, output}

///|
/// Whether `c` can start an identifier.
///
/// DTS identifiers cover node and property names, which include `#`, `-`, `.`
/// and `,` — `#address-cells`, `enable-method`, `arm,cortex-a72`. The first
/// character is restricted so that a stray `,` or `-` still tokenizes as
/// punctuation, which is what the parser needs in `reg = <0 1>, <2 3>`.
fn starts_ident(c : Char) -> Bool {
  let code = c.to_int()
  let lower = code >= 0x61 && code <= 0x7A
  let upper = code >= 0x41 && code <= 0x5A
  let digit = code >= 0x30 && code <= 0x39
  lower || upper || digit || c == '_' || c == '#' || c == '.'
}

///|
/// Whether `c` can continue an identifier once it has started.
fn continues_ident(c : Char) -> Bool {
  starts_ident(c) || c == '-' || c == ',' || c == '@' || c == '+' || c == '?'
}

///|
/// Whether `c` is a hex digit.
fn is_hex(c : Char) -> Bool {
  let code = c.to_int()
  let digit = code >= 0x30 && code <= 0x39
  let low = code >= 0x61 && code <= 0x66
  let high = code >= 0x41 && code <= 0x46
  digit || low || high
}

///|
/// Value of a hex digit, or -1 if it is not one.
fn hex_value(c : Char) -> Int32 {
  let code = c.to_int()
  if code >= 0x30 && code <= 0x39 {
    code - 0x30
  } else if code >= 0x61 && code <= 0x66 {
    code - 0x61 + 10
  } else if code >= 0x41 && code <= 0x46 {
    code - 0x41 + 10
  } else {
    -1
  }
}

///|
/// Scans the next token, skipping whitespace and comments first.
pub fn Lexer::next(self : Lexer) -> Token raise LexerError {
  self.skip_trivia()
  let span = self.span()
  if self.at_end() {
    return { kind: Eof, span, }
  }
  let c = self.peek(0)
  // Directives such as `/dts-v1/` are not a token of their own: the grammar
  // that needs them reads a Slash, the word, and the closing Slash. Keeping
  // them out of the token set means the parser decides what a leading slash
  // means by looking at what follows it, which is exactly what it has to do
  // for `/delete-node/` and `/omit-if-no-ref/` as well.
  // Two-character operators are checked before the one-character ones, so that
  // `<<` does not scan as two `<` tokens, and `!=` not as `!` then `=`.
  let two = match (c, self.peek(1)) {
    ('<', '<') => Some(RelOp(ShiftLeft))
    ('>', '>') => Some(RelOp(ShiftRight))
    ('<', '=') => Some(RelOp(LessEqual))
    ('>', '=') => Some(RelOp(GreaterEqual))
    ('=', '=') => Some(RelOp(EqualEqual))
    ('!', '=') => Some(RelOp(NotEqual))
    _ => None
  }
  match two {
    Some(kind) => {
      self.bump()
      self.bump()
      // `>>` leaves the bracket state alone: a cell list never contains a
      // shift, but the parser only reaches that far inside an expression, and
      // the state is about `[` rather than `<`.
      return { kind, span, }
    }
    None => ()
  }
  let punctuation = match c {
    '{' => Some(LBrace)
    '}' => Some(RBrace)
    '<' => Some(LAngle)
    '>' => Some(RAngle)
    '[' => Some(LBracket)
    ']' => Some(RBracket)
    '(' => Some(LParen)
    ')' => Some(RParen)
    ',' => Some(Comma)
    ';' => Some(Semicolon)
    '=' => Some(Equals)
    '/' => Some(Slash)
    '&' => Some(Amp)
    ':' => Some(Colon)
    '-' => Some(Minus)
    '+' => Some(Plus)
    '*' => Some(Star)
    '%' => Some(Percent)
    '~' => Some(Tilde)
    '!' => Some(Bang)
    '^' => Some(Caret)
    '|' => Some(Pipe)
    '?' => Some(Question)
    _ => None
  }
  match punctuation {
    Some(kind) => {
      self.bump()
      // Bracket state is tracked here rather than in the parser so that the
      // number rule below can see it.
      if same_punct(kind, LBracket) {
        self.in_bytes = true
      } else if same_punct(kind, RBracket) {
        self.in_bytes = false
      }
      // `{` and `;` put dtc's lexer into its name state: what comes next is a
      // property name, a node name or a directive. Nothing else leaves that
      // state, which is why `lbl: 9lives { }` keeps reading a name past the
      // label's colon.
      if same_punct(kind, LBrace) || same_punct(kind, Semicolon) {
        self.at_name = true
      }
      { kind, span, }
    }
    None =>
      if c == '"' {
        let kind = self.scan_string(span)
        { kind, span, }
      } else if c == '\'' {
        // A character literal, which dtc accepts inside a `( ... )` expression
        // and evaluates to its code point. Kernel pinmux tables use it to
        // spell a pin number as `('F' - 'A')`, so it is not an exotic corner.
        let kind = self.scan_char_literal(span)
        { kind, span, }
      } else if self.in_bytes && is_hex(c) {
        let kind = self.scan_hex_byte(span)
        { kind, span, }
      } else if self.in_bytes && starts_ident(c) && self.is_hex_run() {
        let kind = self.scan_hex_byte(span)
        { kind, span, }
      } else if c >= '0' && c <= '9' && !self.at_name {
        let kind = self.scan_number(span)
        { kind, span, }
      } else if starts_ident(c) || (c >= '0' && c <= '9') {
        let kind = self.scan_ident()
        self.leave_name_state()
        { kind, span, }
      } else {
        raise UnexpectedChar(char=c, span~)
      }
  }
}

///|
/// Decides whether the identifier just scanned ends the name state.
///
/// dtc leaves the state when a name token is produced, and only then. Two
/// spellings produce a token there without ending it: a label, where the rule
/// that matches `name:` does not change state, and the three directives that
/// begin a node or property name themselves. Both are recognised from what
/// followed the word.
fn Lexer::leave_name_state(self : Lexer) -> Unit {
  if !self.at_name {
    return
  }
  let next = self.peek(0)
  // `name:` is a label; a name still follows it.
  if next == ':' {
    return
  }
  // `/delete-node/ x`, `/delete-property/ x` and `/omit-if-no-ref/ x` each
  // name something with the tokens after the closing slash.
  if next == '/' {
    let word = self.word_behind()
    if word == "delete-node" ||
      word == "delete-property" ||
      word == "omit-if-no-ref" {
      return
    }
  }
  self.at_name = false
}

///|
/// The identifier that ended just before the cursor.
///
/// Used only to tell a directive apart from an ordinary name once `/` has been
/// seen after it. An identifier is the only token this is called on, so the
/// scan backwards stops at the first character that cannot continue one.
fn Lexer::word_behind(self : Lexer) -> String {
  let mut start = self.pos
  while start > 0 {
    let c = self.source.get_char(start - 1).unwrap()
    if continues_ident(c) {
      start = start - 1
    } else {
      break
    }
  }
  self.source[start:self.pos].to_owned()
}

///|
/// Whether the cursor is at the first non-blank position of a line.
///
/// Only used to recognise a preprocessor line marker, which is the one thing
/// in this format that is positional rather than lexical: `#` elsewhere is
/// part of a property name such as `#address-cells`.
fn Lexer::at_line_start(self : Lexer) -> Bool {
  let mut back = self.pos - 1
  while back >= 0 {
    let c = self.source.get_char(back).unwrap()
    if c == '\n' {
      return true
    }
    if c != ' ' && c != '\t' && c != '\r' {
      return false
    }
    back = back - 1
  }
  true
}

///|
/// Whether the `#` under the cursor starts a cpp line marker.
///
/// `# 1 "file.dts"` and `# 42 "header.h" 2` both continue with whitespace and
/// a digit. A property name such as `#address-cells` continues with a letter,
/// so the two are told apart by what follows the `#`, not by position alone —
/// preprocessed sources put `#address-cells` at the start of a line as often
/// as anything else, and dropping those loses real properties.
fn Lexer::looks_like_line_marker(self : Lexer) -> Bool {
  let mut at = 1
  while self.peek(at) == ' ' || self.peek(at) == '\t' {
    at = at + 1
  }
  let c = self.peek(at)
  c >= '0' && c <= '9'
}

///|
/// Compares punctuation kinds, which carry no payload.
fn same_punct(a : TokenKind, b : TokenKind) -> Bool {
  match (a, b) {
    (LBracket, LBracket) => true
    (RBracket, RBracket) => true
    (LBrace, LBrace) => true
    (Semicolon, Semicolon) => true
    _ => false
  }
}

///|
/// Whether the next run is a pair of hex digits, which the identifier rule
/// would otherwise claim as a name.
fn Lexer::is_hex_run(self : Lexer) -> Bool {
  let first = is_hex(self.peek(0))
  let second = is_hex(self.peek(1))
  let third = is_hex(self.peek(2))
  let fourth = is_hex(self.peek(3))
  first && second && !(third && fourth)
}

///|
/// Scans one byte inside a `[...]` string.
///
/// Bytes are exactly two hex digits. Older dtc accepted a single digit and
/// padded it, which made `[1 2]` mean `[01 02]`; current dtc rejects it, and
/// so does this scanner, because silently changing the byte count of a value
/// is the kind of difference that shows up much later as a wrong MAC address.
pub fn Lexer::scan_hex_byte(
  self : Lexer,
  span : Span,
) -> TokenKind raise LexerError {
  if !is_hex(self.peek(0)) || !is_hex(self.peek(1)) {
    raise BadNumber(text=self.peek(0).to_string(), span~)
  }
  let value = hex_value(self.peek(0)) * 16 + hex_value(self.peek(1))
  self.bump()
  self.bump()
  HexByte(value.to_byte())
}

///|
/// Scans an identifier: everything `continues_ident` accepts.
fn Lexer::scan_ident(self : Lexer) -> TokenKind {
  let buf = StringBuilder()
  while !self.at_end() && continues_ident(self.peek(0)) {
    buf.write_char(self.peek(0))
    self.bump()
  }
  Ident(buf.to_string())
}

///|
/// Scans an integer literal.
///
/// `0x` introduces hex; a trailing `U` or `L` is accepted and ignored, because
/// real DTS files contain `<0x1U>` and rejecting them would be gratuitous. The
/// value is accumulated in `UInt64` so that a full-width cell such as
/// `0xffffffff` round-trips without a sign.
fn Lexer::scan_number(self : Lexer, span : Span) -> TokenKind raise LexerError {
  let buf = StringBuilder()
  let hex = self.peek(0) == '0' && (self.peek(1) == 'x' || self.peek(1) == 'X')
  let mut value : UInt64 = 0UL
  if hex {
    buf.write_char(self.peek(0))
    buf.write_char(self.peek(1))
    self.bump()
    self.bump()
    let mut digits = 0
    while !self.at_end() && is_hex(self.peek(0)) {
      let d = hex_value(self.peek(0))
      // A literal wider than 64 bits cannot be a cell or an address, and
      // silently truncating it would be worse than rejecting it.
      if value > (0xFFFF_FFFF_FFFF_FFFFUL - d.to_uint64()) / 16UL {
        raise BadNumber(text=buf.to_string(), span~)
      }
      value = value * 16UL + d.to_uint64()
      buf.write_char(self.peek(0))
      self.bump()
      digits = digits + 1
    }
    if digits == 0 {
      raise BadNumber(text=buf.to_string(), span~)
    }
  } else {
    // A leading `0` that is followed by another digit makes the literal octal,
    // because dtc hands the token to `strtoul(..., 0, 0)` and that is what the
    // C library does with base 0. So `010` is 8, not ten, and `08` is a
    // rejection rather than eight. Reading these as decimal silently produced
    // the wrong address for any source that spelled a value the C way, which
    // is exactly how a preprocessed kernel source arrives.
    let octal = self.peek(0) == '0' &&
      self.peek(1) >= '0' &&
      self.peek(1) <= '9'
    let base = if octal { 8UL } else { 10UL }
    while !self.at_end() && self.peek(0) >= '0' && self.peek(0) <= '9' {
      let d = self.peek(0).to_int() - 0x30
      if octal && d >= 8 {
        // `08` has no meaning in any base, and dtc refuses the whole literal
        // rather than reading the digits it likes.
        raise BadNumber(text=buf.to_string(), span~)
      }
      if value > (0xFFFF_FFFF_FFFF_FFFFUL - d.to_uint64()) / base {
        raise BadNumber(text=buf.to_string(), span~)
      }
      value = value * base + d.to_uint64()
      buf.write_char(self.peek(0))
      self.bump()
    }
  }
  // Size suffixes are legal on any literal; they carry no information the
  // binary form keeps, so they are consumed and dropped.
  while !self.at_end() && is_size_suffix(self.peek(0)) {
    self.bump()
  }
  Number(value)
}

///|
/// Whether `c` is one of the integer size suffixes the format tolerates.
///
/// `<0x10U>` and `<0x10UL>` appear in real sources; the suffix carries no
/// information the binary form keeps, so it is consumed and dropped.
fn is_size_suffix(c : Char) -> Bool {
  c == 'U' || c == 'u' || c == 'L' || c == 'l'
}

///|
/// Scans a double-quoted string, resolving escapes.
///
/// DTS strings are byte strings in the C sense, and the escape set is dtc's
/// `get_escape_char`. Two details of that function are easy to get wrong and
/// both are reproduced here:
///
///   * an octal escape is one to three digits, not one — `\101` is `A` — and
///     `strtol` stops at the first non-octal digit, so `\08` is a NUL followed
///     by a literal `8`.
///   * an escape with no meaning is the character itself. dtc does not reject
///     `\q`, it emits `q`, and a source that leans on that compiles there.
///
/// The one deliberate divergence is a raw newline, refused here with a message
/// that points at the opening quote; see the comment on the check.
fn Lexer::scan_string(self : Lexer, start : Span) -> TokenKind raise LexerError {
  // The buffer holds bytes, not characters, because a DTS string is a byte
  // string and the two kinds of input to it are already bytes: a literal
  // character in the source arrives as UTF-8, and `\xNN` names a byte. Mixing
  // the two through a `Char` broke exactly the case where they meet — a string
  // written `"caf\xc3\xa9"` decoded to four bytes instead of two, because
  // each escape byte was re-encoded as a code point.
  let buf = Buffer()
  self.bump()
  while true {
    if self.at_end() {
      raise UnterminatedString(start~)
    }
    let c = self.peek(0)
    if c == '"' {
      self.bump()
      // The bytes have to form valid UTF-8 to become a `String` again. A
      // source that spells a lone `\xff` is a byte string dtc would accept;
      // it cannot be represented here, and BadName is what the reader uses for
      // the same situation in a blob.
      let text = @utf8.decode(buf.to_bytes()) catch {
        _ => raise BadEscape(char='x', span=start)
      }
      return String(text)
    }
    if c == '\n' {
      // A raw newline inside a string is almost always an unterminated string
      // one line up. dtc accepts it, but the resulting message is much worse,
      // so it is refused here and the position points at the opening quote.
      raise UnterminatedString(start~)
    }
    if c == '\\' {
      buf.write_byte(self.scan_escape())
    } else {
      // A literal character is written as its UTF-8 bytes, which is what the
      // source contains and what dtc copies through.
      for b in utf8_of_char(c) {
        buf.write_byte(b)
      }
      self.bump()
    }
  }
  // Not reachable: every path through the loop returns or raises.
  String("")
}

///|
/// The UTF-8 bytes of one character.
fn utf8_of_char(c : Char) -> Array[Byte] {
  let code = c.to_int()
  let out : Array[Byte] = []
  if code < 0x80 {
    out.push(code.to_byte())
  } else if code < 0x800 {
    out.push((0xC0 | (code >> 6)).to_byte())
    out.push((0x80 | (code & 0x3F)).to_byte())
  } else if code < 0x10000 {
    out.push((0xE0 | (code >> 12)).to_byte())
    out.push((0x80 | ((code >> 6) & 0x3F)).to_byte())
    out.push((0x80 | (code & 0x3F)).to_byte())
  } else {
    out.push((0xF0 | (code >> 18)).to_byte())
    out.push((0x80 | ((code >> 12) & 0x3F)).to_byte())
    out.push((0x80 | ((code >> 6) & 0x3F)).to_byte())
    out.push((0x80 | (code & 0x3F)).to_byte())
  }
  out
}

///|
/// Decodes one backslash escape, leaving the cursor after it.
///
/// The cursor starts on the backslash. The result is the byte the escape
/// stands for, which may be a NUL: a string is bytes, not text, so `\0` is a
/// legitimate character and the surrounding code keeps the length separately.
fn Lexer::scan_escape(self : Lexer) -> Byte raise LexerError {
  let escape_span = self.span()
  self.bump()
  if self.at_end() {
    raise UnterminatedString(start=escape_span)
  }
  let e = self.peek(0)
  let simple = match e {
    'n' => Some(0x0A)
    't' => Some(0x09)
    'r' => Some(0x0D)
    'a' => Some(0x07)
    'b' => Some(0x08)
    'f' => Some(0x0C)
    'v' => Some(0x0B)
    '\\' => Some(0x5C)
    '"' => Some(0x22)
    '\'' => Some(0x27)
    _ => None
  }
  match simple {
    Some(code) => {
      self.bump()
      code.to_byte()
    }
    None =>
      if e == 'x' {
        // Up to two hex digits, and at least one: `\x` with nothing after it
        // is the one escape dtc refuses outright.
        self.bump()
        let mut n = 0
        let mut count = 0
        while count < 2 && !self.at_end() && is_hex(self.peek(0)) {
          n = n * 16 + hex_value(self.peek(0))
          self.bump()
          count = count + 1
        }
        if count == 0 {
          raise BadEscape(char='x', span=escape_span)
        }
        (n & 0xFF).to_byte()
      } else if e >= '0' && e <= '7' {
        // An octal escape reads one to three octal digits. No digit is consumed
        // before the loop, which is what lets the first one count towards the
        // three — dtc rewinds its index for the same reason.
        let mut n = 0
        let mut count = 0
        while count < 3 &&
              !self.at_end() &&
              self.peek(0) >= '0' &&
              self.peek(0) <= '7' {
          n = n * 8 + (self.peek(0).to_int() - 0x30)
          self.bump()
          count = count + 1
        }
        (n & 0xFF).to_byte()
      } else {
        // No meaning: the character stands for itself, as in dtc. A literal
        // non-ASCII character here has already been read as UTF-8 by the
        // caller's byte loop only for the unescaped form; escaped, it is one
        // code point and its low byte is what a byte string holds.
        self.bump()
        e.to_int().to_byte()
      }
  }
}

///|
/// Scans a character literal `'x'` and returns its code point as a number.
///
/// The escapes are the same set `scan_string` accepts, because dtc routes both
/// through one escape table: `'\n'` is a newline, `'\''` a quote and `'\x41'`
/// an `A`. A literal holds exactly one character, so a second one before the
/// closing quote is an error rather than a silent truncation — `'ab'` is a typo
/// for a string and reporting it as `'a'` would hide that.
fn Lexer::scan_char_literal(
  self : Lexer,
  start : Span,
) -> TokenKind raise LexerError {
  self.bump()
  if self.at_end() {
    raise UnterminatedString(start~)
  }
  let c = self.peek(0)
  let code = if c == '\\' {
    self.scan_escape().to_int()
  } else {
    self.bump()
    c.to_int()
  }
  if self.at_end() || self.peek(0) != '\'' {
    raise UnterminatedString(start~)
  }
  self.bump()
  // A char literal is a number to every later stage: dtc's grammar has it as
  // one alternative of a constant, so nothing downstream needs to know it was
  // spelled with quotes.
  Number(code.reinterpret_as_uint().to_uint64())
}
