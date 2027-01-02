# mojoui.chartask: a phrase that edits a chart's spec (goal 28 M2, D-255): "top 3, unpaid, as a line", "average by
# region", "only West, smallest first". A keyword reader, not a model: it knows the spec's words (sum, average, count;
# largest first, smallest first, A to Z; top N; bars, a line) and the table's own (its column names, a Yes/No column's
# name and "un…"/"not …", a text column's values). It says what it understood and what it skipped, and changes nothing
# when it understood nothing. An agent (AG-UI) can later write the same sentence.
#
#   var said = ask(chart, sheet, "top 3, unpaid, as a line")   # said.understood, said.skipped, said.changed (slots)

from mojoui.sheet import Sheet, TEXT, BOOL, DECIMAL
from mojoui.utf8 import first, last
from mojoui.sheetpage import (SheetObject, COMBINE_SUM, COMBINE_AVERAGE, COMBINE_COUNT, COMBINE_MEDIAN, COMBINE_P90, ORDER_TABLE, ORDER_LARGEST, ORDER_SMALLEST, ORDER_AZ,
                              CHART_BAR, CHART_LINE, SLOT_COMBINE, SLOT_VALUE, SLOT_GROUP, SLOT_ORDER, SLOT_TOP, SLOT_FILTER, SLOT_MARK,
                              FILTER_WORDS, SLOTS, number_columns, text_columns, slot_text, number_words, NUM_OVER, NUM_UNDER, NUM_BETWEEN, NUM_ANY, NUM_AT_LEAST, NUM_AT_MOST,
                              PART_NONE, PART_MONTH, PART_QUARTER, PART_WEEKDAY, date_columns, part_text)

comptime QUIET: List[String] = ["of", "the", "a", "an", "and", "show", "me", "please", "with", "for", "in", "on", "to", "as", "chart",
                                "only", "just", "make", "it", "per", "each", "into", "then", "now", "values", "value"]
comptime NUMBERS: List[String] = ["zero", "one", "two", "three", "four", "five", "six", "seven", "eight", "nine", "ten"]


@fieldwise_init
struct AskResult(Copyable, Movable):
    var understood: List[String]  # what it took, in the phrase's order ("top 3", "unpaid", "as a line")
    var skipped: List[String]  # the words it couldn't use
    var changed: List[Int]  # the sentence's slots that changed (SLOT_*), each once


def words_of(phrase: String) -> List[String]:
    """Lower-case words: commas, full stops and semicolons are breaks, except in a number ("1,000", "2.5", ".5");
    "a-z" stays one word. A number and what could be read on from it, with such a break between them, have an "and" there:
    "5, 100" isn't "5 100", nor is "5, m" 5 million."""
    var out = List[String]()
    var cur = String("")
    var broken = False  # a comma, a full stop… since the last word
    var chars = List[String]()
    for ch in phrase.lower().codepoint_slices():
        chars.append(String(ch))
    for i in range(len(chars) + 1):
        var c = chars[i] if i < len(chars) else String(" ")
        var is_mark = c == "," or c == "."
        if is_mark and i > 0 and i + 1 < len(chars) and is_digit(chars[i - 1]) and is_digit(chars[i + 1]):
            cur += c
            continue
        if is_mark and starts_number(chars, i):
            cur += c
            continue
        var is_space = c == " " or c == "\u00a0" or c == "\u202f" or c == "\t"
        if is_space or is_mark or c == ";" or c == "!" or c == "?":
            if cur != "":
                if broken and len(out) > 0 and ends_number(out[len(out) - 1]) and goes_on(cur):
                    out.append("and")
                out.append(cur)
                broken = False
            cur = ""
            broken = broken or not is_space
        else:
            cur += c
    return out^


def starts_number(chars: List[String], i: Int) -> Bool:
    """Whether the mark at i is a number's first character (".5", "$.50", "-.5", ">.5"): a digit follows it, no letter is before
    it, and nothing but a number is in the word ("top 3 ,90th percentile" isn't)."""
    if i + 1 >= len(chars) or not is_digit(chars[i + 1]):
        return False
    if i > 0:
        var before = chars[i - 1]
        if before >= "a" and before <= "z" or before.byte_length() > 1 and not (before == "\u00a0" or before == "\u202f" or before == "−" or is_sign(before)):
            return False
    var word = String("")
    for k in range(i, len(chars)):
        var c = chars[k]
        var ends = (c == "," or c == ".") and (k + 1 == len(chars) or not is_digit(chars[k + 1]))  # (a mark after the number)
        if ends or c == " " or c == "\u00a0" or c == "\u202f" or c == "\t" or c == ";" or c == "!" or c == "?":
            break
        word += c
    return is_numberlike(word)


def ends_number(w: String) -> Bool:
    return is_numberlike(w) or is_sign(w) or unit_places(w) != NO_UNIT


def goes_on(w: String) -> Bool:
    """Whether w, written right after a number, could be read as more of it."""
    return is_numberlike(w) or is_sign(first(w)) or unit_places(w) != NO_UNIT or is_other_unit(w)


def is_digit(c: String) -> Bool:
    return c.byte_length() == 1 and c >= "0" and c <= "9"


def is_sign(w: String) -> Bool:
    return w == "$" or w == "€" or w == "£" or w == "₹"


comptime NO_UNIT = 99


def unit_places(w: String) -> Int:
    """How many places a word after a number moves it: "k" 3, "million" 6, "%" -2; NO_UNIT when it isn't one. Not "m": 2 m is
    two metres in a robot's log (is_other_unit)."""
    if w == "%" or w == "percent" or w == "pct":
        return -2
    if w == "hundred":
        return 2
    if w == "k" or w == "thousand":
        return 3
    if w == "lakh" or w == "lakhs":
        return 5
    if w == "mn" or w == "mio" or w == "mln" or w == "million" or w == "millions":
        return 6
    if w == "crore" or w == "crores":
        return 7
    if w == "bn" or w == "mrd" or w == "billion" or w == "billions":
        return 9
    return NO_UNIT


def is_other_unit(w: String) -> Bool:
    """A word that makes the number before it another one, and that we don't work out: the number isn't understood. Nor is "2 m",
    which is two metres or two million."""
    for one in String("m b t trillion dozen half cent cents ¢ c p pence paise bp bps ‰ permille ½ ¼ ¾").split(" "):
        if one == w:
            return True
    return False


def is_numberlike(w: String) -> Bool:
    """Digits with nothing but marks, signs and a unit about them, whether they make one number or not: "1,000", "2€50", "5k",
    "10-20"; not "90th", "3rd" or "3d"."""
    var digits = False
    var letters = String("")
    for ch in w.codepoint_slices():
        var c = String(ch)
        if is_digit(c):
            if letters != "":
                return False
            digits = True
        elif not (c in ",.'’-−–—+()/:*" or is_sign(c)):
            letters += c
    return digits and (letters == "" or unit_places(letters) != NO_UNIT or is_other_unit(letters))


def plain_number(written: String) -> Optional[String]:
    """A number as people write it, as digits with at most one full stop: "1,000", "1 000", "1'000" and "1.000.000" are whole,
    and "1,00,000" as it's grouped in India; "2.5", "2,50" and ".5" have places, "1,000.50" and "1.000,50" both. None when it
    isn't one, or when it has two readings: "1.000" is one or a thousand, and a chart must not pick one behind the person's
    back ("1,000" is a thousand: it is how the app writes it)."""
    var groups = List[String]()  # the digits between the marks
    var marks = List[String]()
    var cur = String("")
    for ch in written.codepoint_slices():
        var c = String(ch)
        if c == "’":
            c = "'"
        if is_digit(c):
            cur += c
        elif (c == "," or c == "." or c == " " or c == "'") and cur != "" or (c == "." or c == ",") and len(marks) == 0:
            groups.append(cur)
            marks.append(c)
            cur = ""
        else:
            return None
    if cur == "":
        return None
    groups.append(cur)
    var n = len(marks)
    if n == 0:
        return groups[0]
    var mark = marks[n - 1]
    var tail = groups[n].byte_length()
    if groups[0] == "":  # (".5", ".125", ",50"; ",500" may have lost what was before it)
        if n == 1 and (mark == "." or tail < 3):
            return "0." + groups[1]
        return None
    var may_be_places = mark == "." or mark == ","
    var places = False  # the last mark is the decimal one
    if n == 1:
        var whole = groups[0].byte_length()
        if mark == "," and tail != 3 or mark == "." and (tail != 3 or whole > 3):
            places = mark == "." or tail < 3  # ("2,50"; "1,0000" is neither)
            if not places:
                return None
        elif may_be_places and groups[0] == "0":  # ("0.125", "0,125")
            places = True
        elif mark == ".":
            return None
    else:
        places = may_be_places and marks[0] != mark
        if places and marks[0] == " " and tail == 3:  # ("5 100,000": 5,100, or a 5 and 100,000)
            return None
    var grouped = n - 1 if places else n  # how many of the marks are between thousands
    if grouped > 0 and (groups[0].byte_length() > 3 or first(groups[0]) == "0"):
        return None
    var indian = grouped > 1 and marks[0] == "," and groups[1].byte_length() == 2 and groups[0].byte_length() < 3  # (1,00,000: twos, then the last three)
    for i in range(grouped):
        if marks[i] != marks[0] or groups[i + 1].byte_length() != (2 if indian and i + 1 < grouped else 3):
            return None
    var out = String("")
    for i in range(grouped + 1):
        out += groups[i]
    return out + "." + groups[n] if places else out


@fieldwise_init
struct Amount(Copyable, Movable):
    var value: Int  # in the column's stored units
    var bare: Float64  # the number before its unit ("2" of "2 million") …
    var unit: Int  # … and the unit's places (0: none)


def amount_of(word: String, sheet: Sheet, c: Int) -> Optional[Amount]:
    """A number the person typed ("1,000", "$1,000", "2.5", "2,50 €", "1k", "1.5mn", "5%", "(1,000)" below zero) in column c's
    stored units, exactly; none if it isn't one, if it can be read two ways, or if it has more places than the column keeps (2.5
    on a whole-number column: not rounded behind their back)."""
    var t = word
    var less = False
    if t.startswith("(") and t.endswith(")") and t.byte_length() > 2:
        var inner = String(t[byte = 1 : t.byte_length() - 1])  # (ascii: the brackets)
        t = inner^
        less = True
    var signs = 0
    var minus = 0
    while True:  # (what stands before the digits, each once)
        var before = first(t)
        if (before == "-" or before == "−" or before == "+") and minus == 0 and not less:
            minus = 1
            less = before != "+"
        elif is_sign(before) and signs == 0:
            signs = 1
        else:
            break
        var rest = String(t[byte = before.byte_length() :])  # (a whole character)
        t = rest^
    var end = 0  # … and what stands after them: a sign and a unit, in either order
    var at = 0
    for b in t.as_bytes():
        at += 1
        if b >= UInt8(48) and b <= UInt8(57):
            end = at
    var unit = String(t[byte=end:])  # (ascii: after a digit)
    var number = String(t[byte=:end])  # (ascii: after a digit)
    if signs == 0 and unit != "" and (is_sign(first(unit)) or is_sign(last(unit))):
        var one = first(unit) if is_sign(first(unit)) else last(unit)
        var rest = String(unit.replace(one, ""))
        unit = rest^
    var moved = 0
    if unit != "":
        moved = unit_places(unit)
        if moved == NO_UNIT:
            return None
    var plain = plain_number(number)
    if not plain:
        return None
    var bare = 0.0
    try:
        bare = atof(plain.value())
    except:
        return None
    var shift = (sheet.scale(c) if sheet.kind(c) == DECIMAL else 0) + moved
    var parts = plain.value().split(".")
    var digits = String(parts[0])
    if len(parts) == 2:
        digits += String(parts[1])
        shift -= parts[1].byte_length()
    while shift < 0:  # (a place the column hasn't: fine while it is 0)
        if not digits.endswith("0"):
            return None
        var rest = String(digits[byte = : digits.byte_length() - 1])  # (ascii: digits)
        digits = rest^
        shift += 1
    var rest = String(digits.lstrip("0"))
    digits = rest^
    if digits == "":
        return Amount(0, bare, moved)
    if digits.byte_length() + shift > 18:  # (past what a column holds)
        return None
    var v = 0
    for d in digits.as_bytes():
        v = v * 10 + Int(d) - 48
    for _ in range(shift):
        v *= 10
    return Amount(-v if less else v, bare, moved)


def is_group(w: String) -> Bool:
    """Three digits that can go on a number written with spaces: "000", "000,50", "000€"."""
    var n = 0
    for ch in w.codepoint_slices():
        if not is_digit(String(ch)):
            break
        n += 1
    return n == 3 and is_numberlike(w)


def takes_groups(number: String) -> Bool:
    """Whether a number so far can have thousands after a space: "1", "€12", "1 000"; not "2025", "1,000" or "5k"."""
    var digits = String(number.lstrip("-+($"))
    for sign in ["−", "€", "£", "₹"]:
        var rest = String(digits.replace(sign, ""))
        digits = rest^
    var groups = digits.split(" ")
    for k in range(len(groups)):
        for ch in groups[k].codepoint_slices():
            if not is_digit(String(ch)):
                return False
        var n = groups[k].byte_length()
        if n != 3 and not (k == 0 and 0 < n < 3):
            return False
    return True


def spoils(w: List[String], i: Int) -> Bool:
    """Whether the words at i, right after a number, make it another one that we can't tell: a second number ("1 00", "5 - 10",
    "1, 000"), a unit we don't know or a second one ("2 dozen", "5k million"), "and a half"."""
    if i >= len(w):
        return False
    var one = w[i]
    if is_numberlike(one) or unit_places(one) != NO_UNIT or is_other_unit(one):
        return True
    if joined(w, i, 3) == "and a half" or joined(w, i, 2) == "per mille":
        return True
    if i + 1 == len(w) or not is_numberlike(w[i + 1]):
        return False
    if one == "and":
        var zeros = w[i + 1]
        return first(zeros) == "0" and zeros.byte_length() > 1 and is_group(zeros)
    for ch in one.codepoint_slices():  # ("-", "/", "x": what joins two numbers)
        if not (String(ch) in "-–—−/*×x+^:~"):
            return one == "to" or one == "or" or one == "point"
    return True


def amount_at(w: List[String], i: Int, sheet: Sheet, c: Int, mut took: Int) -> Optional[Amount]:
    """The number at word i, whose currency sign and unit may be words of their own ("€ 1,000", "1,000 €", "50 %", "2 million"), as
    may its thousands ("1 000 000"); took: how many words it is. None when it isn't one number for certain."""
    var at = i
    var sign = at < len(w) and is_sign(w[at])
    if sign:
        at += 1
    took = at - i
    if at >= len(w) or not is_numberlike(w[at]):
        return None
    var number = w[at]
    at += 1
    while at < len(w) and is_group(w[at]) and takes_groups(number):
        number += " " + w[at]
        at += 1
    var unit = False
    while at < len(w):
        if not sign and is_sign(w[at]):
            sign = True
        elif not unit and unit_places(w[at]) != NO_UNIT:
            unit = True
            number += w[at]
        elif not unit and joined(w, at, 2) == "per cent":
            unit = True
            number += "%"
            at += 1
        else:
            break
        at += 1
    took = at - i
    if spoils(w, at):
        return None
    return amount_of(number, sheet, c)


def typed_amount(text: String, sheet: Sheet, c: Int) -> Optional[Int]:
    """A field that holds one amount and nothing else, read as the Ask field reads it in a phrase; none when it isn't one."""
    var w = words_of(text)
    var took = 0
    var v = amount_at(w, 0, sheet, c, took)
    if not v or took != len(w):
        return None
    return v.value().value


def is_comparison(w: String) -> Bool:
    return w == "over" or w == "above" or w == "under" or w == "below" or w == "between" or w == ">" or w == "<" or w == ">=" or w == "<="


def one_unit_for_both(lo: Amount, hi: Amount) -> Bool:
    """ "between 1 and 2 million", "between 5 and 10 %": the one unit is probably both numbers', and we can't tell; "between 500
    and 2k" can only be 500."""
    return (lo.unit == 0) != (hi.unit == 0) and lo.bare <= hi.bare


def number_condition(mut spec: SheetObject, sheet: Sheet, c: Int, w: List[String], i: Int) -> Int:
    """ "over 1,000", "more than 5", "under 500", "between 100 and 200" at word i, on number column c: how many words it
    took (0: none there)."""
    if i >= len(w):
        return 0
    var one = w[i]
    var two = joined(w, i, 2)
    var over = one == "over" or one == "above" or one == ">" or two == "more than" or two == "greater than" or two == "at least" or one == ">="
    var under = one == "under" or one == "below" or one == "<" or two == "less than" or two == "at most" or one == "<="
    var skip = 2 if (two == "more than" or two == "greater than" or two == "less than" or two == "at least" or two == "at most") else 1
    if over or under:
        var took = 0
        var v = amount_at(w, i + skip, sheet, c, took)
        if not v:
            return 0
        var inclusive = two == "at least" or two == "at most" or one == ">=" or one == "<="
        spec.num_col = c
        spec.num_op = (NUM_AT_LEAST if inclusive else NUM_OVER) if over else (NUM_AT_MOST if inclusive else NUM_UNDER)
        if over:
            spec.num_lo = v.value().value
        else:
            spec.num_hi = v.value().value
        return skip + took
    if one == "between":
        var first_took = 0
        var then_took = 0
        var lo = amount_at(w, i + 1, sheet, c, first_took)
        var and_at = i + 1 + first_took
        var hi = Optional[Amount](None)
        if joined(w, and_at, 1) == "and":
            hi = amount_at(w, and_at + 1, sheet, c, then_took)
        if Bool(lo) and Bool(hi) and not one_unit_for_both(lo.value(), hi.value()):
            spec.num_col = c
            spec.num_op = NUM_BETWEEN
            spec.num_lo = min(lo.value().value, hi.value().value)
            spec.num_hi = max(lo.value().value, hi.value().value)
            return 2 + first_took + then_took
    return 0


def date_part(w: String) -> Int:
    """ "month", "monthly", "quarter", "weekday", "day of week" words → PART_*; 0 if it isn't one."""
    if w == "month" or w == "months" or w == "monthly":
        return PART_MONTH
    if w == "quarter" or w == "quarters" or w == "quarterly":
        return PART_QUARTER
    if w == "weekday" or w == "weekdays" or w == "dow":
        return PART_WEEKDAY
    return 0


def joined(words: List[String], at: Int, n: Int) -> String:
    """Words at … at+n-1 with single spaces ("" past the end)."""
    if at + n > len(words):
        return ""
    var out = words[at]
    for k in range(at + 1, at + n):
        out += " " + words[k]
    return out


def number_word(w: String) -> Int:
    """ "3" or "three" → 3; -1 if it isn't one."""
    var names = materialize[NUMBERS]()
    for k in range(len(names)):
        if names[k] == w:
            return k
    try:
        var n = Int(w)
        return n if 0 < n <= 1000 else -1
    except:
        return -1


def mark(mut said: AskResult, slot: Int):
    for s in said.changed:
        if s == slot:
            return
    said.changed.append(slot)


def table_word(mut spec: SheetObject, sheet: Sheet, w: List[String], i: Int, mut said: AskResult) -> Tuple[Int, String]:
    """The table's own words at word i (they come before the spec's, so a column called Total or a value called Line
    is that column or value): "by <text column>", a number column, a Yes/No column (or "un…"/"not …" it), a text
    column's value. Returns (words taken, what it understood); (0, "") when none."""
    var took = 0
    var what = String("")
    var one = w[i]
    # the table's words: "by <text column>", a number column, a Yes/No column, a text column's value
    var by = one == "by" and i + 1 < len(w)
    var at = i + 1 if by else i
    var matched = False
    for n in [3, 2, 1]:
        if matched:
            break
        var name = joined(w, at, n)
        if name == "":
            continue
        for c in text_columns(sheet):
            if sheet.name(c).lower() == name:
                spec.group = c
                spec.part = PART_NONE
                if spec.only_col == c:
                    spec.only_col = -1
                took = (1 if by else 0) + n
                what = "by " + sheet.name(c)
                mark(said, SLOT_GROUP)
                matched = True
                break
        if matched or by:
            continue
        for c in number_columns(sheet):
            if sheet.name(c).lower() == name:
                var cmp = number_condition(spec, sheet, c, w, at + n)  # ("qty over 2": the column is the condition's, not the value)
                if cmp > 0:
                    took = n + cmp
                    what = number_words(spec, sheet)
                    matched = True
                    break
                if at + n < len(w) and is_comparison(w[at + n]):  # ("qty under 2.5" on whole numbers: the whole condition is skipped)
                    took = min(n + (3 if at + n + 1 < len(w) and is_sign(w[at + n + 1]) else 2), len(w) - at)
                    what = ""
                    matched = True
                    break
                spec.value = c
                if spec.combine == COMBINE_COUNT:
                    spec.combine = COMBINE_SUM
                    mark(said, SLOT_COMBINE)
                took = n
                what = sheet.name(c)
                mark(said, SLOT_VALUE)
                matched = True
                break
        if matched:
            continue
        for c in range(sheet.stored()):
            if sheet.kind(c) != BOOL:
                continue
            var b = sheet.name(c).lower()
            var code = -1
            if name == b:
                code = 1
            elif name == "un" + b or name == "not " + b or name == "non " + b or name == "non-" + b:
                code = 0
            if code >= 0:
                spec.only_col = c
                spec.only_code = code
                took = n
                what = ("" if code == 1 else "not ") + sheet.name(c)
                mark(said, SLOT_FILTER)
                matched = True
                break
        if matched:
            continue
        for c in text_columns(sheet):
            if c == spec.group or sheet.word_count(c) > FILTER_WORDS * 20:
                continue
            for code in range(sheet.word_count(c)):
                if sheet.text_of(c, Int64(code)).lower() == name:
                    spec.only_col = c
                    spec.only_code = code
                    took = n
                    what = "only " + sheet.text_of(c, Int64(code))
                    mark(said, SLOT_FILTER)
                    matched = True
                    break
            if matched:
                break
    return (took, what)


def ask(mut obj: SheetObject, sheet: Sheet, phrase: String) -> AskResult:
    """The phrase into the chart's spec. Longest matches first, so "largest first" is one setting and "not paid" one
    filter; a column's name can be several words."""
    var said = AskResult(List[String](), List[String](), List[Int]())
    var w = words_of(phrase)
    var spec = obj.copy()
    var i = 0
    var top_said = False
    var number_said = False
    var order_said = False
    while i < len(w):
        var took = 0
        var what = String("")
        var one = w[i]
        var two = joined(w, i, 2)
        var three = joined(w, i, 3)
        var before_num = (spec.num_col, spec.num_op, spec.num_lo, spec.num_hi)
        var table = table_word(spec, sheet, w, i, said)
        var cmp = number_condition(spec, sheet, spec.value, w, i) if table[0] == 0 else 0  # ("over 1,000": on the chart's value)
        if table[0] > 0 and spec.num_op != 0 and table[1] == number_words(spec, sheet):
            cmp = table[0]  # ("qty under 3": a condition on its own column counts as the phrase's one too)
            table = (0, String(""))
        if cmp > 0 and number_said:  # (one number condition a chart: a second in the same phrase is skipped, said so)
            spec.num_col = before_num[0]
            spec.num_op = before_num[1]
            spec.num_lo = before_num[2]
            spec.num_hi = before_num[3]
            for k in range(cmp):
                said.skipped.append(w[i + k])
            i += cmp
            continue
        if cmp > 0:
            number_said = True
        if table[0] > 0 and table[1] == "":  # (words it recognised but couldn't use: said as skipped)
            for k in range(table[0]):
                said.skipped.append(w[i + k])
            i += table[0]
            continue
        if table[0] > 0:
            took = table[0]
            what = table[1]
        elif cmp > 0:
            took = cmp
            what = number_words(spec, sheet)
        # the spec's own words
        elif (three == "as in the" and joined(w, i, 4) == "as in the table") or three == "in data order" or two == "data order" or one == "unsorted":
            spec.order = ORDER_TABLE
            took = 4 if three == "as in the" else (3 if three == "in data order" else (2 if two == "data order" else 1))
            what = "in data order"
            order_said = True
            mark(said, SLOT_ORDER)
        elif two == "largest first" or two == "biggest first" or two == "highest first" or two == "most first" or one == "descending" or one == "largest" or one == "biggest" or one == "highest":
            spec.order = ORDER_LARGEST
            took = 2 if two.endswith("first") else 1
            what = "largest first"
            order_said = True
            mark(said, SLOT_ORDER)
        elif two == "smallest first" or two == "lowest first" or two == "least first" or one == "ascending" or one == "smallest" or one == "lowest":
            spec.order = ORDER_SMALLEST
            took = 2 if two.endswith("first") else 1
            what = "smallest first"
            order_said = True
            mark(said, SLOT_ORDER)
        elif three == "a to z" or one == "a-z" or one == "alphabetical" or one == "alphabetically" or two == "by name":
            spec.order = ORDER_AZ
            took = 3 if three == "a to z" else (2 if two == "by name" else 1)
            what = "A to Z"
            order_said = True
            mark(said, SLOT_ORDER)
        elif (one == "top" or one == "bottom" or one == "first" or one == "last") and i + 1 < len(w) and number_word(w[i + 1]) > 0:
            spec.top = number_word(w[i + 1])
            if one == "bottom" or one == "last":
                spec.order = ORDER_SMALLEST
                mark(said, SLOT_ORDER)
            elif not order_said and spec.order == ORDER_TABLE:
                spec.order = ORDER_LARGEST
                mark(said, SLOT_ORDER)
            took = 2
            what = one + " " + String(spec.top)
            top_said = True
            mark(said, SLOT_TOP)
        elif two == "all groups" or (one == "every" and i + 1 < len(w) and w[i + 1] == sheet.name(spec.group).lower()) or two == "no limit":
            spec.top = 0
            took = 2
            what = "every " + sheet.name(spec.group)
            mark(said, SLOT_TOP)
        elif two == "every row" or two == "all rows" or one == "everything" or two == "no filter" or one == "unfiltered":
            spec.only_col = -1
            spec.num_op = NUM_ANY
            spec.num_col = -1
            took = 1 if one == "everything" or one == "unfiltered" else 2
            what = "every row"
            mark(said, SLOT_FILTER)
        elif one == "sum" or one == "total" or one == "totals":
            spec.combine = COMBINE_SUM
            took = 1
            what = "sum"
            mark(said, SLOT_COMBINE)
        elif one == "average" or one == "avg" or one == "mean":
            spec.combine = COMBINE_AVERAGE
            took = 1
            what = "average"
            mark(said, SLOT_COMBINE)
        elif one == "median" or one == "middle":
            spec.combine = COMBINE_MEDIAN
            took = 1
            what = "median"
        elif one == "p90" or two == "90th percentile":
            spec.combine = COMBINE_P90
            took = 2 if two == "90th percentile" else 1
            what = "p90"
        elif one == "count" or two == "how many" or two == "number of" or one == "rows":
            spec.combine = COMBINE_COUNT
            took = 2 if two == "how many" or two == "number of" else 1
            what = "count"
            mark(said, SLOT_COMBINE)
        elif date_part(one) > 0 or ((one == "by" or one == "every") and i + 1 < len(w) and date_part(w[i + 1]) > 0):
            var by = 0 if date_part(one) > 0 else 1  # ("every month": by month, and every one of them: a date chart's own Top word)
            var part = date_part(w[i + by])
            var dc = -1
            var named = 0
            if i + by + 2 < len(w) and w[i + by + 1] == "of":  # ("by month of day": the date column named)
                for c in date_columns(sheet):
                    if sheet.name(c).lower() == w[i + by + 2]:
                        dc = c
                        named = 2
            if dc < 0:
                dc = spec.group if spec.part != PART_NONE else (date_columns(sheet)[0] if len(date_columns(sheet)) > 0 else -1)
            if dc >= 0:
                spec.group = dc
                spec.part = part
                if one == "every":
                    spec.top = 0
                    mark(said, SLOT_TOP)
                if spec.order == ORDER_AZ:
                    spec.order = ORDER_TABLE
                took = by + 1 + named
                what = ("every " if one == "every" else "by ") + part_text(part, dc, sheet)  # (as the sentence says it)
        elif one == "line" or one == "lines" or two == "line chart":
            spec.style = CHART_LINE
            took = 2 if two == "line chart" else 1
            what = "a line"
            mark(said, SLOT_MARK)
        elif one == "bars" or one == "bar" or two == "bar chart":
            spec.style = CHART_BAR
            took = 2 if two == "bar chart" else 1
            what = "bars"
            mark(said, SLOT_MARK)
        if took > 0:
            said.understood.append(what)
            i += took
            continue
        var quiet = False
        for q in materialize[QUIET]():
            if q == one:
                quiet = True
        if not quiet:
            said.skipped.append(w[i])
        i += 1
    said.changed = List[Int]()  # (the words that changed: the sentence before and after, slot by slot)
    for slot in range(SLOTS):
        if slot_text(spec, sheet, slot) != slot_text(obj, sheet, slot):
            said.changed.append(slot)
    if len(said.changed) > 0:
        spec.selected = -1
        obj = spec^
    return said^


def metres_or_millions(words: List[String]) -> String:
    """How to write a "2 m" among the words that weren't understood: "“2” or “2 million”"; "": there is none."""
    for k in range(len(words)):
        var n = words[k - 1] if words[k] == "m" and k > 0 else String("")
        if words[k].endswith("m") and words[k] != "m":
            n = String(words[k][byte = : words[k].byte_length() - 1])  # (ascii: the m)
        var digits = String(n[byte = first(n).byte_length() :]) if is_sign(first(n)) else n  # (a whole character)
        if digits != "" and is_digit(first(digits)) and plain_number(digits):
            return "“" + n + "” or “" + n + " million”"
    return ""


def ask_reply(said: AskResult) -> String:
    """What the field says back: "Took top 3 · not paid · a line" (and "skipped …"), or that it understood nothing."""
    var write = metres_or_millions(said.skipped)
    if len(said.understood) == 0 and write != "":
        return "Didn't understand that: write " + write
    if len(said.understood) == 0:
        return "Didn't understand that: try “top 3, largest first, as a line” or a column's name"
    var out = String("Took " if len(said.changed) > 0 else "Already so: ")
    for k in range(len(said.understood)):
        out += (" · " if k > 0 else "") + said.understood[k]
    if len(said.skipped) > 0:
        out += "; skipped "
        for k in range(len(said.skipped)):
            out += (", " if k > 0 else "") + "“" + said.skipped[k] + "”"
        if write != "":
            out += ": write " + write
    return out
