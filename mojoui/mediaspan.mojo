# mojoui.mediaspan: a part of a media file, written as one path: "file_000.mp4#t=10.9,21.6" (the W3C's media fragment, as a
# browser takes it). A LeRobot dataset keeps many episodes in one video file: an episode's cell in a table names its part, and
# VideoSource (so every player, analysis and export over it) opens that part as a video of its own, from 0 to its length.
#
#   var s = media_span("a/file_000.mp4#t=10.9,21.6")     # s.file "a/file_000.mp4", s.start 10.9, s.end 21.6; s.whole() False
#   media_span("a/clip.mp4").file                         # any path: itself, whole
#   with_span("a/file_000.mp4", 10.9, 21.6)               # the path back (microseconds, no zeros at the end)

from mojoui import libc

comptime SPAN_MARK = "#t="
comptime LAST_S = 1e9  # a time past this is no video's
# What a part may be read as (ffmpeg's -format_whitelist): containers that hold their own pictures. A playlist (HLS, ffconcat)
# named .mp4 would make ffmpeg open the other files and addresses it lists.
comptime PART_FORMATS = "mov,mp4,m4a,3gp,3g2,mj2,matroska,webm"
# … and a whole file: those, the older containers a person may have, and pictures. Never a list of other files (concat, hls, dash,
# imf), a picture that may name others (svg), a script (avisynth), or image2, which takes a name like "a%03d.ppm" for a pattern and
# reads the files it matches: what a file is called says nothing of what is in it.
comptime FILE_FORMATS = PART_FORMATS + (",avi,ogg,flv,asf,mxf,mpeg,mpegts,mpegvideo,h264,hevc,mjpeg,gif,apng,png_pipe,jpeg_pipe,webp_pipe,webp_anim,"
                                        "gif_pipe,bmp_pipe,tiff_pipe,jpegxl_pipe,jpegxl_anim,qoi_pipe")


def _picture(file: String) -> String:
    """The demuxer that reads the picture a file begins as ("": none of these). By its first bytes: ffmpeg would choose image2 by the name."""
    var b = List[UInt8](length=12, fill=0)
    var fd = libc.open_read(file, waits=False)
    if fd < 0:
        return ""
    var n = libc.read_fd(fd, Int(b.unsafe_ptr()), 12)
    _ = libc.close(fd)
    if n < 12:
        return ""
    if b[0] == 0xFF and b[1] == 0xD8 and b[2] == 0xFF:
        return "jpeg_pipe"
    if b[0] == 0x89 and b[1] == 0x50 and b[2] == 0x4E and b[3] == 0x47:
        return "png_pipe"
    if b[0] == 0x52 and b[1] == 0x49 and b[2] == 0x46 and b[3] == 0x46 and b[8] == 0x57 and b[9] == 0x45 and b[10] == 0x42 and b[11] == 0x50:  # RIFF…WEBP
        return "webp_pipe"
    if b[0] == 0x42 and b[1] == 0x4D:  # BM
        return "bmp_pipe"
    if b[0] == 0x47 and b[1] == 0x49 and b[2] == 0x46 and b[3] == 0x38:  # GIF8
        return "gif"
    return ""


def reads_as(span: MediaSpan) -> String:
    """ffmpeg's (and ffprobe's) words for a file on this machine, before its -i: what it may be, and nothing beyond itself is opened. A
    JPEG, and a picture whose name could be a pattern ("a%03d.png", "b*.webp"), is told what it is, so it's read as that one file."""
    if not span.whole():
        return "-protocol_whitelist file -format_whitelist " + PART_FORMATS + " "
    var pattern = False
    for c in ["%", "*", "?", "[", "{"]:
        pattern = pattern or span.file.find(c).or_else(-1) >= 0
    var kind = _picture(span.file)
    return "-protocol_whitelist file -format_whitelist " + FILE_FORMATS + " " + ("-f " + kind + " " if kind != "" and (pattern or kind == "jpeg_pipe") else "")


@fieldwise_init
struct MediaSpan(Copyable, Movable, ImplicitlyCopyable):
    var file: String
    var start: Float64  # seconds
    var end: Float64  # seconds; -1: to the file's end

    def whole(self) -> Bool:
        return self.start == 0.0 and self.end < 0


def media_span(path: String) -> MediaSpan:
    """The file a path names, and which part of it. Only a name that ends in "#t=<seconds>[,<seconds>]", in order, is a
    part; anything else is a file's own name, whole."""
    var at = path.rfind(SPAN_MARK).or_else(-1)
    if at <= 0:
        return MediaSpan(path, 0.0, -1.0)
    var words = String(path[byte = at + SPAN_MARK.byte_length() :]).split(",")
    try:
        if len(words) == 1 or len(words) == 2:
            var start = Float64(String(words[0]))
            var end = Float64(String(words[1])) if len(words) == 2 else -1.0
            if start >= 0.0 and start < LAST_S and (len(words) == 1 or (end > start and end < LAST_S)):
                return MediaSpan(String(path[byte=:at]), start, end)
    except:
        pass
    return MediaSpan(path, 0.0, -1.0)


def _seconds(v: Float64) -> String:
    """v in microseconds, as a plain decimal: "10.866667", "11.4", "0"."""
    var us = Int(v * 1e6 + 0.5)
    var out = String(us // 1_000_000)
    var part = us % 1_000_000
    if part == 0:
        return out
    var digits = String(1_000_000 + part)
    return out + "." + String(String(digits[byte=1:]).rstrip("0"))  # (ascii: digits)


def with_span(file: String, start: Float64, end: Float64) -> String:
    """The path of a part; the file's own when the times are no part (backwards, past LAST_S, not numbers)."""
    if not (0.0 <= start < end < LAST_S):
        return file
    return file + SPAN_MARK + _seconds(start) + "," + _seconds(end)
