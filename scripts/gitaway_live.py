"""A local GitAway (travelos) for the Pocket Companion's checks (goal 92): its real `GET /api/companion`, served offline on this machine.

Run inside travelos's own environment (it imports travelos's main.py), from any folder:

    pixi run --manifest-path ~/Projects/travelos/pixi.toml python scripts/gitaway_live.py serve --port 5092 --data /tmp/ga [--now 2026-12-04T11:50:00Z] [--host 127.0.0.1]
    pixi run --manifest-path ~/Projects/travelos/pixi.toml python scripts/gitaway_live.py seed --port 5092 --data /tmp/ga      → prints `COOKIE: <Cookie header>`
    pixi run --manifest-path ~/Projects/travelos/pixi.toml python scripts/gitaway_live.py fixture --out tests/fixtures/companion   (the two snapshots tests/test_companion_sync.mojo reads)

`serve` is travelos's own app (main.make_app) under uvicorn, set up the way its tests are (a throwaway data folder, the local dev sign-in, no showcase,
no AI or Google keys from a .env, MET Norway off) and offline: the geocoder's fetch refuses, so nothing leaves this machine. `--now` freezes its clock
(catalog.now_utc) so a check's phone and server agree on the trip's day. `seed` signs a family in through the dev sign-in (POST /signin, 127.0.0.1 only),
imports a Lisbon trip (POST /trips/import/save), adds three plans (POST /trip/plan/write), saves a phone number (POST /family/phone) and writes the places
into the family's map cache, as the web's Map would after looking them up; it prints the session cookie the phone sends. Nothing here edits travelos.
"""

import argparse
import os
import sys
import tempfile
from pathlib import Path

TRAVELOS = Path(os.environ.get("TRAVELOS", Path.home() / "Projects/travelos"))
EMAIL = "companion.check@example.com"

# A trip booked elsewhere and imported: the template's shape (docs/trip-template.md), Lisbon, three days. Names and codes are made up for the check.
LISBON = """trip:
  title: Lisbon with the kids
  destination: Lisbon
  start: 2026-12-04
  end: 2026-12-06
  booked_on: Expedia
  timezone: Europe/Lisbon

travelers:
  - name: Ari
    email: companion.check@example.com
  - name: Sam
    email: sam.companion@example.com

flights:
  - airline: TAP Air Portugal
    number: TP 1325
    from: ORY
    to: LIS
    depart: 2026-12-04 06:05
    arrive: 2026-12-04 07:40
    confirmation: K7Q2XM
    seats: 14C, 14D
  - airline: TAP Air Portugal
    number: TP 1338
    from: LIS
    to: ORY
    depart: 2026-12-06 20:40
    arrive: 2026-12-07 00:05
    confirmation: K7Q2XM

hotel:
  name: AlmaLusa Baixa/Chiado
  address: Praça do Município 21, 1100-365 Lisboa
  check_in: 2026-12-04 15:00
  check_out: 2026-12-06 11:00
  confirmation: "HB-48213"
  room: Double, city view

notes: |
  Made up for the Pocket Companion's check.
"""
# (title, day index, start, end, kind): the web's own plan writes (tripcal kinds)
PLANS = [("Castelo de São Jorge", 0, 9 * 60 + 30, 11 * 60, "culture"), ("Miradouro de Santa Luzia", 0, 12 * 60 + 30, 13 * 60 + 30, "outdoors"),
         ("Pastéis de Belém", 1, 12 * 60, 12 * 60 + 45, "food")]
# where the map cache says they are (public landmarks), keyed as tripgeo and companion.py look them up
PLACES = {"Castelo de São Jorge, Lisbon": (38.7139, -9.1335), "Miradouro de Santa Luzia, Lisbon": (38.7118, -9.1302), "Pastéis de Belém, Lisbon": (38.6975, -9.2032),
          "AlmaLusa Baixa/Chiado, Praça do Município 21, 1100-365 Lisboa": (38.7079, -9.1395)}


def environment(data):
    """What travelos's tests set before main is imported (tests/conftest.py), for a server on this machine only."""
    os.environ["GITAWAY_DATA_DIR"] = str(Path(data).resolve())
    os.environ["GITAWAY_DEV_LOGIN"] = "1"
    os.environ["DB_TYPE"] = "SQLITE"
    os.environ["DB_NAME"] = "app_host"
    os.environ["GITAWAY_SHOWCASE"] = "0"
    for key in ("GOOGLE_CLIENT_ID", "GOOGLE_CLIENT_SECRET", "AZURE_OPENAI_API_KEY", "AZURE_OPENAI_ENDPOINT", "AZURE_OPENAI_DEPLOYMENT", "AZURE_OPENAI_API_VERSION",
                "AZURE_OPENAI_TRANSCRIBE_DEPLOYMENT", "SARVAM_API_KEY", "GITAWAY_AI_TRANSCRIBE_PROVIDER", "ANTHROPIC_API_KEY", "LITEAPI_KEY", "GOOGLE_MAPS_API_KEY",
                "GITAWAY_VAPID_PUBLIC", "GITAWAY_VAPID_PRIVATE", "GITAWAY_VAPID_SUBJECT", "MET_NORWAY_TERMS_ACCEPTED", "STRIPE_SECRET_KEY"):
        os.environ[key] = ""  # (empty, not removed: fh-saas fills a missing key from a .env)
    for key in [k for k in os.environ if k.startswith(("GITAWAY_AI_", "APPLE_PASS", "GOOGLE_WALLET", "SMTP_"))]:
        os.environ[key] = ""
    os.environ.pop("GITAWAY_ENV", None)
    os.environ.pop("RAILWAY_ENVIRONMENT", None)
    sys.path.insert(0, str(TRAVELOS))


def offline():
    """Nothing leaves this machine: the geocoder (Nominatim) and the drive router refuse."""
    from gitaway import geo

    def refuse(*a, **k):
        raise OSError("gitaway_live: offline")
    geo.fetch = refuse


def freeze(now):
    if not now:
        return
    from datetime import datetime
    from gitaway import catalog
    at = datetime.fromisoformat(now.replace("Z", "+00:00"))
    catalog.now_utc = lambda: at


def serve(args):
    args.data = str(Path(args.data).resolve())
    environment(args.data)
    import main  # noqa: F401 (moves to the data folder, builds the app)
    offline()
    freeze(args.now)
    import uvicorn
    print(f"GITAWAY: serving http://{args.host}:{args.port} data={args.data} now={args.now or 'real'}", flush=True)
    uvicorn.run(main.app, host=args.host, port=args.port, log_level="warning")


def seed(args):
    args.data = str(Path(args.data).resolve())
    import httpx
    base = f"http://127.0.0.1:{args.port}"
    with httpx.Client(base_url=base, follow_redirects=False, timeout=30) as c:
        r = c.post("/signin", data={"email": EMAIL, "next": "/", "intent": "save"})
        assert r.status_code in (302, 303), f"sign in: {r.status_code} {r.text[:200]}"
        r = c.post("/trips/import/save", data={"text": LISBON})
        assert r.status_code == 303, f"import: {r.status_code} {r.text[:300]}"
        for title, day, start, end, kind in PLANS:
            r = c.post("/trip/plan/write", data={"op": "add", "day": str(day), "start": str(start), "end": str(end), "title": title, "kind": kind})
            assert r.status_code == 200, f"plan {title}: {r.status_code} {r.text[:200]}"
        r = c.post("/family/phone", data={"phone": "+1 415 555 0123"})
        assert r.status_code == 303, f"phone: {r.status_code}"
        cookie = "; ".join(f"{k}={v}" for k, v in c.cookies.items())
    environment(args.data)
    import main  # noqa: F401
    from gitaway import auth, geo
    holder = {}
    auth.sign_in_dev(holder, EMAIL)
    with geo.cache_scope(holder) as db:
        for place, (lat, lon) in PLACES.items():
            geo._put(db, "place", geo._norm(geo.as_place(place)), lat=lat, lon=lon, data=place)
    print(f"COOKIE: {cookie}", flush=True)


def fixture(args):
    """The two snapshots tests/test_companion_sync.mojo reads, made by travelos's own route in its test client: the showcase's sample
    trip (booked from the sample catalog), and the imported Lisbon trip on its first day at 11:50 UTC (12:50 is not on a clock here:
    Lisbon is UTC in December), its places in the map cache."""
    out = Path(args.out).resolve()  # (before main moves the process into its data folder)
    data = tempfile.mkdtemp(prefix="gitaway-companion-")
    environment(data)
    os.environ["GITAWAY_SHOWCASE"] = ""
    import main  # noqa: F401
    offline()
    freeze("2026-12-04T11:50:00Z")
    from starlette.testclient import TestClient
    from gitaway import auth, catalog, geo, session as ses
    out.mkdir(parents=True, exist_ok=True)
    sample = TestClient(main.app, client=("127.0.0.1", 50000))
    sample.post("/signin", data={"email": "sample.check@example.com", "next": "/", "intent": "save"}, follow_redirects=False)
    holder = {}
    auth.sign_in_dev(holder, "sample.check@example.com")
    ses.book(holder, catalog.quote("f1", "h1", None, catalog.stay_pick("h1", None, None, catalog.SAMPLE_TRIP), catalog.SAMPLE_TRIP,
                                   catalog.flight_pick("f1", None, None, catalog.SAMPLE_TRIP)))
    r = sample.get("/api/companion")
    assert r.status_code == 200, r.text[:300]
    (out / "sample-la.json").write_text(r.text)
    lis = TestClient(main.app, client=("127.0.0.1", 50001))
    lis.post("/signin", data={"email": EMAIL, "next": "/", "intent": "save"}, follow_redirects=False)
    assert lis.post("/trips/import/save", data={"text": LISBON}, follow_redirects=False).status_code == 303
    for title, day, start, end, kind in PLANS:
        assert lis.post("/trip/plan/write", data={"op": "add", "day": str(day), "start": str(start), "end": str(end), "title": title, "kind": kind}).status_code == 200
    lis.post("/family/phone", data={"phone": "+1 415 555 0123"}, follow_redirects=False)
    holder = {}
    auth.sign_in_dev(holder, EMAIL)
    with geo.cache_scope(holder) as db:
        for place, (lat, lon) in PLACES.items():
            geo._put(db, "place", geo._norm(geo.as_place(place)), lat=lat, lon=lon, data=place)
    r = lis.get("/api/companion")
    assert r.status_code == 200, r.text[:300]
    (out / "lisbon.json").write_text(r.text)
    print(f"FIXTURES: {out}/sample-la.json {out}/lisbon.json", flush=True)


if __name__ == "__main__":
    ap = argparse.ArgumentParser()
    sub = ap.add_subparsers(dest="cmd", required=True)
    s = sub.add_parser("serve")
    s.add_argument("--port", type=int, default=5092)
    s.add_argument("--host", default="127.0.0.1")
    s.add_argument("--data", required=True)
    s.add_argument("--now", default="")
    s = sub.add_parser("seed")
    s.add_argument("--port", type=int, default=5092)
    s.add_argument("--data", required=True)
    s = sub.add_parser("fixture")
    s.add_argument("--out", required=True)
    a = ap.parse_args()
    {"serve": serve, "seed": seed, "fixture": fixture}[a.cmd](a)
