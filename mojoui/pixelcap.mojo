"""How big a decoded picture may be (goal 106 C7, review: a pixel bomb). A file of a few kilobytes can declare 65535 ×
65535 pixels; decoding it would ask for w × h × 4 bytes (17 GB). Every decode path (mojoui.pngread, mojoui.video's
ffprobe and AVFoundation paths, mojoui.avmedia's ImageIO stills) checks the declared size here before it allocates."""

comptime MAX_SIDE = 16_384  # pixels on either side at most
comptime MAX_PIXELS = 16_777_216  # width × height at most (64 MB of RGBA)


def pixels_problem(width: Int, height: Int) -> String:
    """Why a picture of this size isn't decoded ("" when it may be)."""
    if width <= 0 or height <= 0:
        return "no picture size (" + String(width) + " × " + String(height) + ")"
    if width > MAX_SIDE or height > MAX_SIDE or width * height > MAX_PIXELS:
        return ("too many pixels: " + String(width) + " × " + String(height) + " (at most " + String(MAX_SIDE)
                + " a side and " + String(MAX_PIXELS) + " in all)")
    return ""


def check_pixels(width: Int, height: Int, what: String) raises:
    """Raises (with pixels_problem's reason) when a picture of this size mustn't be decoded."""
    var why = pixels_problem(width, height)
    if why != "":
        raise Error(what + ": " + why)
