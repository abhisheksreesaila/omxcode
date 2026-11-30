# mojoui.applevision (goal 101): the words in a picture, read on this Mac by Apple's Vision framework (bridge module `vision`),
# so an app can find a screenshot by what it says (mojoui.picturetext keeps what was read). On-device, no permission.
#
#   vision_why()                       "" when it can run here, else why not
#   var s = picture_text("/path/shot.png")   # a SwiftStream: FINAL the lines of text found ("" none), ERROR why
# Linux and Macs without the bridge: vision_why says why; the stream ends at once with nothing.

from mojoui.swiftbridge import swift_why, swift_call, swift_has, SwiftStream


def vision_why() -> String:
    var bridge = swift_why()
    if bridge != "":
        return "text in pictures: " + bridge
    if not swift_has("omx_picture_text"):
        return "this build's Swift bridge has no Vision module (add `vision` to examples/<app>/swift)"
    return ""


def picture_text(path: String) -> SwiftStream:
    var p = path
    var h = swift_call("omx_picture_text", Int(p.unsafe_ptr()), p.byte_length())
    _ = p.byte_length()
    return SwiftStream(h)
