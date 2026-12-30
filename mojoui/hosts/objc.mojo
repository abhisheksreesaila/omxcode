# Tiny Objective-C runtime helpers, so Mojo can drive AppKit and UIKit directly.
#
# Every Apple UI call is a message: objc_msgSend(object, selector, args...).
# Mojo can't declare one C symbol with several signatures in a module, so we
# look objc_msgSend's address up (once per process: msg_send_addr) and cast it to the exact C
# signature of that call: msg(button, "setTag:", 42), msg[Float64](view, "alpha").
#
# Apple Silicon only (arm64). There, a CGRect/NSRect (or edge insets) passed by
# value travels in four float registers, exactly like four Float64 arguments,
# so we pass rects as x, y, width, height. That would be wrong on Intel Macs.
#
# Pass Objective-C BOOLs as Int 1 or 0, not Mojo Bool, so the whole register is set.

from std.ffi import external_call
from std.memory import Pointer
from std.memory.alloc import alloc, unsafe_alloc, Layout
from mojoui.shared import get_shared, cas_shared, at

comptime RTLD_DEFAULT = -2  # Apple's "search every loaded library" handle
comptime SLOT_OBJC_FAST = 271  # mojoui.shared slot: immutable _ObjcFast cache (objc_msgSend + hot NSString/NSData/AutoLayout selectors)


struct _ObjcFast(Movable):
    var send_addr: Int
    var cls_nsstring: Int
    var cls_nsdata: Int
    var sel_alloc: Int
    var sel_init_utf8: Int
    var sel_autorelease: Int
    var sel_utf8: Int
    var sel_data_bytes: Int
    var sel_constraint_eq: Int
    var sel_set_active: Int

    def __init__(out self):
        var fn_name = String("objc_msgSend")
        self.send_addr = external_call["dlsym", Int](RTLD_DEFAULT, fn_name.as_c_string_span())
        self.cls_nsstring = cls("NSString")
        self.cls_nsdata = cls("NSData")
        self.sel_alloc = sel("alloc")
        self.sel_init_utf8 = sel("initWithBytes:length:encoding:")
        self.sel_autorelease = sel("autorelease")
        self.sel_utf8 = sel("UTF8String")
        self.sel_data_bytes = sel("dataWithBytes:length:")
        self.sel_constraint_eq = sel("constraintEqualToConstant:")
        self.sel_set_active = sel("setActive:")


def _objc_fast() -> Pointer[_ObjcFast, MutUntrackedOrigin]:
    """Process-wide immutable Objective-C hot-selector cache (published once via CAS; race-free from any thread)."""
    var addr = get_shared(SLOT_OBJC_FAST)
    if addr != 0:
        return at[_ObjcFast](addr)
    var p = alloc(Layout[_ObjcFast].single()).unsafe_leak()
    p.unsafe_write(_ObjcFast())
    var cand = Int(p)
    if cas_shared(SLOT_OBJC_FAST, 0, cand):
        return at[_ObjcFast](cand)
    _ = p.unsafe_take_pointee()
    p.unsafe_free()
    return at[_ObjcFast](get_shared(SLOT_OBJC_FAST))


@always_inline
def _send[T: RegisterPassable = Int, *A: AnyType](send_addr: Int, obj: Int, selector: Int, *args: *A) -> T:
    var raw = Pointer[NoneType, MutUntrackedOrigin](unsafe_from_address=send_addr)
    var send = Pointer(to=raw).unsafe_bitcast[
        def(o: Int, s: Int, *a: *A) thin abi("C") -> T
    ]()[]
    return send(obj, selector, *args)


def cls(name: String) -> Int:
    """Looks up an Objective-C class, e.g. cls("NSButton")."""
    var n = name
    return external_call["objc_getClass", Int](n.as_c_string_span())


def sel(name: String) -> Int:
    """Looks up a selector (method name), e.g. sel("setTitle:")."""
    var n = name
    return external_call["sel_registerName", Int](n.as_c_string_span())


def protocol(name: String) -> Int:
    var n = name
    return external_call["objc_getProtocol", Int](n.as_c_string_span())


def msg_send_addr() -> Int:
    """objc_msgSend's address, looked up once per process (D-10718): dlsym(RTLD_DEFAULT) walks every loaded image
    (4.7 us on the M4 in a bare AppKit program, more in an app), and every msg paid it: a label took 0.2-0.6 ms."""
    return _objc_fast()[].send_addr


def msg[T: RegisterPassable = Int, *A: AnyType](obj: Int, name: String, *args: *A) -> T:
    """Sends a message: [obj name:args...]. T is the C return type (default: an object/Int)."""
    return _send[T](msg_send_addr(), obj, sel(name), *args)


def new(class_name: String) -> Int:
    """[[Class alloc] init], e.g. new("NSStackView")."""
    return msg(cls(class_name), "new")


def ns_string(text: String) -> Int:
    """Makes an NSString from a Mojo String (UTF-8; no terminator needed)."""
    comptime UTF8 = 4  # NSUTF8StringEncoding
    var fc = _objc_fast()
    var send_addr = fc[].send_addr
    var s = _send(send_addr, fc[].cls_nsstring, fc[].sel_alloc)
    s = _send(send_addr, s, fc[].sel_init_utf8, Int(text.unsafe_ptr()), text.byte_length(), UTF8)
    _ = text
    return _send(send_addr, s, fc[].sel_autorelease)


def new_class(name: String, superclass: String) -> Int:
    """Creates (but doesn't register yet) a new Objective-C class at runtime."""
    var n = name
    return external_call["objc_allocateClassPair", Int](cls(superclass), n.as_c_string_span(), 0)


def add_method[F: AnyType](c: Int, selector: String, imp: F, types: String):
    """Adds a method whose body is a Mojo `abi("C")` function.

    `types` is the Objective-C type encoding, e.g. "v@:@" = returns void, takes (self, _cmd, id).
    """
    var t = types
    _ = external_call["class_addMethod", Int8](c, sel(selector), imp, t.as_c_string_span())


def add_protocol(c: Int, name: String):
    var p = protocol(name)
    if p == 0:  # never add a null entry; say so, since UIKit may then reject the class
        print("mojo-ui: Objective-C protocol not found:", name)
        return
    _ = external_call["class_addProtocol", Int8](c, p)


def register_class(c: Int):
    external_call["objc_registerClassPair", NoneType](c)


def pool_push() -> Int:
    return external_call["objc_autoreleasePoolPush", Int]()


def from_ns(ns: Int) -> String:
    """Copies an NSString into a Mojo String (via its UTF-8 bytes)."""
    if ns == 0:
        return ""
    var fc = _objc_fast()
    var utf8 = _send(fc[].send_addr, ns, fc[].sel_utf8)
    if utf8 == 0:
        return ""
    return String(unsafe_from_utf8_ptr=Pointer[UInt8, MutUntrackedOrigin](unsafe_from_address=utf8))  # (UInt8 or c_char since Mojo 1.2)


def ns_data(bytes: List[UInt8]) -> Int:
    """An NSData copy of some bytes."""
    var fc = _objc_fast()
    var out = _send(fc[].send_addr, fc[].cls_nsdata, fc[].sel_data_bytes, Int(bytes.unsafe_ptr()), len(bytes))
    _ = len(bytes)
    return out


def constrain(view: Int, anchor: String, points: Float64):
    """Auto Layout: fix a view's width or height (anchor = "widthAnchor"/"heightAnchor")."""
    var fc = _objc_fast()
    var send_addr = fc[].send_addr
    var a = _send(send_addr, view, sel(anchor))
    var c = _send(send_addr, a, fc[].sel_constraint_eq, points)
    _ = _send(send_addr, c, fc[].sel_set_active, 1)


def fn_address[F: ImplicitlyCopyable & Deinitable](f: F) -> Int:
    """The machine address of a Mojo `abi("C")` function."""
    var copy = f
    return Pointer(to=copy).unsafe_bitcast[Int]()[]


def global_block[F: ImplicitlyCopyable & Deinitable](invoke: F, signature: String) -> Int:
    """An Objective-C block whose body is a Mojo `abi("C")` function.

    Built by hand as a *global* block (the kind the compiler emits for blocks that
    capture nothing): {isa, flags+reserved, invoke, descriptor} (32 bytes) with a descriptor
    {reserved, size, signature}. Copying a global block returns it unchanged, so
    APIs that keep the block (like UIAction's handler) are safe. It lives forever.
    `invoke` must take the block itself first, then the block's arguments.
    """
    comptime BLOCK_IS_GLOBAL = 1 << 28
    comptime BLOCK_HAS_SIGNATURE = 1 << 30
    var isa_name = String("_NSConcreteGlobalBlock")
    var isa = external_call["dlsym", Int](RTLD_DEFAULT, isa_name.as_c_string_span())
    var sig = unsafe_alloc[Int8](signature.byte_length() + 1)  # C string, kept forever
    for i in range(signature.byte_length()):
        sig.unsafe_offset(i).unsafe_write(Int8(signature.as_bytes()[i]))
    sig.unsafe_offset(signature.byte_length()).unsafe_write(Int8(0))
    var desc = unsafe_alloc[Int](3)
    desc.unsafe_write(0)  # reserved
    desc.unsafe_offset(1).unsafe_write(32)  # sizeof the block literal
    desc.unsafe_offset(2).unsafe_write(Int(sig))
    var block = unsafe_alloc[Int](4)
    block.unsafe_write(isa)
    block.unsafe_offset(1).unsafe_write(BLOCK_IS_GLOBAL | BLOCK_HAS_SIGNATURE)  # flags (low 32 bits), reserved = 0
    block.unsafe_offset(2).unsafe_write(fn_address(invoke))
    block.unsafe_offset(3).unsafe_write(Int(desc))
    return Int(block)


def data_block[F: ImplicitlyCopyable & Deinitable](invoke: F, signature: String, data: Int) -> Int:
    """Like global_block, plus one word of data stored right after the block header.

    The invoke function receives the block itself first, so it reads the data back
    with block_data(block). (A real compiler-made block keeps captured values in
    the same place.) It lives forever, so copying it is safe.
    """
    var base = global_block(invoke, signature)  # 32-byte header we copy, then extend
    var block = unsafe_alloc[Int](5)
    for k in range(4):
        block.unsafe_offset(k).unsafe_write(Pointer[Int, MutUntrackedOrigin](unsafe_from_address=base + 8 * k)[])
    block.unsafe_offset(4).unsafe_write(data)
    var desc = Pointer[Int, MutUntrackedOrigin](unsafe_from_address=block.unsafe_offset(3)[])
    var new_desc = unsafe_alloc[Int](3)
    new_desc.unsafe_write(0)
    new_desc.unsafe_offset(1).unsafe_write(40)  # header + one captured word
    new_desc.unsafe_offset(2).unsafe_write(Pointer[Int, MutUntrackedOrigin](unsafe_from_address=Int(desc) + 16)[])
    block.unsafe_offset(3).unsafe_write(Int(new_desc))
    return Int(block)


def block_data(block: Int) -> Int:
    return Pointer[Int, MutUntrackedOrigin](unsafe_from_address=block + 32)[]


def ns_array(items: List[String]) -> Int:
    """An NSArray of NSStrings."""
    var a = msg(cls("NSMutableArray"), "array")
    for s in items:
        _ = msg(a, "addObject:", ns_string(s))
    return a


def ns_number(n: Int) -> Int:
    return msg(cls("NSNumber"), "numberWithLong:", n)


def _date_part(text: String, k: Int, fallback: Int) -> Int:
    try:
        var parts = text.split("-")
        if len(parts) == 3:
            return Int(String(parts[k]))
    except:
        pass
    return fallback


def ns_date(text: String) -> Int:
    """An NSDate (noon, local time) from "YYYY-MM-DD"."""
    var c = msg(msg(cls("NSDateComponents"), "new"), "autorelease")
    _ = msg(c, "setYear:", _date_part(text, 0, 2000))
    _ = msg(c, "setMonth:", _date_part(text, 1, 1))
    _ = msg(c, "setDay:", _date_part(text, 2, 1))
    _ = msg(c, "setHour:", 12)
    return msg(msg(cls("NSCalendar"), "currentCalendar"), "dateFromComponents:", c)


def date_text(date: Int) -> String:
    """ "YYYY-MM-DD" for an NSDate, in local time."""
    comptime YEAR_MONTH_DAY = 4 | 8 | 16  # NSCalendarUnitYear | Month | Day
    var c = msg(msg(cls("NSCalendar"), "currentCalendar"), "components:fromDate:", YEAR_MONTH_DAY, date)
    var y = msg(c, "year")
    var m = msg(c, "month")
    var d = msg(c, "day")
    return String(y) + "-" + ("0" if m < 10 else "") + String(m) + "-" + ("0" if d < 10 else "") + String(d)


def sf_symbol(name: String) -> String:
    """mojoui icon names → SF Symbols (Apple's own icon set)."""
    if name == "star": return "star.fill"
    if name == "trash": return "trash"
    if name == "copy": return "doc.on.doc"
    if name == "gear": return "gearshape"
    if name == "plus": return "plus"
    if name == "check": return "checkmark"
    if name == "circle": return "circle"  # (an unticked item beside a ticked one, goal 88)
    if name == "square": return "square"
    if name == "calendar": return "calendar"
    if name == "search": return "magnifyingglass"
    if name == "heart": return "heart.fill"
    if name == "home": return "house"
    if name == "person": return "person"
    if name == "travel": return "airplane"
    if name == "food": return "fork.knife"
    if name == "fun": return "gamecontroller"
    if name == "chart": return "chart.bar"
    # the Lucide set (mojoui/icons_data.mojo), by meaning
    if name == "table": return "tablecells"
    if name == "pivot": return "tablecells.badge.ellipsis"
    if name == "chart-bar": return "chart.bar.xaxis"
    if name == "note": return "note.text"
    if name == "undo": return "arrow.uturn.backward"
    if name == "redo": return "arrow.uturn.forward"
    if name == "save": return "square.and.arrow.down"
    if name == "open": return "folder"
    if name == "close": return "xmark"
    if name == "sort": return "arrow.up.arrow.down"
    if name == "filter-off": return "line.3.horizontal.decrease.circle"
    if name == "row-plus": return "plus.rectangle"
    if name == "row-minus": return "minus.rectangle"
    if name == "view": return "eye"
    if name == "zoom": return "plus.magnifyingglass"
    if name == "category": return "square.grid.2x2"
    if name == "formula": return "function"
    if name == "comment": return "text.bubble"
    if name == "shape": return "square.on.circle"
    if name == "text": return "textformat"
    if name == "organise": return "slider.horizontal.3"
    if name == "format": return "paintbrush"
    if name == "share": return "square.and.arrow.up"
    if name == "import": return "square.and.arrow.down.on.square"
    if name == "database": return "cylinder"
    if name == "sample": return "sparkles"
    if name == "grid": return "square.grid.3x3"
    if name == "sheet": return "doc.text"
    if name == "file": return "doc"
    if name == "export": return "square.and.arrow.up.on.square"
    if name == "upload": return "arrow.up.doc"
    if name == "chevron": return "chevron.down"
    if name == "chevron-right": return "chevron.right"
    if name == "back": return "chevron.left"
    if name == "bold": return "bold"
    if name == "italic": return "italic"
    if name == "underline": return "underline"
    if name == "strikethrough": return "strikethrough"
    if name == "text-colour": return "character"
    if name == "fill": return "drop"
    if name == "align-left": return "text.alignleft"
    if name == "align-center": return "text.aligncenter"
    if name == "align-right": return "text.alignright"
    if name == "currency": return "dollarsign"
    if name == "percent": return "percent"
    if name == "decimals-less": return "arrow.left.to.line"
    if name == "decimals-more": return "arrow.right.to.line"
    if name == "clear-format": return "eraser"
    if name == "rename": return "pencil"
    if name == "copy": return "doc.on.doc"
    if name == "settings": return "gearshape"
    # the OMX Console's (goal 33 M5)
    if name == "box": return "shippingbox"
    if name == "gauge": return "gauge.with.dots.needle.33percent"
    if name == "scroll-text": return "scroll"
    if name == "book-open": return "book"
    if name == "key-round": return "key"
    if name == "route": return "point.topleft.down.to.point.bottomright.curvepath"
    if name == "lock": return "lock"
    if name == "unlock": return "lock.open"
    if name == "sun": return "sun.max"
    if name == "moon": return "moon"
    if name == "sliders-horizontal": return "slider.horizontal.3"
    if name == "layout-grid": return "square.grid.2x2"
    if name == "list": return "list.bullet"
    if name == "square": return "stop"
    if name == "rotate-cw": return "arrow.clockwise"
    if name == "trash-2": return "trash"
    if name == "terminal": return "terminal"
    if name == "play": return "play"
    if name == "pause": return "pause"
    if name == "video": return "video"
    if name == "image": return "photo"
    if name == "x": return "xmark"
    if name == "laptop": return "laptopcomputer"
    if name == "external-link": return "arrow.up.right.square"
    if name == "loader-circle": return "circle.dashed"
    if name == "download": return "arrow.down.circle"
    if name == "ellipsis": return "ellipsis"
    if name == "zap": return "bolt"
    if name == "cpu": return "cpu"
    if name == "triangle-alert": return "exclamationmark.triangle"
    if name == "hammer": return "hammer"
    if name == "refresh-cw": return "arrow.clockwise"
    if name == "rotate-ccw": return "arrow.counterclockwise"
    if name == "arrow-up": return "arrow.up"
    if name == "arrow-left": return "arrow.left"  # (omxplorer: previous marked row)
    if name == "arrow-right": return "arrow.right"  # (omxplorer: next marked row)
    if name == "sparkles": return "sparkles"
    if name == "wrench": return "wrench.and.screwdriver"
    if name == "circle-alert": return "exclamationmark.circle"
    if name == "map-pin": return "mappin"
    if name == "mic": return "mic"  # (the Stage's chat bar, goal 77 M7a)
    if name == "mic-off": return "mic.slash"  # (omx muted, goal 77 M7f)
    if name == "keyboard": return "keyboard"
    if name == "pin": return "pin"
    if name == "timer": return "timer"
    if name == "trophy": return "trophy"
    if name == "car": return "car"
    if name == "cloud-sun": return "cloud.sun"
    if name == "plane": return "airplane"
    if name == "pin-off": return "pin.slash"
    if name == "gift": return "gift"
    if name == "camera": return "camera"
    if name == "cloud": return "cloud"
    if name == "cloud-rain": return "cloud.rain"
    if name == "list-todo": return "checklist"
    if name == "backpack": return "backpack"
    if name == "party-popper": return "party.popper"
    if name == "umbrella": return "umbrella"
    if name == "flag": return "flag"
    if name == "drumstick": return "fork.knife"
    if name == "ticket": return "ticket"
    if name == "calendar-days": return "calendar"
    if name == "sun-medium": return "sun.max"
    if name == "brain": return "brain"
    if name == "info": return "info.circle"  # (goal 90: icons the Pocket Companion wears)
    if name == "utensils": return "fork.knife"
    if name == "landmark": return "building.columns"
    if name == "clock": return "clock"
    if name == "external-link": return "arrow.up.right.square"  # (goal 92: the Pocket Companion v1.1's actions)
    if name == "wallet": return "wallet.pass"
    if name == "navigation": return "arrow.triangle.turn.up.right.diamond"
    if name == "phone": return "phone"
    if name == "bell": return "bell"
    if name == "trash-2": return "trash"
    if name == "undo-2": return "arrow.uturn.backward"
    if name == "zoom-in": return "plus.magnifyingglass"
    if name == "maximize": return "arrow.up.left.and.arrow.down.right"
    if name == "cloud-off": return "icloud.slash"
    if name == "snowflake": return "snowflake"
    return "questionmark.square.dashed"


def prefer(view: Int, anchor: String, points: Float64):
    """A control's default size, as a *preferred* constraint (priority 480: above hugging (250), below the 500 at
    which a window keeps its size and the 495 that holds a scroll view's content to its width, so a default never
    widens a window or a panel: a divider's 280 pt ran an inspector's text past its edge, GitHub's Mac, 2026-10-23).
    Hosts only add it when the app hasn't sized the view itself."""
    var c = msg(msg(view, anchor), "constraintEqualToConstant:", points)
    _ = msg(c, "setPriority:", Float32(480))
    _ = msg(c, "setActive:", 1)


def common_modes_constant() -> Int:
    """NSRunLoopCommonModes itself (D-8060): Core Foundation knows the common modes by address; a string that only reads
    "kCFRunLoopCommonModes" is a mode of its own that no run loop runs (a display link, a timer, an observer or a
    performSelector:…inModes: given one never fires). The AppKit and UIKit hosts both use it."""
    var name = String("NSRunLoopCommonModes")
    var at = external_call["dlsym", Int](RTLD_DEFAULT, name.as_c_string_span())
    return Pointer[Int, MutUntrackedOrigin](unsafe_from_address=at)[] if at != 0 else ns_string("kCFRunLoopCommonModes")


def layer_fade(layer: Int, ms: Int):
    """A view transition on Apple hosts (App.transition, mojoui.transition): a fade CATransition on `layer`, added before the
    change is made, so Core Animation crossfades the layer's old contents into the new over `ms` on mojoui.transition's fade
    curve (cubic-bezier 0.55, 0, 0.1, 1). Built, not run (no Mac here when it was written)."""
    if layer == 0 or ms <= 0:
        return
    var t = msg(cls("CATransition"), "animation")
    _ = msg(t, "setType:", ns_string("fade"))  # kCATransitionFade
    _ = msg(t, "setDuration:", Float64(ms) / 1000.0)
    var ease = msg(cls("CAMediaTimingFunction"), "functionWithControlPoints::::", Float32(0.55), Float32(0.0), Float32(0.1), Float32(1.0))
    _ = msg(t, "setTimingFunction:", ease)
    _ = msg(layer, "addAnimation:forKey:", t, ns_string("mojoui-morph"))
