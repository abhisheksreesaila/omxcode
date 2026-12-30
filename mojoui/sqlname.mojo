# mojoui.sqlname: a card's name as SQL reads it (no omxcore, so code that only names tables, like mojoui.links, can use it
# where the engine isn't linked). mojoui.tablecard re-exports it.


def sql_name(name: String) -> String:
    """A table's name as SQL reads it: the last part after " · " (a card titled "warehouse.mp4 · detections" is
    `detections`), lower case, every run of other characters one "_"; "t" + it when it starts with a digit."""
    var base = name
    var dot = name.rfind(" · ").or_else(-1)
    if dot >= 0:
        base = String(name[byte = dot + len(String(" · ").as_bytes()) :])
    var out = String()
    var gap = False
    for b in base.lower().as_bytes():
        var ok = (b >= UInt8(97) and b <= UInt8(122)) or (b >= UInt8(48) and b <= UInt8(57))
        if ok:
            if gap and out.byte_length() > 0:
                out += "_"
            out += chr(Int(b))
            gap = False
        else:
            gap = True
    if out.byte_length() == 0:
        return String("t")
    var first = out.as_bytes()[0]
    if first >= UInt8(48) and first <= UInt8(57):
        return "t" + out
    return out^


def quote_ident(name: String) -> String:
    """An identifier as SQL reads it whatever it holds: in double quotes, a quote inside doubled ("Ship ID", "Weight (kg)",
    "a""b"). omxcore and DuckDB both read it so; every table and column a link writes into SQL goes through it (D-1340)."""
    return '"' + name.replace('"', '""') + '"'


def column_ref(table: String, column: String) -> String:
    """table.column, both quoted: `"orders"."Ship ID"`."""
    return quote_ident(table) + "." + quote_ident(column)


def read_only_sql_refusal(text: String) -> String:
    """In OMX_SERVER=1 mode, require every single SQL statement handed to omxcore.sql() to begin with SELECT or WITH
    (skipping leading whitespace, `--` line comments, `/* ... */` block comments, and leading `(`). Fails closed on
    unclosed block comments. Enforced at BOTH query_table() and run_script() boundaries so parser differentials in
    multi-statement scripts can never reach COPY (...) TO or DDL/DML statements."""
    from mojoui.shared import environment
    if environment("OMX_SERVER") != "1":
        return ""
    var b = text.as_bytes()
    var n = len(b)
    var i = 0
    while i < n:
        var c = Int(b[i])
        if c == 32 or c == 9 or c == 10 or c == 13 or c == 40:  # whitespace or '('
            i += 1
        elif c == 45 and i + 1 < n and Int(b[i + 1]) == 45:  # -- line comment
            i += 2
            while i < n and Int(b[i]) != 10:
                i += 1
        elif c == 47 and i + 1 < n and Int(b[i + 1]) == 42:  # /* block comment */
            i += 2
            var closed = False
            while i + 1 < n:
                if Int(b[i]) == 42 and Int(b[i + 1]) == 47:
                    i += 2
                    closed = True
                    break
                i += 1
            if not closed:
                return "This server allows read-only SELECT / WITH queries only"
        else:
            break
    var word = String("")
    while i < n:
        var c = Int(b[i])
        if (c >= 65 and c <= 90) or (c >= 97 and c <= 122) or (c >= 48 and c <= 57) or c == 95:
            word += chr(c - 32 if (c >= 97 and c <= 122) else c)
            i += 1
        else:
            break
    if word != "SELECT" and word != "WITH":
        return "This server allows read-only SELECT / WITH queries only"
    return ""
