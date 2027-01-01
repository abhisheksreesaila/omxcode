# mojoui.gtkcss: a theme's GTK stylesheet for a GTK older than the themes are written for.
#
# Themes are written once, for a GTK with CSS variables (4.16) and a libadwaita with AdwToggleGroup (1.7). Ubuntu 24.04
# and Fedora 40 have GTK 4.14 and libadwaita 1.5: there `:root { --accent-… }` is a parse error, so native controls
# stayed the system's blue, and no `toggle-group` exists, so a segmented control (linked toggle buttons there) showed
# no chosen option (D-12635). The host passes every theme's sheet through here as it loads it; on a newer GTK the
# sheet is left as it is.

comptime VARIABLES_SINCE = 16  # (GTK 4.16: custom properties and :root)
comptime SEGMENTS = "mui-segments"  # the class of a segmented control built of toggle buttons (mojoui.hosts.gtk)


def for_this_gtk(sheet: String, minor: Int, toggle_groups: Bool) -> String:
    """`sheet` as GTK 4.`minor` reads it, with or without AdwToggleGroup: the rules for `toggle-group > toggle` style the
    toggle buttons that stand in for it, and the accent's variables become the named colours libadwaita read before."""
    var out = sheet
    if not toggle_groups:
        out = out.replace("toggle-group > toggle", "box." + SEGMENTS + " > button.toggle").replace("toggle-group", "box." + SEGMENTS)
    if minor < VARIABLES_SINCE:
        out = named_colours(out)
    return out


def named_colours(sheet: String) -> String:
    """Every `--name-of-it: value;` in `sheet` as GTK's older `@define-color name_of_it value;`, the :root blocks that
    held them gone. (A variable set inside another rule is the theme's own accent once more: a named colour has no scope,
    so it is only taken out.)"""
    var out = String("")
    var colours = String("")
    var first = True
    for part in sheet.replace("var(--accent-bg-color)", "@accent_bg_color").replace("var(--accent-color)", "@accent_color").replace("var(--accent-fg-color)", "@accent_fg_color").split(":root {"):
        var rest = String(part)
        if not first:
            var end = rest.find("}").or_else(-1)
            if end < 0:
                out += ":root {" + rest
                continue
            for piece in String(rest[byte=:end]).split(";"):
                var line = String(String(piece).strip())
                var colon = line.find(":").or_else(-1)
                if line.startswith("--") and colon > 2:
                    colours += "@define-color " + String(line[byte=2:colon]).replace("-", "_") + " " + String(String(line[byte=colon + 1:]).strip()) + ";\n"
            var after = String(rest[byte=end + 1:])
            rest = after^
        first = False
        out += rest
    while True:  # (`window.x { …; --accent-fg-color: #000; }`)
        var at = out.find("--accent-").or_else(-1)
        if at < 0:
            break
        var end = out.find(";", at).or_else(-1)
        if end < 0:
            break
        out = String(out[byte=:at]) + String(out[byte=end + 1:])
    return colours + out
