"""Goal 106 C4: the 1,000-component catalog's app components, generated deterministically (seed 106) and committed as data
(docs/goals/106/c4-catalog.json). Each is a composed component (genui.Catalog.compose: a template of built-in components with
${prop} slots), so every one renders on every host. Names are a domain (Order, Shipment, Payroll…) and a kind (Timeline,
RouteMap, Summary…); each kind has its own props and template, each domain its own words in the about line.

    pixi run python docs/goals/106/c4_catalog.py          # writes docs/goals/106/c4-catalog.json (same bytes every time)
"""
import json
import random
from pathlib import Path

HERE = Path(__file__).resolve().parent
SEED = 106
BUILTINS = 43  # genui.catalog()'s components on this base: 957 app components make the 1,000

# domain: (Name, the thing, its stages, what its headline number is, where it happens)
DOMAINS = [
    ("Order", "an order", "placed, packed, shipped, delivered", "order total", "store"),
    ("Shipment", "a shipment", "picked up, in transit, customs, out for delivery", "freight cost", "depot"),
    ("Payroll", "a payroll run", "draft, approved, paid, filed", "net pay", "office"),
    ("Invoice", "an invoice", "drafted, sent, viewed, paid", "amount due", "client"),
    ("Patient", "a patient", "check-in, triage, consult, discharge", "heart rate", "clinic"),
    ("Flight", "a flight", "check-in, boarding, departed, landed", "minutes late", "airport"),
    ("Hotel", "a hotel stay", "booked, checked in, checked out, reviewed", "nightly rate", "hotel"),
    ("Parcel", "a parcel", "labelled, scanned, sorted, delivered", "weight", "sorting hub"),
    ("Warehouse", "a warehouse", "received, put away, picked, dispatched", "units in stock", "warehouse"),
    ("Subscription", "a subscription", "trial, active, past due, cancelled", "monthly revenue", "account"),
    ("Recipe", "a recipe", "prep, cook, rest, serve", "calories", "kitchen"),
    ("Workout", "a workout", "warm-up, main set, cool-down, stretch", "calories burned", "gym"),
    ("Lease", "a lease", "applied, signed, active, renewed", "monthly rent", "property"),
    ("Tenant", "a tenant", "applied, screened, moved in, renewed", "rent owed", "building"),
    ("Vehicle", "a vehicle", "booked, inspected, serviced, returned", "mileage", "garage"),
    ("Fleet", "a fleet", "dispatched, en route, idle, maintenance", "vehicles on the road", "yard"),
    ("Driver", "a driver", "on shift, driving, break, off duty", "hours driven", "route"),
    ("Ticket", "a support ticket", "opened, assigned, waiting, resolved", "hours open", "help desk"),
    ("Incident", "an incident", "detected, triaged, mitigated, resolved", "minutes of downtime", "data centre"),
    ("Deployment", "a deployment", "built, tested, staged, released", "error rate", "cluster"),
    ("Server", "a server", "provisioned, healthy, degraded, retired", "CPU load", "rack"),
    ("Campaign", "a marketing campaign", "planned, launched, running, ended", "click-through rate", "channel"),
    ("Lead", "a sales lead", "new, contacted, qualified, won", "deal value", "territory"),
    ("Deal", "a sales deal", "prospect, proposal, negotiation, closed", "contract value", "region"),
    ("Expense", "an expense claim", "submitted, reviewed, approved, reimbursed", "amount claimed", "cost centre"),
    ("Budget", "a budget", "drafted, approved, in use, closed", "amount left", "department"),
    ("Grant", "a grant", "applied, shortlisted, awarded, reported", "amount awarded", "funder"),
    ("Loan", "a loan", "applied, approved, disbursed, repaid", "balance owed", "bank"),
    ("Portfolio", "an investment portfolio", "funded, invested, rebalanced, withdrawn", "portfolio value", "market"),
    ("Crop", "a crop", "sown, sprouted, flowering, harvested", "yield per hectare", "field"),
    ("Harvest", "a harvest", "planned, picking, weighed, stored", "tonnes picked", "farm"),
    ("Energy", "energy use", "metered, billed, paid, compared", "kilowatt-hours", "home"),
    ("Solar", "a solar array", "installed, producing, exporting, offline", "kilowatts produced", "roof"),
    ("Battery", "a home battery", "charging, full, discharging, empty", "charge level", "garage"),
    ("Water", "water use", "metered, billed, paid, compared", "litres used", "home"),
    ("Course", "a course", "enrolled, in progress, assessed, completed", "grade", "classroom"),
    ("Student", "a student", "enrolled, attending, examined, graduated", "attendance", "school"),
    ("Lesson", "a lesson", "planned, taught, reviewed, archived", "minutes taught", "classroom"),
    ("Exam", "an exam", "scheduled, sat, marked, published", "average score", "exam hall"),
    ("Library", "a library loan", "reserved, borrowed, due, returned", "days overdue", "library"),
    ("Event", "an event", "announced, tickets on sale, sold out, held", "tickets sold", "venue"),
    ("Concert", "a concert", "announced, on sale, doors open, finished", "seats sold", "arena"),
    ("Trip", "a trip", "planned, booked, travelling, home", "trip cost", "destination"),
    ("Booking", "a booking", "requested, confirmed, checked in, completed", "booking value", "front desk"),
    ("Restaurant", "a restaurant table", "reserved, seated, ordered, paid", "bill total", "dining room"),
    ("Delivery", "a food delivery", "ordered, cooking, on the way, delivered", "minutes to arrival", "kitchen"),
    ("Repair", "a repair job", "reported, scheduled, fixing, done", "repair cost", "workshop"),
    ("Inspection", "a safety inspection", "scheduled, in progress, findings, signed off", "issues found", "site"),
    ("Project", "a project", "scoping, building, testing, shipped", "percent complete", "team"),
    ("Sprint", "a sprint", "planning, in progress, review, done", "story points", "board"),
    ("Hiring", "a hiring pipeline", "applied, screened, interviewed, hired", "open roles", "company"),
    ("Candidate", "a job candidate", "applied, phone screen, onsite, offer", "interview score", "recruiting team"),
    ("Employee", "an employee", "onboarding, active, on leave, departed", "days of leave left", "office"),
    ("Timesheet", "a timesheet", "open, submitted, approved, paid", "hours logged", "team"),
    ("Insurance", "an insurance claim", "filed, assessed, approved, paid out", "claim amount", "insurer"),
    ("Pharmacy", "a prescription", "prescribed, filled, picked up, refilled", "doses left", "pharmacy"),
    ("Appointment", "an appointment", "requested, confirmed, attended, followed up", "minutes waiting", "clinic"),
    ("Garden", "a garden bed", "planted, watered, growing, picked", "soil moisture", "garden"),
    ("Pet", "a pet", "adopted, vaccinated, check-up, healthy", "weight", "vet"),
    ("Weather", "the weather", "forecast, watch, warning, clear", "temperature", "town"),
    ("Air", "air quality", "good, moderate, unhealthy, hazardous", "particles per cubic metre", "city"),
    ("Traffic", "road traffic", "clear, slow, jammed, closed", "minutes of delay", "road"),
    ("Transit", "a bus or train line", "scheduled, boarding, departed, arrived", "minutes to the next one", "station"),
    ("Charging", "an electric-car charge", "plugged in, charging, full, unplugged", "kilowatt-hours added", "charging station"),
    ("Vendor", "a vendor", "onboarded, active, under review, offboarded", "amount spent", "supplier"),
    ("Contract", "a contract", "drafted, negotiated, signed, renewed", "contract value", "legal team"),
    ("Donation", "a donation drive", "launched, collecting, matched, closed", "amount raised", "charity"),
    ("Survey", "a survey", "drafted, sent, collecting, analysed", "response rate", "audience"),
    ("Review", "a product review", "submitted, moderated, published, answered", "star rating", "store"),
    ("Inventory", "an inventory count", "planned, counting, reconciled, closed", "items counted", "stockroom"),
    ("Production", "a production batch", "scheduled, running, inspected, packed", "units made", "factory"),
    ("Machine", "a factory machine", "running, idle, fault, maintenance", "uptime", "factory floor"),
    ("Sensor", "a sensor", "online, reading, alert, offline", "latest reading", "plant"),
    ("Podcast", "a podcast episode", "recorded, edited, published, promoted", "downloads", "studio"),
    ("Video", "a video", "uploaded, processing, published, trending", "views", "channel"),
]

# kind: (suffix, about with {thing}/{stages}/{metric}/{place}, props, template)
T, N, C, B, TS, NS, R, I, P, W, PT = "text", "number", "choice", "flag", "texts", "numbers", "rows", "items", "bind", "action", "points"


def prop(name, kind, required=False, limit=0, low=0, choices=(), about="", fields=()):
    return {"name": name, "kind": kind, "required": required, "limit": limit, "low": low, "choices": list(choices), "about": about,
            "fields": [dict(f) for f in fields]}


def field(name, kind, required=False, limit=0, low=0, choices=()):
    return {"name": name, "kind": kind, "required": required, "limit": limit, "low": low, "choices": list(choices)}


STEP_FIELDS = [field("label", T, True, 200), field("status", C, False, 0, 0, ["pending", "running", "done", "failed", "cancelled"]), field("detail", T, False, 300)]
PLACE_FIELDS = [field("lat", N, True, 90, -90), field("lon", N, True, 180, -180), field("label", T, False, 100)]

KINDS = [
    ("Timeline", "{Thing}'s stages top to bottom ({stages}), each with its status and a detail line",
     [prop("title", T, True, 120), prop("steps", I, True, 12, 1, about="the stages in order", fields=STEP_FIELDS)],
     {"component": "Card", "title": "${title}", "children": [{"component": "Timeline", "steps": "${steps}"}]}),
    ("MapCard", "{thing}'s places on a small map: named pins for each {place}",
     [prop("title", T, True, 120), prop("places", I, True, 20, 1, about="the pins", fields=PLACE_FIELDS)],
     {"component": "Card", "title": "${title}", "children": [{"component": "MapView", "places": "${places}"}]}),
    ("RouteMap", "the route {thing} travels, drawn as a line on a map with its start and end",
     [prop("title", T, True, 120), prop("route", PT, True, 500, about="the route as [latitude, longitude] pairs")],
     {"component": "Card", "title": "${title}", "children": [{"component": "MapView", "route": "${route}"}]}),
    ("Summary", "a one-card summary of {thing}: the {metric} in big type, a note, and a short table of the parts",
     [prop("title", T, True, 120), prop("total", T, True, 40, about="the {metric}"), prop("note", T, False, 120),
      prop("rows", R, False, 20, 4, about="each row: a part and its amount")],
     {"component": "Card", "title": "${title}", "children": [{"component": "KpiView", "label": "${title}", "value": "${total}", "note": "${note}"},
                                                              {"component": "Table", "columns": ["Part", "Amount"], "rows": "${rows}"}]}),
    ("StatusBadge", "a small coloured pill with {thing}'s current status ({stages})",
     [prop("status", T, True, 40), prop("hue", N, False, 6, 0, about="0 quiet, 1-6 the data colours")],
     {"component": "Chip", "text": "${status}", "hue": "${hue}"}),
    ("KpiTile", "a tile with {thing}'s {metric} as a headline number, its change and a small trend line",
     [prop("label", T, True, 80), prop("value", T, True, 40), prop("change", T, False, 80, about="e.g. +4% this week"),
      prop("trend", NS, False, 60, about="recent values, oldest first")],
     {"component": "KpiView", "label": "${label}", "value": "${value}", "note": "${change}", "spark": "${trend}"}),
    ("TrendChart", "{thing}'s {metric} over time as a line chart, one point per period",
     [prop("title", T, True, 120), prop("periods", TS, True, 60, 1, about="one label per point, e.g. months"), prop("values", NS, True, 60)],
     {"component": "Card", "title": "${title}", "children": [{"component": "ChartView", "kind": "line", "labels": "${periods}", "values": "${values}"}]}),
    ("ComparisonChart", "bars comparing the {metric} of several {thing_plain}s side by side, one bar each",
     [prop("title", T, True, 120), prop("names", TS, True, 30, 1, about="one per bar"), prop("values", NS, True, 30)],
     {"component": "Card", "title": "${title}", "children": [{"component": "ChartView", "kind": "bar", "labels": "${names}", "values": "${values}"}]}),
    ("Sparkline", "a tiny inline line of {thing}'s recent {metric} readings with a label",
     [prop("label", T, True, 80), prop("values", NS, True, 200)],
     {"component": "Sparkline", "label": "${label}", "values": "${values}"}),
    ("Table", "a table listing {thing_plain}s, one row each, under column titles you choose",
     [prop("title", T, True, 120), prop("columns", TS, True, 8, 1), prop("rows", R, True, 50, 8)],
     {"component": "Card", "title": "${title}", "children": [{"component": "Table", "columns": "${columns}", "rows": "${rows}"}]}),
    ("Schedule", "{thing}'s upcoming slots as a when / what / where table",
     [prop("title", T, True, 120), prop("rows", R, True, 30, 3, about="each row: when, what, where")],
     {"component": "Card", "title": "${title}", "children": [{"component": "Table", "columns": ["When", "What", "Where"], "rows": "${rows}"}]}),
    ("Gauge", "a gauge showing how full or how far {thing}'s {metric} is, 0 to 100, with a figure",
     [prop("label", T, True, 80), prop("percent", N, True, 100, 0), prop("figure", T, False, 60, about="the number in words, e.g. 72 of 100")],
     {"component": "Meter", "label": "${label}", "value": "${percent}", "figure": "${figure}"}),
    ("ProgressCard", "how far along {thing} is, as a progress bar under a title with the current stage",
     [prop("title", T, True, 120), prop("percent", N, True, 100, 0), prop("stage", T, False, 80, about="one of: {stages}")],
     {"component": "Card", "title": "${title}", "children": [{"component": "ProgressBar", "value": "${percent}", "label": "${stage}"}]}),
    ("AlertBanner", "a banner warning about a problem with {thing} at the {place}",
     [prop("title", T, True, 120), prop("message", T, True, 400), prop("level", C, False, choices=["info", "warn"])],
     {"component": "Alert", "title": "${title}", "text": "${message}", "tone": "${level}"}),
    ("ApprovalCard", "asks the user to approve or reject {thing}, with the details and the button labels",
     [prop("title", T, True, 120), prop("details", T, False, 600), prop("approve_label", T, False, 30), prop("reject_label", T, False, 30)],
     {"component": "Confirm", "title": "${title}", "text": "${details}", "approve": "${approve_label}", "reject": "${reject_label}"}),
    ("DetailCard", "{thing}'s details: a title, a subtitle and a paragraph of description",
     [prop("title", T, True, 120), prop("subtitle", T, False, 160), prop("body", T, True, 1500)],
     {"component": "Card", "title": "${title}", "subtitle": "${subtitle}", "children": [{"component": "Paragraph", "text": "${body}"}]}),
    ("Breadcrumb", "the trail of where the user is inside {thing}'s screens, as clickable crumbs",
     [prop("crumbs", TS, True, 8, 1), prop("action", W, False, about="reported when a crumb is used")],
     {"component": "Breadcrumbs", "items": "${crumbs}", "action": "${action}"}),
    ("ActionBar", "a row of {thing}'s two main actions as buttons under a title",
     [prop("title", T, True, 120), prop("primary", T, True, 40), prop("primary_action", W, True),
      prop("secondary", T, False, 40), prop("secondary_action", W, False)],
     {"component": "Card", "title": "${title}", "children": [{"component": "HStack", "children": [
         {"component": "Button", "label": "${primary}", "action": "${primary_action}", "style": "prominent"},
         {"component": "Button", "label": "${secondary}", "action": "${secondary_action}"}]}]}),
    ("FilterPicker", "a segmented control that filters {thing_plain}s by stage ({stages})",
     [prop("label", T, False, 80), prop("options", TS, True, 8, 2), prop("bind", P, True)],
     {"component": "Segmented", "label": "${label}", "options": "${options}", "bind": "${bind}"}),
    ("SearchField", "a text box to search {thing_plain}s by name",
     [prop("placeholder", T, False, 120), prop("bind", P, True)],
     {"component": "TextField", "placeholder": "${placeholder}", "bind": "${bind}"}),
    ("Checklist", "a checklist of the things to do for {thing}, each ticked done or pending",
     [prop("title", T, True, 120), prop("tasks", I, True, 20, 1, about="the tasks", fields=STEP_FIELDS)],
     {"component": "Disclosure", "title": "${title}", "open": True, "children": [{"component": "Timeline", "steps": "${tasks}"}]}),
    ("Dashboard", "three of {thing}'s key numbers side by side in one row of tiles",
     [prop("title", T, True, 120), prop("first_label", T, True, 60), prop("first_value", T, True, 30), prop("second_label", T, True, 60),
      prop("second_value", T, True, 30), prop("third_label", T, True, 60), prop("third_value", T, True, 30)],
     {"component": "Card", "title": "${title}", "children": [{"component": "Grid", "columns": 3, "children": [
         {"component": "KpiView", "label": "${first_label}", "value": "${first_value}"},
         {"component": "KpiView", "label": "${second_label}", "value": "${second_value}"},
         {"component": "KpiView", "label": "${third_label}", "value": "${third_value}"}]}]}),
    ("NotesPanel", "free-form notes about {thing} in formatted text (headings, lists, bold)",
     [prop("title", T, True, 120), prop("notes", T, True, 4000, about="Markdown")],
     {"component": "Card", "title": "${title}", "children": [{"component": "Markdown", "text": "${notes}"}]}),
    ("SettingToggle", "an on/off switch for one of {thing}'s settings",
     [prop("label", T, True, 120), prop("bind", P, True)],
     {"component": "Toggle", "label": "${label}", "bind": "${bind}"}),
    ("ScoreCard", "{thing}'s score out of 100 as a meter with a one-word verdict pill",
     [prop("title", T, True, 120), prop("score", N, True, 100, 0), prop("verdict", T, True, 30, about="e.g. Good, Fair, Poor")],
     {"component": "Card", "title": "${title}", "children": [{"component": "Meter", "label": "Score", "value": "${score}"},
                                                              {"component": "Chip", "text": "${verdict}", "hue": 3}]}),
]


def fill(s, d):
    name, thing, stages, metric, place = d
    plain = thing.split(" ", 1)[1] if thing.split(" ", 1)[0] in ("a", "an", "the") else thing
    return (s.replace("{Thing}", thing[0].upper() + thing[1:]).replace("{thing_plain}", plain).replace("{thing}", thing)
            .replace("{stages}", stages).replace("{metric}", metric).replace("{place}", place))


def components():
    pairs = [(d, k) for d in DOMAINS for k in KINDS]
    rng = random.Random(SEED)
    rng.shuffle(pairs)
    out = []
    for d, (suffix, about, props, template) in pairs[: 1000 - BUILTINS]:
        props = json.loads(fill(json.dumps(props), d))
        out.append({"name": d[0] + suffix, "about": fill(about, d), "props": props, "template": json.dumps(template, separators=(",", ":"))})
    return out


def main():
    comps = components()
    names = [c["name"] for c in comps]
    assert len(set(names)) == len(names) == 1000 - BUILTINS
    assert all(3 <= len(n) <= 40 for n in names), [n for n in names if len(n) > 40]
    doc = {"what": "goal 106 C4's app components (composed), generated by docs/goals/106/c4_catalog.py, seed %d" % SEED,
           "seed": SEED, "count": len(comps), "components": comps}
    (HERE / "c4-catalog.json").write_text(json.dumps(doc, indent=0, ensure_ascii=False) + "\n")
    print("c4-catalog.json: %d app components (%d domains x %d kinds, shuffled with seed %d)" % (len(comps), len(DOMAINS), len(KINDS), SEED))


if __name__ == "__main__":
    main()
