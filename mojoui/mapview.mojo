# mojoui.mapview: a small map drawn on a Canvas (goal 39 M8; a pocket map you tap, goal 90 M1M). A generic component: a
# route (a flight, a drive, a walk) as a line on the ground, places on it as marks (assets, findings: a tone and a size
# each) or numbered pins you tap (a trip's stops), and where you are as a dot. No tiles, no network: the ground is drawn
# (a tonal surface, or a schematic land with water the app names), north up, metres to scale (a scale bar says how
# many), so it works offline on every host.
#
#   var map = MapView(lats, lons)                         # the route (degrees), in order
#   map.mark(52.0103, 5.1204, "P02", MARK_PLACE)          # a place: a ring and its name
#   map.mark(52.0103, 5.1204, "", MARK_FINDING, 3)        # a finding: a dot sized by its level (1…5)
#   map.at(52.0105, 5.1207)                               # the dot: where the recording is now
#   map.at(38.7139, -9.1335, fit=True)                    # the phone's own position (goal 89): fitted into the map with the route
#   map.planned()                                         # a route to follow (a trip): all of it in the accent
#   draw():  map.draw(surface, font, palette)             # fits the route and the marks to the canvas
#   map.describe()                                        # for an agent: the route's extent, the marks, the dot
#
# A pocket map (goal 90):
#   map.inks(MapInks(land, water, road))                  # a schematic ground (a theme's map tokens), no grid
#   map.water(lats, lons)                                 # a river or a bay as a polygon (the Tagus for Lisbon)
#   map.pin(38.7139, -9.1335, "1", "Castelo de São Jorge", tone, PIN_SELECTED)   # a numbered pin in its kind's colour
#   map.pins(w, h)                                        # where each pin is drawn (points): pins never cover each other
#   map.hit_test(e.x, e.y, w, h)                          # a tap (points) → the pin it's on (a 44 pt target), or -1
#   map.zoom_to(38.7139, -9.1335, 600)                    # (goal 92) frame a stop's area (600 m around it), not everything
#
# Pins that would overlap at the map's scale are pushed apart (each keeps a thin leader to its true place), so every
# number is readable and every pin can be tapped; hit_test answers for where a pin is drawn, not where it would hide.
# The projection is a local flat earth (east and north metres from the route's middle, mojoui.geo's), good over a few
# kilometres; a tiled basemap would replace draw()'s ground only. Colours come from the palette (and the inks): the route
# in the accent's tint (flown so far in the accent), places in the secondary ink, findings in the palette's `bad` tone,
# the dot in the accent with a card-coloured ring.

from std.math import cos, pi, log10, floor, sqrt
from mojoui.canvas import Surface
from mojoui.draw import rect, line, circle, polygon, with_alpha, blend, round_corners
from mojoui.text import Font, MEDIUM, REGULAR, LEFT, CENTRE, RIGHT
from mojoui.theme import Palette, mix
from mojoui.charts import fixed

comptime MARK_PLACE = 0  # a ring and its name
comptime MARK_FINDING = 1  # a filled dot in the bad tone, sized by level
comptime M_PER_DEG = 111320.0
comptime PIN_PLAIN = 0  # a pin's state: to do
comptime PIN_VISITED = 1  # done: a tick, its colour a step quieter
comptime PIN_SELECTED = 2  # chosen: raised, haloed, its name in a bubble
comptime PIN_R = 11.0  # a pin's radius (points)
comptime PIN_HIT = 22.0  # its touch target: within this of where it's drawn (44 pt across, Apple's least)
comptime PIN_GAP = 3.0  # the least room between two drawn pins
comptime MAP_PAD = 30.0  # the route and pins from the canvas's edge (points)


@fieldwise_init
struct MapMark(Copyable, Movable, ImplicitlyCopyable):
    var lat: Float64
    var lon: Float64
    var label: String
    var kind: Int
    var level: Int


@fieldwise_init
struct MapPin(Copyable, Movable, ImplicitlyCopyable):
    var lat: Float64
    var lon: Float64
    var number: String  # what's written in it ("1")
    var label: String  # its name (in the bubble when selected)
    var tone: UInt32  # its colour (0: the accent)
    var state: Int  # PIN_PLAIN, PIN_VISITED, PIN_SELECTED


@fieldwise_init
struct MapInks(Copyable, Movable):
    """A schematic ground: the land, the water, the roads (the route's casing). A theme's map tokens (GitAway's
    --v2-map-land / water / road); from_palette() when there are none."""

    var land: UInt32
    var water: UInt32
    var road: UInt32

    @staticmethod
    def from_palette(p: Palette) -> MapInks:
        return MapInks(p.raised, mix(p.card, p.accent, 0.18), p.card)


struct MapView(Copyable, Movable):
    var lats: List[Float64]
    var lons: List[Float64]
    var marks: List[MapMark]
    var stops: List[MapPin]
    var waters: List[List[Float64]]  # polygons, lat and lon interleaved
    var ground: MapInks
    var schematic: Bool  # inks() was given: land and water, no grid
    var route_ink: UInt32  # the route's colour (0: the accent)
    var dot_ink: UInt32  # the live dot's (0: the accent)
    var dot_lat: Float64
    var dot_lon: Float64
    var has_dot: Bool
    var upto: Int  # route points flown so far (the dot's place along it): drawn in the accent
    var plan: Bool  # a route to follow, not a record (goal 88: a trip's walk): all of it in the accent
    var fit_dot: Bool  # the dot is part of the fitted extent (goal 89: the phone's position near a trip)
    var focus_lat: Float64  # (goal 92) zoom_to's area: its middle and radius (metres; 0: fit everything)
    var focus_lon: Float64
    var focus_m: Float64

    def __init__(out self, var lats: List[Float64], var lons: List[Float64]):
        self.lats = lats^
        self.lons = lons^
        self.marks = List[MapMark]()
        self.stops = List[MapPin]()
        self.waters = List[List[Float64]]()
        self.ground = MapInks(0, 0, 0)
        self.schematic = False
        self.route_ink = 0
        self.dot_ink = 0
        self.dot_lat = 0
        self.dot_lon = 0
        self.has_dot = False
        self.upto = 0
        self.plan = False
        self.fit_dot = False
        self.focus_lat = 0
        self.focus_lon = 0
        self.focus_m = 0

    def zoom_to(mut self, lat: Float64, lon: Float64, radius_m: Float64):
        """Frame the area within `radius_m` of (lat, lon) instead of fitting the route, the pins and the dot (a stop's
        neighbourhood): what lies outside it is off the canvas (drawn there, clipped; never hit by a tap on the map)."""
        self.focus_lat = lat
        self.focus_lon = lon
        self.focus_m = max(radius_m, 50.0)

    def planned(mut self):
        """Draw the whole route in the accent: a plan to follow (a trip), where no part is 'flown so far'."""
        self.plan = True

    def mark(mut self, lat: Float64, lon: Float64, label: String, kind: Int = MARK_PLACE, level: Int = 1):
        self.marks.append(MapMark(lat, lon, label, kind, level))

    def pin(mut self, lat: Float64, lon: Float64, number: String, label: String = "", tone: UInt32 = 0, state: Int = PIN_PLAIN):
        """A numbered pin (a stop): tappable (hit_test), drawn apart from its neighbours."""
        self.stops.append(MapPin(lat, lon, number, label, tone, state))

    def inks(mut self, ground: MapInks, route: UInt32 = 0, dot: UInt32 = 0):
        """A schematic ground in these colours (land, water, the route's casing); `route`, `dot`: their own colours."""
        self.ground = ground.copy()
        self.schematic = True
        self.route_ink = route
        self.dot_ink = dot

    def water(mut self, lats: List[Float64], lons: List[Float64]):
        """A body of water (a river, a bay) as a polygon of lat/lon points, drawn under everything else."""
        var poly = List[Float64]()
        for i in range(min(len(lats), len(lons))):
            poly.append(lats[i])
            poly.append(lons[i])
        self.waters.append(poly^)

    def at(mut self, lat: Float64, lon: Float64, upto: Int = -1, fit: Bool = False):
        """The dot (where the recording is now); `upto`: how many route points lead up to it (-1: the nearest one's);
        `fit`: the map's extent takes the dot in too (a person standing just outside the route stays on the map)."""
        self.dot_lat = lat
        self.dot_lon = lon
        self.has_dot = True
        self.fit_dot = fit
        if upto >= 0:
            self.upto = upto
        else:
            var best = 1e300
            for i in range(len(self.lats)):
                var d = (self.lats[i] - lat) ** 2 + ((self.lons[i] - lon) * cos(lat * pi / 180.0)) ** 2
                if d < best:
                    best = d
                    self.upto = i + 1

    def bounds(self) -> Tuple[Float64, Float64, Float64, Float64]:
        """lat_lo, lat_hi, lon_lo, lon_hi over the route, the marks and the pins (and the dot, when it's fitted); zoom_to's
        area when it was given."""
        if self.focus_m > 0:
            var dlat = self.focus_m / M_PER_DEG
            var dlon = self.focus_m / (M_PER_DEG * max(cos(self.focus_lat * pi / 180.0), 0.01))
            return (self.focus_lat - dlat, self.focus_lat + dlat, self.focus_lon - dlon, self.focus_lon + dlon)
        var a = 1e300
        var b = -1e300
        var c = 1e300
        var d = -1e300
        for i in range(len(self.lats)):
            a = min(a, self.lats[i])
            b = max(b, self.lats[i])
            c = min(c, self.lons[i])
            d = max(d, self.lons[i])
        for ref m in self.marks:
            a = min(a, m.lat)
            b = max(b, m.lat)
            c = min(c, m.lon)
            d = max(d, m.lon)
        for ref p in self.stops:
            a = min(a, p.lat)
            b = max(b, p.lat)
            c = min(c, p.lon)
            d = max(d, p.lon)
        if self.has_dot and self.fit_dot:
            a = min(a, self.dot_lat)
            b = max(b, self.dot_lat)
            c = min(c, self.dot_lon)
            d = max(d, self.dot_lon)
        if a > b:
            return (0.0, 0.0, 0.0, 0.0)
        return (a, b, c, d)

    def projection(self, width: Float64, height: Float64, pad: Float64) -> Tuple[Float64, Float64, Float64, Float64, Float64]:
        """(lat0, lon0, metres → pixels, centre x, centre y): the route and marks fitted into width × height less pad,
        the same scale both ways (metres are metres)."""
        var bb = self.bounds()
        var lat0 = (bb[0] + bb[1]) / 2
        var lon0 = (bb[2] + bb[3]) / 2
        var k_lon = M_PER_DEG * cos(lat0 * pi / 180.0)
        var span_e = max((bb[3] - bb[2]) * k_lon, 1.0)
        var span_n = max((bb[1] - bb[0]) * M_PER_DEG, 1.0)
        var scale = min((width - 2 * pad) / span_e, (height - 2 * pad) / span_n)
        return (lat0, lon0, max(scale, 1e-6), width / 2, height / 2)

    def to_xy(self, p: Tuple[Float64, Float64, Float64, Float64, Float64], lat: Float64, lon: Float64) -> Tuple[Float64, Float64]:
        var k_lon = M_PER_DEG * cos(p[0] * pi / 180.0)
        var e = (lon - p[1]) * k_lon
        var n = (lat - p[0]) * M_PER_DEG
        return (p[3] + e * p[2], p[4] - n * p[2])

    def pins(self, w: Float64, h: Float64) -> List[Tuple[Float64, Float64]]:
        """Where each pin is drawn on a w × h (points) map: at its place, pushed apart from neighbours it would cover
        (pairs nudged along the line between them until every two are 2 radii and a gap apart), kept inside the map."""
        var p = self.projection(w, h, MAP_PAD)
        var pos = List[Tuple[Float64, Float64]]()
        for ref s in self.stops:
            pos.append(self.to_xy(p, s.lat, s.lon))
        var n = len(pos)
        var need = 2 * PIN_R + PIN_GAP
        for _round in range(80):
            var moved = False
            for i in range(n):
                for j in range(i + 1, n):
                    var dx = pos[j][0] - pos[i][0]
                    var dy = pos[j][1] - pos[i][1]
                    var d = sqrt(dx * dx + dy * dy)
                    if d >= need - 1e-6:
                        continue
                    if d < 1e-6:  # (the same place: apart along a fixed direction per pair, so it's the same every time)
                        var ang = Float64(j - i) * 2.399963
                        dx = cos(ang)
                        dy = cos(ang - pi / 2)
                        d = 1.0
                    var push = (need - d) / 2 + 0.05
                    pos[i] = (pos[i][0] - dx / d * push, pos[i][1] - dy / d * push)
                    pos[j] = (pos[j][0] + dx / d * push, pos[j][1] + dy / d * push)
                    moved = True
            for i in range(n):  # (inside the map, a pin's width from its edge; zoomed to an area, what's outside it stays off the map)
                if self.focus_m > 0 and (pos[i][0] < 0 or pos[i][0] > w or pos[i][1] < 0 or pos[i][1] > h):
                    continue
                pos[i] = (min(max(pos[i][0], PIN_R + 4), w - PIN_R - 4), min(max(pos[i][1], PIN_R + 4), h - PIN_R - 4))
            if not moved:
                break
        return pos^

    def hit_test(self, x: Float64, y: Float64, w: Float64, h: Float64) -> Int:
        """The pin under a tap at (x, y) on a w × h map (points): the nearest one drawn within PIN_HIT; -1 elsewhere."""
        var pos = self.pins(w, h)
        var best = -1
        var best_d = PIN_HIT * PIN_HIT
        for i in range(len(pos)):
            if pos[i][0] < 0 or pos[i][0] > w or pos[i][1] < 0 or pos[i][1] > h:  # (off the map: zoom_to framed it out)
                continue
            var d = (pos[i][0] - x) ** 2 + (pos[i][1] - y) ** 2
            if d <= best_d:
                best_d = d
                best = i
        return best

    def draw(self, mut s: Surface, font: Font, pal: Palette):
        var k = s.scale
        var wp = s.points_width()
        var hp = s.points_height()
        var w = Float64(s.width)
        var h = Float64(s.height)
        var land = self.ground.land if self.schematic else pal.raised
        s.fill(pal.card)  # (opaque first: drawing blends over what's there and keeps its alpha)
        rect(s, 0, 0, w, h, land, 12 * k)  # (the ground: a tonal surface, rounded as the card's content is)
        if len(self.lats) < 2 and len(self.stops) == 0 and len(self.marks) == 0:
            font.draw(s, "No route", w / 2, h / 2, 12 * k, pal.ink3, REGULAR, CENTRE)
            return
        var pp = self.projection(wp, hp, MAP_PAD)  # (points; ×k for pixels)
        # the water, under everything: filled, its shore a step darker
        for ref poly in self.waters:
            var pts = List[Float64]()
            for i in range(len(poly) // 2):
                var q = self.to_xy(pp, poly[2 * i], poly[2 * i + 1])
                pts.append(q[0] * k)
                pts.append(q[1] * k)
            polygon(s, pts, self.ground.water if self.schematic else mix(land, pal.accent, 0.15))
            var shore = mix(self.ground.water if self.schematic else land, pal.ink, 0.12)
            for i in range(len(pts) // 2):
                var j = (i + 1) % (len(pts) // 2)
                line(s, pts[2 * i], pts[2 * i + 1], pts[2 * j], pts[2 * j + 1], 1.0 * k, with_alpha(shore, 0.6))
        var step_m = nice_step(wp / pp[2] / 4)
        var step_px = step_m * pp[2] * k
        if not self.schematic and step_px > 12 * k:  # a faint grid: the ground has a scale before anything is on it
            var cx = pp[3] * k
            var cy = pp[4] * k
            var gx = cx - floor(cx / step_px) * step_px
            while gx < w:
                line(s, gx, 0, gx, h, 1 * k, with_alpha(pal.line, 0.7))
                gx += step_px
            var gy = cy - floor(cy / step_px) * step_px
            while gy < h:
                line(s, 0, gy, w, gy, 1 * k, with_alpha(pal.line, 0.7))
                gy += step_px
        # the route: on a schematic map a road-coloured casing under it; all of it in the accent's tint, flown in the accent
        var route = self.route_ink if self.route_ink != 0 else pal.accent
        if len(self.lats) >= 2:
            if self.schematic:
                var c0 = self.to_xy(pp, self.lats[0], self.lons[0])
                for i in range(1, len(self.lats)):
                    var c1 = self.to_xy(pp, self.lats[i], self.lons[i])
                    line(s, c0[0] * k, c0[1] * k, c1[0] * k, c1[1] * k, 7.0 * k, self.ground.road)
                    c0 = c1
            var prev = self.to_xy(pp, self.lats[0], self.lons[0])
            for i in range(1, len(self.lats)):
                var q = self.to_xy(pp, self.lats[i], self.lons[i])
                var flown = self.plan or (self.has_dot and i < self.upto)
                line(s, prev[0] * k, prev[1] * k, q[0] * k, q[1] * k, (3.0 if flown else 2.0) * k, route if flown else mix(pal.card, route, 0.4))
                prev = q
        # places first (rings and names), findings over them (dots by level)
        for ref m in self.marks:
            if m.kind == MARK_PLACE:
                var q = self.to_xy(pp, m.lat, m.lon)
                circle(s, q[0] * k, q[1] * k, 6 * k, pal.card)
                circle(s, q[0] * k, q[1] * k, 6 * k - 2 * k, pal.ink2)
                circle(s, q[0] * k, q[1] * k, 6 * k - 3.5 * k, pal.card)
                if m.label != "":
                    font.draw(s, m.label, (q[0] + 10) * k, (q[1] - 6) * k, 10.5 * k, pal.ink2, MEDIUM, LEFT)
        for ref m in self.marks:
            if m.kind == MARK_FINDING:
                var q = self.to_xy(pp, m.lat, m.lon)
                var r = (2.5 + 1.1 * Float64(max(min(m.level, 5), 1))) * k
                circle(s, q[0] * k, q[1] * k, r + 1.5 * k, pal.card)
                circle(s, q[0] * k, q[1] * k, r, pal.bad)
        # pins: a leader from each moved one to its true place, then the pins, the selected one last (on top)
        var pos = self.pins(wp, hp)
        for i in range(len(self.stops)):
            ref sp = self.stops[i]
            var true_q = self.to_xy(pp, sp.lat, sp.lon)
            var tone = sp.tone if sp.tone != 0 else pal.accent
            if (pos[i][0] - true_q[0]) ** 2 + (pos[i][1] - true_q[1]) ** 2 > 4.0:
                line(s, true_q[0] * k, true_q[1] * k, pos[i][0] * k, pos[i][1] * k, 1.5 * k, with_alpha(tone, 0.75))
                circle(s, true_q[0] * k, true_q[1] * k, 3.2 * k, pal.card)
                circle(s, true_q[0] * k, true_q[1] * k, 2.2 * k, tone)
        var chosen = -1
        for i in range(len(self.stops)):
            if self.stops[i].state == PIN_SELECTED:
                chosen = i
                continue
            self.draw_pin(s, font, pal, self.stops[i], pos[i][0], pos[i][1])
        if self.has_dot:
            var q = self.to_xy(pp, self.dot_lat, self.dot_lon)
            var dot = self.dot_ink if self.dot_ink != 0 else pal.accent
            circle(s, q[0] * k, q[1] * k, 17 * k, with_alpha(dot, 0.14))
            circle(s, q[0] * k, q[1] * k, 11 * k, with_alpha(dot, 0.22))
            circle(s, q[0] * k, q[1] * k, 7.5 * k, UInt32(0xFFFFFFFF))
            circle(s, q[0] * k, q[1] * k, 5.5 * k, dot)
        if chosen >= 0:
            self.draw_pin(s, font, pal, self.stops[chosen], pos[chosen][0], pos[chosen][1])
            ref sp = self.stops[chosen]
            if sp.label != "":
                var size = 12.0
                var bw = font.measure(sp.label, size * k, MEDIUM) / k + 20
                var b = self.bubble(pos, chosen, bw, 24.0, wp, hp)
                var near_y = min(max(pos[chosen][1], b[1]), b[1] + 24.0)
                if abs(near_y - pos[chosen][1]) > PIN_R + 14:  # (away from its pin: a leader from the bubble to the pin's edge)
                    var down = pos[chosen][1] > b[1]
                    line(s, pos[chosen][0] * k, (b[1] + (24.0 if down else 0.0)) * k, pos[chosen][0] * k, (pos[chosen][1] + (-PIN_R - 4 if down else PIN_R + 4)) * k, 1.5 * k, pal.ink)
                rect(s, b[0] * k, b[1] * k, bw * k, 24.0 * k, pal.ink, 12 * k)
                font.draw(s, sp.label, (b[0] + 10) * k, (b[1] + 16.5) * k, size * k, pal.card, MEDIUM, LEFT)
        # the scale bar and north, bottom left and top right
        var bar_px = step_px
        if bar_px > 12 * k and bar_px < w - 40 * k:
            var bx2 = 14 * k
            var by2 = h - 14 * k
            var ink = pal.ink2 if self.schematic else pal.ink3
            line(s, bx2, by2, bx2 + bar_px, by2, 2 * k, ink)
            line(s, bx2, by2 - 4 * k, bx2, by2 + 1 * k, 1.5 * k, ink)
            line(s, bx2 + bar_px, by2 - 4 * k, bx2 + bar_px, by2 + 1 * k, 1.5 * k, ink)
            font.draw(s, metres_text(step_m), bx2 + bar_px + 6 * k, by2 + 3.5 * k, 10.5 * k, ink, REGULAR, LEFT)
        var nink = pal.ink2 if self.schematic else pal.ink3
        font.draw(s, "N", w - 16 * k, 20 * k, 10.5 * k, nink, MEDIUM, CENTRE)
        line(s, w - 16 * k, 24 * k, w - 16 * k, 34 * k, 1.5 * k, nink)
        round_corners(s, 12 * k, pal.card)

    def bubble(self, pos: List[Tuple[Float64, Float64]], chosen: Int, bw: Float64, bh: Float64, w: Float64, h: Float64) -> Tuple[Float64, Float64]:
        """Where the chosen pin's name bubble goes (its top-left, points): above the pin, else below, right or left, else at
        the map's top or bottom edge (draw() adds a leader back to the pin): the first place that covers no other pin (a disc
        and a gap) and stays on the map; above when none is free."""
        var x = pos[chosen][0]
        var y = pos[chosen][1]
        var gap = PIN_R + 10
        var spots: List[Tuple[Float64, Float64]] = [(x - bw / 2, y - gap - bh), (x - bw / 2, y + gap), (x + gap, y - bh / 2), (x - gap - bw, y - bh / 2),
                                                    (x - bw / 2, 8.0), (x - bw / 2, h - bh - 8)]  # (the map's top or bottom edge, a leader to the pin)
        for spot in spots:
            var bx = min(max(spot[0], 6.0), w - bw - 6)
            var by = min(max(spot[1], 6.0), h - bh - 6)
            var clear = True
            for i in range(len(pos)):
                if i == chosen:
                    continue
                var cx = min(max(pos[i][0], bx), bx + bw)  # (the bubble's nearest point to the pin)
                var cy = min(max(pos[i][1], by), by + bh)
                if (pos[i][0] - cx) ** 2 + (pos[i][1] - cy) ** 2 < (PIN_R + 3) ** 2:
                    clear = False
            if clear:
                return (bx, by)
        return (min(max(x - bw / 2, 6.0), w - bw - 6), max(y - gap - bh, 6.0))

    def draw_pin(self, mut s: Surface, font: Font, pal: Palette, sp: MapPin, x: Float64, y: Float64):
        var k = s.scale
        var tone = sp.tone if sp.tone != 0 else pal.accent
        var white = UInt32(0xFFFFFFFF)
        if sp.state == PIN_SELECTED:
            var r = PIN_R + 2
            circle(s, x * k, y * k, (r + 9) * k, with_alpha(tone, 0.22))
            circle(s, x * k, y * k, (r + 2.5) * k, white)
            circle(s, x * k, y * k, r * k, tone)
            font.draw(s, sp.number, x * k, (y + 4.6) * k, 12.5 * k, white, MEDIUM, CENTRE)
            return
        if sp.state == PIN_VISITED:
            var quiet = mix(tone, white, 0.35)
            circle(s, x * k, y * k, (PIN_R + 2) * k, white)
            circle(s, x * k, y * k, PIN_R * k, quiet)
            line(s, (x - 4.5) * k, y * k, (x - 1.2) * k, (y + 3.5) * k, 2.2 * k, white)
            line(s, (x - 1.2) * k, (y + 3.5) * k, (x + 5) * k, (y - 3.5) * k, 2.2 * k, white)
            return
        circle(s, x * k, y * k, (PIN_R + 2) * k, white)
        circle(s, x * k, y * k, PIN_R * k, tone)
        font.draw(s, sp.number, x * k, (y + 4.2) * k, 11.5 * k, white, MEDIUM, CENTRE)

    def describe(self) -> String:
        """The route's extent, the marks, the pins and the dot, for an agent."""
        var bb = self.bounds()
        var out = "Map: a route of " + String(len(self.lats)) + " points, lat " + fixed(bb[0], 5) + "…" + fixed(bb[1], 5) + ", lon " + fixed(bb[2], 5) + "…" + fixed(bb[3], 5)
        var places = 0
        var found = 0
        for ref m in self.marks:
            if m.kind == MARK_PLACE:
                places += 1
            else:
                found += 1
        out += "; " + String(places) + " places, " + String(found) + " findings"
        if len(self.stops) > 0:
            out += "; " + String(len(self.stops)) + " pins"
            for ref sp in self.stops:
                if sp.state == PIN_SELECTED:
                    out += " (" + sp.number + " " + sp.label + " selected)"
        if self.has_dot:
            out += "; now at " + fixed(self.dot_lat, 6) + ", " + fixed(self.dot_lon, 6)
        return out^


def nice_step(m: Float64) -> Float64:
    """A round number of metres near m: 1, 2 or 5 × a power of ten."""
    if m <= 0:
        return 1.0
    var p = 10.0 ** floor(log10(m))
    var f = m / p
    if f < 1.5:
        return p
    if f < 3.5:
        return 2 * p
    if f < 7.5:
        return 5 * p
    return 10 * p


def metres_text(m: Float64) -> String:
    if m >= 1000:
        return fixed(m / 1000.0, 1 if m < 10000 else 0) + " km"
    return String(Int(m + 0.5)) + " m"
