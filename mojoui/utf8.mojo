# mojoui.utf8: cutting text by bytes without cutting a character in two (goal 72 review, D-7279).
#
#   head("héllo", 2)  ->  "h"        (the é is two bytes: it doesn't fit in the second, so it stays out)
#   head("héllo", 3)  ->  "hé"
#
#   first("élan")     ->  "é"        capital("élan")  ->  "Élan"
#   same_at("naïve LINKED", 7, "linked", any_case=True)  ->  True
#
# A String slice by byte (`s[byte = a:b]`) with an end in the middle of a multi-byte character stops the whole program, in a
# release build too ("String span ends on N which is not a codepoint boundary"). So a cut to a size (a note's chunk, a ledger
# excerpt, a job's answer), a text's first letter, and a look at what stands at a byte go through here (D-12626); an end that
# was found (by find(), or at an ASCII byte) is a boundary, and is cut as it is. scripts/char_cuts.py keeps it so.


def boundary(text: String, most: Int) -> Int:
    """The largest n <= most that is a character boundary of `text`."""
    var size = text.byte_length()
    if most >= size:
        return size
    if most <= 0:
        return 0
    var n = most
    var b = text.as_bytes()
    while n > 0 and (Int(b[n]) & 0xC0) == 0x80:  # (a continuation byte: the character began earlier)
        n -= 1
    return n


def head(text: String, most: Int) -> String:
    """The first characters of `text` that fit in `most` bytes."""
    var n = boundary(text, most)
    if n >= text.byte_length():
        return text
    if n <= 0:
        return String("")
    return String(text[byte = :n])


def tail(text: String, most: Int) -> String:
    """The last characters of `text` that fit in `most` bytes."""
    var size = text.byte_length()
    if most >= size:
        return text
    if most <= 0:
        return String("")
    var n = size - most
    var b = text.as_bytes()
    while n < size and (Int(b[n]) & 0xC0) == 0x80:  # (a continuation byte: the character began before the cut)
        n += 1
    return String(text[byte = n :])


def first(text: String, at: Int = 0) -> String:
    """The first character of `text`, or the one that begins at byte `at` ("" at its end, and before its start)."""
    var size = text.byte_length()
    if at < 0 or at >= size:
        return String("")
    var b = text.as_bytes()
    var n = at + 1
    while n < size and (Int(b[n]) & 0xC0) == 0x80:
        n += 1
    return String(text[byte = at : n])


def last(text: String) -> String:
    """The last character of `text` ("" when it's empty)."""
    return String(text[byte = boundary(text, text.byte_length() - 1) :])


def capital(text: String) -> String:
    """`text` with its first letter a capital ("median amount by region" → "Median amount by region")."""
    var one = first(text)
    return one.upper() + String(text[byte = one.byte_length() :])


def same_at(text: String, at: Int, word: String, any_case: Bool = False) -> Bool:
    """`word` stands in `text` at byte `at`, which may be any byte: nothing is cut. `any_case`: the letters A to Z as their
    small ones."""
    var n = word.byte_length()
    if at < 0 or at + n > text.byte_length():
        return False
    var t = text.as_bytes()
    var w = word.as_bytes()
    for k in range(n):
        if t[at + k] != w[k] and not (any_case and _small(t[at + k]) == _small(w[k])):
            return False
    return True


def _small(b: UInt8) -> UInt8:
    return b + 32 if 65 <= b <= 90 else b


def is_text(text: String) -> Bool:
    """The String's bytes are UTF-8. They always are, but for a name as the system gave it (std's listdir doesn't look)."""
    try:
        _ = String(from_utf8=text.as_bytes())
        return True
    except:
        return False


def whole_text(bytes: Span[UInt8, _]) -> String:
    """Bytes from outside (a file's name, a line from another program, a column of somebody's database) as text. Bytes that aren't
    UTF-8 become U+FFFD here, where they come in: a String made of them as they are stops the program at the first cut beside one."""
    try:
        return String(from_utf8=bytes)
    except:
        return String(from_utf8_lossy=bytes)


def whole_c_text(addr: Int) -> String:
    """whole_text() of a C string, by its address ("" for 0)."""
    if addr == 0:
        return String("")
    var p = Pointer[UInt8, MutUntrackedOrigin](unsafe_from_address=addr)
    var n = 0
    while p[unsafe_offset=n] != 0:
        n += 1
    return whole_text(Span[UInt8, MutUntrackedOrigin](unsafe_ptr=p, length=n))
