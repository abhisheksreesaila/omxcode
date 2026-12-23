# Web entry point: builds the app module (`app.mojo`, chosen with -I) as a Python
# extension module, `mojoui_app`, which mojoui/hosts/web.py serves with FastHTML.
from std.os import abort
from std.python import PythonObject
from std.python.bindings import PythonModuleBuilder

from app import Main
from mojoui.shared import shared_loads
from mojoui import webaudio
from mojoui import webcamera
from mojoui.hosts.web import web_init_shared, web_new, web_title, web_view, web_event, web_image, web_rows, web_close, web_draw, web_gesture, web_frame, web_theme, web_theme_key, web_key, web_cancel, web_describe, web_resize, web_appearance, web_logo, web_poll, web_wake_in, web_jobs, web_wake_fd, web_fx_wake_fd, web_fx_wake_take, web_session_id, web_has_jobs, web_widget_event, web_reply, web_commands, web_assets, web_set_widget, web_spot, web_rects, web_hosted, web_open_document, web_set_allowed_paths, web_take_download, web_asks, web_answer, web_render_root, web_render_node, web_render_rows, web_can_partial, web_render_partial, web_render_patches, web_node_meta, web_find_button, web_find_route
from mojoui.hosts.web_html import web_set_icons


@export
def PyInit_mojoui_app() abi("C") -> PythonObject:
    try:
        var m = PythonModuleBuilder("mojoui_app")
        m.def_function[init_shared]("init_shared", docstring="Build the app's shared data once per process; returns how many times it has been built.")
        m.def_function[new_session]("new_session", docstring="Start an app session; returns its handle.")
        m.def_function[title]("title", docstring="The app's title.")
        m.def_function[view]("view", docstring="The current screen as JSON.")
        m.def_function[event]("event", docstring="A control changed (node, second, text, number); returns what changed as JSON.")
        m.def_function[image]("image", docstring="'address width height' of an image node's RGBA pixels.")
        m.def_function[rows]("rows", docstring="JSON list of a LazyList's row texts (node, first, count).")
        m.def_function[close]("close", docstring="End a session.")
        m.def_function[theme]("theme", docstring="The app's theme: id, body classes, palette CSS variables, style sheet (split by U+001F).")
        m.def_function[theme_key]("theme_key", docstring="The app's theme's key: the page restyles when it changes.")
        m.def_function[logo]("logo", docstring="The app's mark as SVG ('': none).")
        m.def_function[draw]("draw", docstring="Paint a canvas (node, width, height, scale, still: no motion); JSON with the pixels' address and what changed.")
        m.def_function[gesture]("gesture", docstring="A canvas gesture (node, kind, x, y, dx, dy, zoom, pressure); returns what changed as JSON.")
        m.def_function[key]("key", docstring="A key on a focused canvas (node, name, modifiers); returns what changed as JSON.")
        m.def_function[cancel]("cancel", docstring="Escape in a field (node, text); returns what changed as JSON.")
        m.def_function[spot]("spot", docstring="Where on canvas node `node` the part called `name` is drawn: 'x,y' in points.")
        m.def_function[rects]("rects", docstring="Where the tagged views are in the page (handle, JSON {tag: [x, y, w, h]}): what mojoui.geometry.rect_of answers.")
        m.def_function[describe]("describe", docstring="A canvas's content as text for an agent (node, first, count); '' when it offers none.")
        m.def_function[appearance]("appearance", docstring="The browser's colour scheme (1 dark, 0 light); returns what changed as JSON.")
        m.def_function[resize]("resize", docstring="The page's viewport (width, height in CSS pixels); returns what changed as JSON.")
        m.def_function[frame]("frame", docstring="A display frame for a canvas (node, microseconds); returns what changed as JSON.")
        m.def_function[jobs]("jobs", docstring="A background job ended: App.jobs_message through update(); returns what changed as JSON.")
        m.def_function[wake_fd]("wake_fd", docstring="The read end of the jobs' wake pipe (readable when a background job ends).")
        m.def_function[fx_wake_fd]("fx_wake_fd", docstring="The read end of the dedicated HTTP/SSE FX-wake pipe.")
        m.def_function[fx_wake_take]("fx_wake_take", docstring="Pending FX wake targets as JSON.")
        m.def_function[session_id]("session_id", docstring="This session's unique integer id for wake routing.")
        m.def_function[has_jobs]("has_jobs", docstring="1 if this app handles App.jobs_message(), 0 otherwise.")
        m.def_function[poll]("poll", docstring="The tab's due effects (HTTP replies, timer ticks) through update(); returns what changed as JSON.")
        m.def_function[widget_event]("widget_event", docstring="A widget's event (node, name, payload JSON); returns what changed as JSON.")
        m.def_function[reply]("reply", docstring="A widget's answer to a command (seq, text JSON, error); returns what changed as JSON.")
        m.def_function[commands]("commands", docstring="The widget commands asked for since the last call, as JSON.")
        m.def_function[set_widget]("set_widget", docstring="An agent's set (tag, id, field, value JSON): the widget's built-in mojoui.set command; True if sent.")
        m.def_function[assets]("web_assets", docstring="App.web_assets(): the bundles the page loads, as a JSON list.")
        m.def_function[wake_in]("wake_in", docstring="Microseconds until poll() has something to do (-1: nothing until the next event).")
        m.def_function[hosted]("hosted", docstring="App.hosted (handle, documents folder, public): where this tab's documents go, and whether the app is on the public internet.")
        m.def_function[open_path]("open_path", docstring="App.open_document (handle, path): open a document or data file in this session before the first view.")
        m.def_function[set_allowed_paths]("set_allowed_paths", docstring="App.set_allowed_paths (handle, paths_json): restrict external paths this session may open.")
        m.def_function[asks]("asks", docstring="(goal 84) The system asks the app made since the last call, as JSON [{kind, title, path}].")
        m.def_function[answer]("answer", docstring="(goal 89) A system ask answered by the page (msg, text, number): a locate's fix; returns what changed as JSON.")
        m.def_function[take_download]("take_download", docstring="App.take_download: a file or folder the app made for the person to keep ('' for none).")
        m.def_function[audio_init]("audio_init", docstring="The audio hub (mojoui.webaudio), once per process: an app's Microphone and Speaker then talk to the page's. Not called in the public copy.")
        m.def_function[audio_client]("audio_client", docstring="A page's audio socket attached (+1) or went away (-1).")
        m.def_function[audio_wants]("audio_wants", docstring="1 while an app has started its Microphone (the page opens its microphone).")
        m.def_function[audio_push]("audio_push", docstring="The page's microphone: (address, bytes) of 16-bit mono samples at 16 kHz.")
        m.def_function[audio_pull]("audio_pull", docstring="The app's Speaker for the page: (address, max bytes) of room for 16-bit mono samples at 24 kHz; returns the bytes written.")
        m.def_function[audio_flushes]("audio_flushes", docstring="Counts up on every Speaker.stop(): the page drops what it holds.")
        m.def_function[audio_settle]("audio_settle", docstring="After a flush: the page holds nothing now.")
        m.def_function[audio_fail]("audio_fail", docstring="The page's microphone failed (101 refused, 102 none, 103 not allowed here).")
        m.def_function[audio_latency]("audio_latency", docstring="The page's own output delay in microseconds.")
        m.def_function[camera_init]("camera_init", docstring="The camera hub (mojoui.webcamera), once per process: an app's Camera then looks through the page's. Not called in the public copy.")
        m.def_function[camera_wants]("camera_wants", docstring="1 while an app wants the camera (the page opens its rear camera).")
        m.def_function[camera_request]("camera_request", docstring="The id of the newest still an app asked for (the host tells the page when it grows).")
        m.def_function[camera_push]("camera_push", docstring="The page's still: (address, bytes, request id, width, height) of a JPEG.")
        m.def_function[camera_fail]("camera_fail", docstring="The page's camera failed (101 refused, 102 none, 103 not allowed here).")
        m.def_function[set_icons]("set_icons", docstring="Load process-wide SVG icon dictionary from JSON.")
        m.def_function[render_root]("render_root", docstring="Render full screen + alert overlays + metadata directly from Mojo View.")
        m.def_function[render_node]("render_node", docstring="Render one node (and subtree) directly from Mojo View.")
        m.def_function[render_rows]("render_rows", docstring="Render LazyList rows container directly from Mojo View.")
        m.def_function[can_partial]("can_partial", docstring="Check if a partial diff can patch in place without view() JSON.")
        m.def_function[render_partial]("render_partial", docstring="Render partial diff sync/upd payload directly from Mojo View.")
        m.def_function[render_patches]("render_patches", docstring="Render non-rebuild OOB patch HTML directly from Mojo View.")
        m.def_function[node_meta]("node_meta", docstring="O(1) metadata for one node index.")
        m.def_function[find_button]("find_button", docstring="Find unique matching tagged non-hidden button index for mid-rebuild click rescue.")
        m.def_function[find_route]("find_route", docstring="Find first ROUTE node index (-1 if none).")
        return m.finalize()
    except e:
        abort(String("mojoui: couldn't create the Python module: ", e))


def init_shared() raises -> PythonObject:
    web_init_shared[Main]()
    return PythonObject(shared_loads())


def new_session() raises -> PythonObject:
    return PythonObject(web_new[Main]())


def title(handle: PythonObject) raises -> PythonObject:
    return PythonObject(web_title[Main](Int(py=handle)))


def view(handle: PythonObject) raises -> PythonObject:
    return PythonObject(web_view[Main](Int(py=handle)))


def event(handle: PythonObject, node: PythonObject, second: PythonObject, text: PythonObject, number: PythonObject) raises -> PythonObject:
    return PythonObject(web_event[Main](Int(py=handle), Int(py=node), Int(py=second) != 0, String(py=text), Int(py=number)))


def rows(handle: PythonObject, node: PythonObject, first: PythonObject, count: PythonObject) raises -> PythonObject:
    return PythonObject(web_rows[Main](Int(py=handle), Int(py=node), Int(py=first), Int(py=count)))


def image(handle: PythonObject, node: PythonObject) raises -> PythonObject:
    return PythonObject(web_image[Main](Int(py=handle), Int(py=node)))


def close(handle: PythonObject) raises -> PythonObject:
    web_close[Main](Int(py=handle))
    return PythonObject(None)


def draw(handle: PythonObject, node: PythonObject, width: PythonObject, height: PythonObject, scale: PythonObject, still: PythonObject) raises -> PythonObject:
    return PythonObject(web_draw[Main](Int(py=handle), Int(py=node), Int(py=width), Int(py=height), Float64(py=scale), Int(py=still) != 0))


def appearance(handle: PythonObject, dark: PythonObject) raises -> PythonObject:
    return PythonObject(web_appearance[Main](Int(py=handle), Int(py=dark) != 0))


def resize(handle: PythonObject, width: PythonObject, height: PythonObject) raises -> PythonObject:
    return PythonObject(web_resize[Main](Int(py=handle), Int(py=width), Int(py=height)))


def gesture(handle: PythonObject, node: PythonObject, kind: PythonObject, x: PythonObject, y: PythonObject, dx: PythonObject, dy: PythonObject, zoom: PythonObject,
            pressure: PythonObject) raises -> PythonObject:
    return PythonObject(web_gesture[Main](Int(py=handle), Int(py=node), Int(py=kind), Float64(py=x), Float64(py=y), Float64(py=dx), Float64(py=dy), Float64(py=zoom),
                                          Float64(py=pressure)))


def key(handle: PythonObject, node: PythonObject, name: PythonObject, modifiers: PythonObject) raises -> PythonObject:
    return PythonObject(web_key[Main](Int(py=handle), Int(py=node), String(py=name), Int(py=modifiers)))


def cancel(handle: PythonObject, node: PythonObject, text: PythonObject) raises -> PythonObject:
    return PythonObject(web_cancel[Main](Int(py=handle), Int(py=node), String(py=text)))


def spot(handle: PythonObject, node: PythonObject, name: PythonObject) raises -> PythonObject:
    return PythonObject(web_spot[Main](Int(py=handle), Int(py=node), String(py=name)))


def rects(handle: PythonObject, data: PythonObject) raises -> PythonObject:
    web_rects[Main](Int(py=handle), String(py=data))
    return PythonObject("")


def describe(handle: PythonObject, node: PythonObject, first: PythonObject, count: PythonObject) raises -> PythonObject:
    return PythonObject(web_describe[Main](Int(py=handle), Int(py=node), Int(py=first), Int(py=count)))


def frame(handle: PythonObject, node: PythonObject, microseconds: PythonObject) raises -> PythonObject:
    return PythonObject(web_frame[Main](Int(py=handle), Int(py=node), Int(py=microseconds)))


def theme(handle: PythonObject) raises -> PythonObject:
    return PythonObject(web_theme[Main](Int(py=handle)))


def theme_key(handle: PythonObject) raises -> PythonObject:
    return PythonObject(web_theme_key[Main](Int(py=handle)))


def logo(handle: PythonObject) raises -> PythonObject:
    return PythonObject(web_logo[Main](Int(py=handle)))



def poll(handle: PythonObject) raises -> PythonObject:
    return PythonObject(web_poll[Main](Int(py=handle)))


def jobs(handle: PythonObject) raises -> PythonObject:
    return PythonObject(web_jobs[Main](Int(py=handle)))


def wake_fd() raises -> PythonObject:
    return PythonObject(web_wake_fd())


def fx_wake_fd() raises -> PythonObject:
    return PythonObject(web_fx_wake_fd())


def fx_wake_take() raises -> PythonObject:
    return PythonObject(web_fx_wake_take())


def session_id(handle: PythonObject) raises -> PythonObject:
    return PythonObject(web_session_id[Main](Int(py=handle)))


def has_jobs(handle: PythonObject) raises -> PythonObject:
    return PythonObject(web_has_jobs[Main](Int(py=handle)))


def wake_in(handle: PythonObject) raises -> PythonObject:
    return PythonObject(web_wake_in[Main](Int(py=handle)))


def widget_event(handle: PythonObject, node: PythonObject, name: PythonObject, payload: PythonObject) raises -> PythonObject:
    return PythonObject(web_widget_event[Main](Int(py=handle), Int(py=node), String(py=name), String(py=payload)))


def reply(handle: PythonObject, seq: PythonObject, text: PythonObject, error: PythonObject) raises -> PythonObject:
    return PythonObject(web_reply[Main](Int(py=handle), Int(py=seq), String(py=text), String(py=error)))


def set_widget(handle: PythonObject, tag: PythonObject, id: PythonObject, field: PythonObject, value: PythonObject) raises -> PythonObject:
    return PythonObject(web_set_widget[Main](Int(py=handle), String(py=tag), Int(py=id), String(py=field), String(py=value)))


def commands(handle: PythonObject) raises -> PythonObject:
    return PythonObject(web_commands[Main](Int(py=handle)))


def assets() raises -> PythonObject:
    return PythonObject(web_assets[Main]())


def hosted(handle: PythonObject, documents: PythonObject, public: PythonObject) raises -> PythonObject:
    web_hosted[Main](Int(py=handle), String(py=documents), Int(py=public) != 0)
    return PythonObject(None)


def open_path(handle: PythonObject, path: PythonObject) raises -> PythonObject:
    web_open_document[Main](Int(py=handle), String(py=path))
    return PythonObject(None)


def set_allowed_paths(handle: PythonObject, paths_json: PythonObject) raises -> PythonObject:
    web_set_allowed_paths[Main](Int(py=handle), String(py=paths_json))
    return PythonObject(None)


def asks(handle: PythonObject) raises -> PythonObject:
    return PythonObject(web_asks[Main](Int(py=handle)))


def answer(handle: PythonObject, msg: PythonObject, text: PythonObject, number: PythonObject) raises -> PythonObject:
    return PythonObject(web_answer[Main](Int(py=handle), Int(py=msg), String(py=text), Int(py=number)))


def take_download(handle: PythonObject) raises -> PythonObject:
    return PythonObject(web_take_download[Main](Int(py=handle)))


def audio_init() raises -> PythonObject:
    return PythonObject(webaudio.audio_init())


def audio_client(delta: PythonObject) raises -> PythonObject:
    webaudio.audio_client(Int(py=delta))
    return PythonObject(0)


def audio_wants() raises -> PythonObject:
    return PythonObject(webaudio.audio_wants())


def audio_push(addr: PythonObject, nbytes: PythonObject) raises -> PythonObject:
    webaudio.audio_push(Int(py=addr), Int(py=nbytes))
    return PythonObject(0)


def audio_pull(addr: PythonObject, most: PythonObject) raises -> PythonObject:
    return PythonObject(webaudio.audio_pull(Int(py=addr), Int(py=most)))


def audio_flushes() raises -> PythonObject:
    return PythonObject(webaudio.audio_flushes())


def audio_settle() raises -> PythonObject:
    webaudio.audio_settle()
    return PythonObject(0)


def audio_fail(code: PythonObject) raises -> PythonObject:
    webaudio.audio_fail(Int(py=code))
    return PythonObject(0)


def audio_latency(us: PythonObject) raises -> PythonObject:
    webaudio.audio_latency(Int(py=us))
    return PythonObject(0)


def camera_init() raises -> PythonObject:
    return PythonObject(webcamera.camera_init())


def camera_wants() raises -> PythonObject:
    return PythonObject(webcamera.camera_wants())


def camera_request() raises -> PythonObject:
    return PythonObject(webcamera.camera_request())


def camera_push(addr: PythonObject, nbytes: PythonObject, id: PythonObject, width: PythonObject, height: PythonObject) raises -> PythonObject:
    webcamera.camera_push(Int(py=addr), Int(py=nbytes), Int(py=id), Int(py=width), Int(py=height))
    return PythonObject(0)


def camera_fail(code: PythonObject) raises -> PythonObject:
    webcamera.camera_fail(Int(py=code))
    return PythonObject(0)


def set_icons(icons_json: PythonObject) raises -> PythonObject:
    web_set_icons(String(py=icons_json))
    return PythonObject(None)


def render_root(handle: PythonObject, sid: PythonObject, shape: PythonObject, focus: PythonObject, origin: PythonObject, img_vers_json: PythonObject, list_tops_json: PythonObject) raises -> PythonObject:
    return PythonObject(web_render_root[Main](Int(py=handle), String(py=sid), Int(py=shape), Int(py=focus), String(py=origin), String(py=img_vers_json), String(py=list_tops_json)))


def render_node(handle: PythonObject, node: PythonObject, sid: PythonObject, shape: PythonObject, focus: PythonObject, origin: PythonObject, img_vers_json: PythonObject, list_tops_json: PythonObject, oob: PythonObject) raises -> PythonObject:
    return PythonObject(web_render_node[Main](Int(py=handle), Int(py=node), String(py=sid), Int(py=shape), Int(py=focus), String(py=origin), String(py=img_vers_json), String(py=list_tops_json), Int(py=oob) != 0))


def render_rows(handle: PythonObject, node: PythonObject, sid: PythonObject, top: PythonObject, oob: PythonObject) raises -> PythonObject:
    return PythonObject(web_render_rows[Main](Int(py=handle), Int(py=node), String(py=sid), Int(py=top), Int(py=oob) != 0))


def can_partial(handle: PythonObject, had_alerts: PythonObject, root_full: PythonObject, kept_json: PythonObject, resync_json: PythonObject, patches_json: PythonObject) raises -> PythonObject:
    return PythonObject(web_can_partial[Main](Int(py=handle), Int(py=had_alerts) != 0, Int(py=root_full) != 0, String(py=kept_json), String(py=resync_json), String(py=patches_json)))


def render_partial(handle: PythonObject, sid: PythonObject, shape: PythonObject, origin: PythonObject, kept_json: PythonObject, resync_json: PythonObject, patches_json: PythonObject, img_vers_json: PythonObject, list_tops_json: PythonObject, ev_node: PythonObject, ev_text: PythonObject, ev_number: PythonObject) raises -> PythonObject:
    return PythonObject(web_render_partial[Main](Int(py=handle), String(py=sid), Int(py=shape), String(py=origin), String(py=kept_json), String(py=resync_json), String(py=patches_json), String(py=img_vers_json), String(py=list_tops_json), Int(py=ev_node), String(py=ev_text), Int(py=ev_number)))


def render_patches(handle: PythonObject, sid: PythonObject, shape: PythonObject, origin: PythonObject, patches_json: PythonObject, img_vers_json: PythonObject, list_tops_json: PythonObject, ev_node: PythonObject, ev_text: PythonObject, ev_number: PythonObject) raises -> PythonObject:
    return PythonObject(web_render_patches[Main](Int(py=handle), String(py=sid), Int(py=shape), String(py=origin), String(py=patches_json), String(py=img_vers_json), String(py=list_tops_json), Int(py=ev_node), String(py=ev_text), Int(py=ev_number)))


def node_meta(handle: PythonObject, node: PythonObject) raises -> PythonObject:
    return PythonObject(web_node_meta[Main](Int(py=handle), Int(py=node)))


def find_button(handle: PythonObject, name: PythonObject, msg: PythonObject, text: PythonObject) raises -> PythonObject:
    return PythonObject(web_find_button[Main](Int(py=handle), String(py=name), Int(py=msg), String(py=text)))


def find_route(handle: PythonObject) raises -> PythonObject:
    return PythonObject(web_find_route[Main](Int(py=handle)))
