# mojoui.utf8 (goal 72 review, D-7279): a cut to a byte size never ends in the middle of a character.
#   pixi run mojo build -I . -I vendor tests/test_utf8.mojo -o build/test_utf8 && build/test_utf8
from std.testing import assert_equal, assert_true
from mojoui.utf8 import head, boundary, tail, first, capital, same_at


def main() raises:
    assert_equal(head("hello", 3), "hel")
    assert_equal(head("hello", 9), "hello")
    assert_equal(head("héllo", 1), "h")
    assert_equal(head("héllo", 2), "h")  # the é takes bytes 1 and 2: cut after the h
    assert_equal(head("héllo", 3), "hé")
    assert_equal(head("日本語", 4), "日")  # three bytes each
    assert_equal(head("日本語", 6), "日本")
    assert_equal(head("a😀b", 4), "a")  # the emoji takes four bytes, 1..4
    assert_equal(head("a😀b", 5), "a😀")
    assert_equal(head("é", 1), "")
    assert_equal(head("abc", 0), "")
    assert_equal(boundary("héllo", 2), 1)
    assert_equal(tail("hello", 3), "llo")
    assert_equal(tail("héllo", 4), "llo")  # the é's second byte would be the first: it stays out
    assert_equal(tail("héllo", 5), "éllo")
    assert_equal(tail("日本語", 4), "語")
    assert_equal(tail("abc", 0), "")
    for w in ["a", "é", "日", "😀", ""]:
        assert_equal(first(w + "bc") if w != "" else first(w), w)
    assert_equal(first("a😀é", 1) + first("a😀é", 5) + first("a😀é", 7), "😀é")
    assert_equal(first("abc", -1) + first("abc", -5) + first("abc", 3) + first("abc", 9), "", "no character there")
    assert_equal(head("é", 1) + head("é", -3), "")
    assert_equal(capital("median amount"), "Median amount")
    assert_equal(capital("élan, état"), "Élan, état")
    assert_equal(capital("日本"), "日本")
    assert_equal(capital("é"), "É")
    assert_equal(capital(""), "")
    var text = String("café, NAÏVE 😀 Linked")
    var found = List[Int]()
    for at in range(-2, text.byte_length() + 2):  # (every byte, the middle of each character too)
        if same_at(text, at, "LINKED", any_case=True):
            found.append(at)
        assert_true(not same_at(text, at, "LINKED"), "case counts")
    assert_equal(len(found), 1)
    assert_equal(String(text[byte = found[0] :]), "Linked")
    assert_true(same_at(text, 3, "é") and same_at(text, 3, "") and not same_at(text, 4, "é") and not same_at("@", 0, "`", any_case=True))
    print("utf8: ok")
