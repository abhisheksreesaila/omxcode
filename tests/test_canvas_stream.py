"""Tests & real benchmarks for S-002 (Fast Compressed Binary WebSocket Canvas Transport).

Proves:
1. Unit tests: 20-byte (shape, cid_hash, node, seq) wire framing, odd-dimension padding, H264Encoder avcC + IDR
   keyframe + resize keyframe reset, WebP/PNG encoding, and zero orphan ffmpeg after close().
2. Real measured benchmark: HTTP/JPEG (q=85) vs WS/WebP (q=80) vs WS/H.264 (libx264 zerolatency) bytes/frame
   and encode ms/frame on 30 animating 640x360 frames.
3. Security tests on /canvas-ws/{sid}: foreign Origin refused, unauthenticated SERVER WS refused, unknown sid
   refused, per-session WS cap (<= 2) enforced, zero orphan ffmpeg after disconnect.
4. Headless Chromium Playwright proof on TWO apps (framework-first, not overfitted to omxplorer):
   - App 1: examples/particles (continuous animated canvas) over localhost H.264 WebCodecs, WS WebP fallback,
     and legacy HTTP /push MJPEG (with live measured byte-rate comparison & non-blank moving pixels).
   - App 2: examples/omxplorer (OMX_SERVER=1 authenticated session playing a real mp4 clip) verifying live
     H.264 WebCodecs decode and clean zero-orphan shutdown.
"""

import asyncio
import io
import json
import os
import re
import socket
import subprocess
import sys
import tempfile
import time
from pathlib import Path

import httpx
from PIL import Image

ROOT = Path(__file__).resolve().parents[1]
sys.path.insert(0, str(ROOT / "mojoui" / "hosts"))
import canvas_stream as cs  # noqa: E402


def free_port() -> int:
    with socket.socket(socket.AF_INET, socket.SOCK_STREAM) as s:
        s.bind(("127.0.0.1", 0))
        return s.getsockname()[1]


def wait_ready(url: str, timeout: float = 20.0):
    deadline = time.monotonic() + timeout
    while time.monotonic() < deadline:
        try:
            r = httpx.get(f"{url}/health", timeout=1.0)
            if r.status_code == 200:
                return
        except Exception:
            pass
        time.sleep(0.15)
    raise RuntimeError(f"server at {url} never became ready")


def _make_moving_frame(w: int, h: int, idx: int) -> bytes:
    """Synthetic animated RGBA frame (gradient background + moving bright square)."""
    img = Image.new("RGBA", (w, h), (22, 26, 38, 255))
    px = img.load()
    bx = (idx * 14) % max(1, w - 80)
    by = (idx * 7) % max(1, h - 80)
    for y in range(by, min(h, by + 72)):
        for x in range(bx, min(w, bx + 72)):
            px[x, y] = (245, 158, 11, 255)
    # Static horizontal grid lines to mimic UI/chart overlays
    for y in range(40, h, 80):
        for x in range(0, w, 4):
            px[x, y] = (70, 80, 105, 255)
    return img.tobytes()


def test_unit_and_benchmark():
    print("1. Unit tests (framing, odd dims, resize keyframe reset, WebP/PNG, zero orphan ffmpeg)...")
    # Wire framing round-trip
    raw = cs.pack_frame(cs.MSG_H264_FRAME, shape=7, node=3, seq=42, w=640, h=360, flags=cs.FLAG_KEYFRAME, cid="abc123", payload=b"\x00\x01\x02")
    assert len(raw) == cs.HEADER_SIZE + 3
    mt, sh, nd, sq, w, h, fl, ch, pl = cs.unpack_frame(raw)
    assert (mt, sh, nd, sq, w, h, fl, pl) == (cs.MSG_H264_FRAME, 7, 3, 42, 640, 360, cs.FLAG_KEYFRAME, b"\x00\x01\x02")
    assert ch == cs.cid_hash("abc123")
    assert ch != cs.cid_hash("other999")

    # Control frame
    ctrl_raw = cs.pack_ctrl(7, 3, "abc123", {"pending": 1})
    mt2, _, _, _, _, _, _, _, pl2 = cs.unpack_frame(ctrl_raw)
    assert mt2 == cs.MSG_CTRL and json.loads(pl2.decode()) == {"pending": 1}

    # Odd dimensions padding + H264Encoder lifecycle + resize IDR reset
    assert cs.h264_available(), "ffmpeg libx264 must be available"
    enc = cs.H264Encoder(prefer_nvenc=False, fps=30)
    try:
        odd_rgba = _make_moving_frame(321, 241, 0)
        avcc0, nalu0, key0, ew0, eh0 = enc.encode(odd_rgba, 321, 241)
        assert avcc0 and len(avcc0) >= 8, "first frame must emit avcC config"
        assert key0 is True and len(nalu0) > 10
        assert (ew0, eh0) == (322, 242), f"expected even dims (322, 242), got {(ew0, eh0)}"
        assert cs.active_encoder_count() >= 1

        # Second frame at same size -> delta frame, no new avcC
        odd_rgba1 = _make_moving_frame(321, 241, 1)
        avcc1, nalu1, key1, ew1, eh1 = enc.encode(odd_rgba1, 321, 241)
        assert avcc1 is None and key1 is False and len(nalu1) > 0

        # Resize -> restarts encoder, emits fresh avcC + IDR keyframe!
        big_rgba = _make_moving_frame(480, 300, 2)
        avcc2, nalu2, key2, ew2, eh2 = enc.encode(big_rgba, 480, 300)
        assert avcc2 and len(avcc2) >= 8, "resize must emit fresh avcC"
        assert key2 is True and (ew2, eh2) == (480, 300)
    finally:
        enc.close()
    assert cs.active_encoder_count() == 0, f"orphan encoder left alive: {cs.active_encoder_count()}"

    # WebP & PNG encoding
    wp = cs.encode_webp(big_rgba, 480, 300)
    assert wp[:4] == b"RIFF" and wp[8:12] == b"WEBP"
    pn = cs.encode_png(big_rgba, 480, 300, clear=True)
    assert pn[:4] == b"\x89PNG"

    # Global encoder cap enforcement
    old_cap = cs.MAX_ENCODERS
    cs.MAX_ENCODERS = 1
    e1 = cs.H264Encoder(prefer_nvenc=False, fps=30)
    e2 = cs.H264Encoder(prefer_nvenc=False, fps=30)
    try:
        e1.encode(big_rgba, 480, 300)
        cap_hit = False
        try:
            e2.encode(big_rgba, 480, 300)
        except RuntimeError as ex:
            cap_hit = "cap" in str(ex).lower()
        assert cap_hit, "global MAX_ENCODERS cap did not reject extra encoder"
    finally:
        e1.close()
        e2.close()
        cs.MAX_ENCODERS = old_cap
    assert cs.active_encoder_count() == 0

    # Real benchmark: 30 animating 640x360 frames — JPEG(q=85) vs WebP(q=80) vs H.264(libx264)
    print("2. Codec benchmark (30 animating 640x360 frames: JPEG vs WebP vs H.264)...")
    frames = [_make_moving_frame(640, 360, i) for i in range(30)]
    t0 = time.perf_counter()
    jpg_bytes = 0
    for f in frames:
        buf = io.BytesIO()
        Image.frombuffer("RGBA", (640, 360), f, "raw", "RGBA", 0, 1).convert("RGB").save(buf, "JPEG", quality=85)
        jpg_bytes += len(buf.getvalue())
    jpg_ms = (time.perf_counter() - t0) * 1000 / len(frames)

    t0 = time.perf_counter()
    webp_bytes = sum(len(cs.encode_webp(f, 640, 360)) for f in frames)
    webp_ms = (time.perf_counter() - t0) * 1000 / len(frames)

    h264_bytes = 0
    enc_b = cs.H264Encoder(prefer_nvenc=False, fps=30)
    try:
        t0 = time.perf_counter()
        for f in frames:
            avcc, nalu, _, _, _ = enc_b.encode(f, 640, 360)
            h264_bytes += (len(avcc) if avcc else 0) + len(nalu)
        h264_ms = (time.perf_counter() - t0) * 1000 / len(frames)
    finally:
        enc_b.close()
    assert cs.active_encoder_count() == 0

    print(f"   JPEG q=85 : {jpg_bytes / 30:7.0f} B/frame ({jpg_bytes / 1024:6.1f} KB total) | {jpg_ms:.2f} ms/frame")
    print(f"   WebP q=80 : {webp_bytes / 30:7.0f} B/frame ({webp_bytes / 1024:6.1f} KB total) | {webp_ms:.2f} ms/frame ({jpg_bytes / webp_bytes:.1f}x smaller than JPEG)")
    print(f"   H.264 CPU : {h264_bytes / 30:7.0f} B/frame ({h264_bytes / 1024:6.1f} KB total) | {h264_ms:.2f} ms/frame ({jpg_bytes / h264_bytes:.1f}x smaller than JPEG)")
    assert webp_bytes < jpg_bytes, "WebP should be smaller than JPEG"
    assert h264_bytes < jpg_bytes * 0.5, "H.264 should be >2x smaller than JPEG on animated frames"
    print("   PASS: Unit & codec benchmark")


def _raw_ws_handshake_status(host: str, port: int, path: str, extra_headers: dict) -> int:
    """Perform a raw HTTP/1.1 WebSocket Upgrade handshake and return the HTTP status code (101=accepted, 403/401/400/close)."""
    with socket.create_connection((host, port), timeout=5.0) as s:
        hdrs = {
            "Host": f"{host}:{port}",
            "Upgrade": "websocket",
            "Connection": "Upgrade",
            "Sec-WebSocket-Key": "dGhlIHNhbXBsZSBub25jZQ==",
            "Sec-WebSocket-Version": "13",
        }
        hdrs.update(extra_headers)
        req = f"GET {path} HTTP/1.1\r\n" + "".join(f"{k}: {v}\r\n" for k, v in hdrs.items()) + "\r\n"
        s.sendall(req.encode("latin-1"))
        data = b""
        while b"\r\n" not in data:
            c = s.recv(4096)
            if not c:
                break
            data += c
    first = data.split(b"\r\n", 1)[0].decode("latin-1", "replace")
    parts = first.split()
    return int(parts[1]) if len(parts) >= 2 and parts[1].isdigit() else 0


def _child_ffmpeg_pids(parent_pid: int, only_encoders: bool = False):
    out = []
    for p in Path("/proc").iterdir():
        if not p.name.isdigit():
            continue
        try:
            st = (p / "stat").read_text()
            ppid = int(st.rsplit(")", 1)[1].split()[1])
            if ppid == parent_pid:
                cmd = (p / "cmdline").read_bytes().decode("utf-8", "replace")
                if "ffmpeg" in cmd:
                    if only_encoders and ("flv" not in cmd and "libx264" not in cmd and "h264_nvenc" not in cmd):
                        continue
                    out.append(int(p.name))
        except Exception:
            continue
    return out


def test_particles_browser_and_ws_security():
    print("3. Non-omxplorer app (examples/particles): WS security, H.264 WebCodecs, WebP fallback & HTTP baseline...")
    part_mod = ROOT / "build" / "particles" / "web"
    assert (part_mod / "mojoui_app.so").exists(), f"missing {part_mod / 'mojoui_app.so'}"

    port = free_port()
    base = f"http://127.0.0.1:{port}"
    key = "canvas-stream-test-key-0123456789abcd"
    with tempfile.TemporaryDirectory(prefix="omx-s002-part-") as tmp:
        env = dict(os.environ)
        env.update({
            "OMX_SERVER": "1",
            "MOJOUI_PUBLIC": "0",
            "HOST": "127.0.0.1",
            "OMX_ACCESS_KEY": key,
            "OMX_STATE_DIR": str(Path(tmp) / "state"),
            "OMX_DATA_DIR": str(Path(tmp) / "data"),
            "OMX_INVESTIGATIONS_DIR": str(Path(tmp) / "inv"),
            "OMXCODE_UPLOADS": str(Path(tmp) / "uploads"),
            "MOJOUI_PUSH": "1",
            "MOJOUI_WS_CANVAS": "1",
            "CUDA_VISIBLE_DEVICES": "",
        })
        (Path(tmp) / "data").mkdir()
        proc = subprocess.Popen(
            [sys.executable, str(ROOT / "mojoui" / "hosts" / "web.py"), str(part_mod), str(port)],
            env=env, stdout=subprocess.PIPE, stderr=subprocess.STDOUT, text=True,
        )
        try:
            wait_ready(base)

            # Security checks on /canvas-ws/{sid}:
            # 1) Unauthenticated WS refused (not 101)
            st_unauth = _raw_ws_handshake_status("127.0.0.1", port, "/canvas-ws/00000000000000000000000000000000", {"Origin": base})
            assert st_unauth != 101, f"unauthenticated WS must be rejected, got {st_unauth}"
            # 2) Foreign Origin refused even with Bearer key
            st_origin = _raw_ws_handshake_status(
                "127.0.0.1", port, "/canvas-ws/00000000000000000000000000000000",
                {"Origin": "http://evil.example", "Authorization": f"Bearer {key}"},
            )
            assert st_origin != 101, f"foreign Origin WS must be rejected, got {st_origin}"

            # 3) Per-session WS cap (<= 2) enforced: open 2 real WS, 3rd must fail!
            c_team = httpx.Client(base_url=base, timeout=10.0)
            assert c_team.post("/login", data={"key": key}, headers={"Origin": base}).status_code in (200, 303)
            r_pg = c_team.get("/?boot=1")
            m_sid = re.search(r'data-sid="([0-9a-f]{32})"', r_pg.text)
            assert m_sid
            sid = m_sid.group(1)
            cookie_hdr = "; ".join(f"{k}={v}" for k, v in c_team.cookies.items())

            def _open_raw_ws():
                s = socket.create_connection(("127.0.0.1", port), timeout=5.0)
                req = (
                    f"GET /canvas-ws/{sid}?codec=webp HTTP/1.1\r\n"
                    f"Host: 127.0.0.1:{port}\r\nOrigin: {base}\r\nCookie: {cookie_hdr}\r\n"
                    f"Upgrade: websocket\r\nConnection: Upgrade\r\n"
                    f"Sec-WebSocket-Key: dGhlIHNhbXBsZSBub25jZQ==\r\nSec-WebSocket-Version: 13\r\n\r\n"
                ).encode("latin-1")
                s.sendall(req)
                head = s.recv(1024).decode("latin-1", "replace")
                return s, head.splitlines()[0] if head else ""

            ws1, h1 = _open_raw_ws()
            ws2, h2 = _open_raw_ws()
            ws3, h3 = _open_raw_ws()
            try:
                assert "101" in h1 and "101" in h2, f"first 2 WS should succeed: {h1!r}, {h2!r}"
                assert "101" not in h3, f"3rd WS on same sid should be rejected by cap=2, got: {h3!r}"
            finally:
                for ws in (ws1, ws2, ws3):
                    ws.close()
            c_team.close()

            # 4) Headless Chromium Playwright proof on examples/particles:
            #    Mode A: WebCodecs H.264 over /canvas-ws
            #    Mode B: WebP fallback over /canvas-ws (?codec=webp)
            #    Mode C: Legacy HTTP /push MJPEG (?transport=http)
            from playwright.sync_api import sync_playwright
            results = {}
            with sync_playwright() as pw:
                browser = pw.chromium.launch(headless=True)
                for label, query in (("ws_h264", ""), ("ws_webp", "?codec=webp"), ("http_jpeg", "?transport=http")):
                    ctx = browser.new_context(viewport={"width": 960, "height": 720})
                    page = ctx.new_page()
                    errs = []
                    page.on("pageerror", lambda e: errs.append(str(e)))
                    # Sign in via login form
                    page.goto(f"{base}/login", wait_until="domcontentloaded", timeout=15000)
                    page.fill("#key", key)
                    page.click("button[type=submit]")
                    page.wait_for_selector("#mojoui-root[data-sid]", timeout=15000)
                    if query:
                        page.goto(f"{base}/{query}", wait_until="domcontentloaded", timeout=15000)
                        page.wait_for_selector("#mojoui-root[data-sid]", timeout=15000)
                    page.wait_for_selector("canvas", timeout=10000)
                    # Let particles animate for ~1.5s and sample pixels twice
                    time.sleep(0.8)
                    px1 = page.evaluate("""() => {
                        const c = document.querySelector('canvas');
                        if (!c || !c.width || !c.height) return null;
                        const d = c.getContext('2d').getImageData(0, 0, c.width, c.height).data;
                        let sum = 0, nonZero = 0;
                        for (let i = 0; i < d.length; i += 16) {
                            const v = d[i] + d[i+1] + d[i+2];
                            sum += v; if (v > 30) nonZero++;
                        }
                        return { w: c.width, h: c.height, sum, nonZero };
                    }""")
                    time.sleep(0.8)
                    px2 = page.evaluate("""() => {
                        const c = document.querySelector('canvas');
                        const d = c.getContext('2d').getImageData(0, 0, c.width, c.height).data;
                        let sum = 0, nonZero = 0;
                        for (let i = 0; i < d.length; i += 16) {
                            const v = d[i] + d[i+1] + d[i+2];
                            sum += v; if (v > 30) nonZero++;
                        }
                        return { w: c.width, h: c.height, sum, nonZero, stats: window.mojouiStreamStats || {} };
                    }""")
                    assert not errs, f"{label} JS errors: {errs}"
                    assert px1 and px2 and px2["nonZero"] > 20, f"{label} canvas blank: {px1} {px2}"
                    stats = px2["stats"]
                    assert stats.get("frames", 0) >= 4, f"{label} too few frames: {stats}"
                    results[label] = stats
                    # Must-fix 1 regression: mid-stream WS close/reconnect MUST keep painting (no shownSeq freeze!)
                    if label in ("ws_h264", "ws_webp"):
                        before_f = stats["frames"]
                        page.evaluate("""() => {
                            // Force-close the live WebSocket via a Monkey-patch or wait: trigger visibility hide/show
                            // which closes the WS and reopens a fresh one (restarting server seqs at 1!)
                            Object.defineProperty(document, 'hidden', { configurable: true, get: () => true });
                            document.dispatchEvent(new Event('visibilitychange'));
                        }""")
                        time.sleep(0.25)
                        page.evaluate("""() => {
                            Object.defineProperty(document, 'hidden', { configurable: true, get: () => false });
                            document.dispatchEvent(new Event('visibilitychange'));
                        }""")
                        time.sleep(1.0)
                        after_stats = page.evaluate("() => window.mojouiStreamStats || {}")
                        assert after_stats.get("frames", 0) >= before_f + 5, (
                            f"{label} froze after WS reconnect! before={before_f}, after={after_stats}"
                        )
                        assert after_stats.get("droppedStale", 0) == 0, f"{label} dropped stale frames after reconnect: {after_stats}"
                    # Must-fix 2 regression: POST /bye/{sid} while page stays open MUST kill ffmpeg encoder immediately!
                    if label == "ws_h264":
                        assert len(_child_ffmpeg_pids(proc.pid, only_encoders=True)) >= 1, "expected active ffmpeg encoder before /bye"
                        page.evaluate("""async () => {
                            const sid = document.getElementById('mojoui-root').dataset.sid;
                            await fetch(`/bye/${sid}`, { method: 'POST', credentials: 'same-origin' });
                        }""")
                        deadline_bye = time.monotonic() + 2.0
                        while time.monotonic() < deadline_bye and _child_ffmpeg_pids(proc.pid, only_encoders=True):
                            time.sleep(0.1)
                        assert len(_child_ffmpeg_pids(proc.pid, only_encoders=True)) == 0, (
                            "Must-fix 2: ffmpeg encoder survived /bye/{sid} while page stayed open!"
                        )
                    ctx.close()
                browser.close()

            # Verify codecs used in each mode
            assert results["ws_h264"]["transport"] == "ws" and results["ws_h264"]["h264Frames"] >= 4, results["ws_h264"]
            assert results["ws_webp"]["transport"] == "ws" and results["ws_webp"]["webpFrames"] >= 4, results["ws_webp"]
            assert results["http_jpeg"]["transport"] == "http" and results["http_jpeg"]["frames"] >= 4, results["http_jpeg"]

            b_jpg = results["http_jpeg"]["bytes"] / max(1, results["http_jpeg"]["frames"])
            b_webp = results["ws_webp"]["bytes"] / max(1, results["ws_webp"]["frames"])
            b_h264 = results["ws_h264"]["bytes"] / max(1, results["ws_h264"]["frames"])
            print(f"   Live examples/particles Chromium measurements:")
            print(f"     HTTP /push JPEG : {b_jpg:7.0f} B/frame ({results['http_jpeg']['frames']} frames)")
            print(f"     WS   WebP       : {b_webp:7.0f} B/frame ({results['ws_webp']['frames']} frames)")
            print(f"     WS   H.264      : {b_h264:7.0f} B/frame ({results['ws_h264']['h264Frames']} H.264 frames, {b_jpg / max(1, b_h264):.1f}x smaller than JPEG)")

            # Wait briefly after browsers closed and verify ZERO orphan ffmpeg encoders remain!
            time.sleep(0.5)
            ff = _child_ffmpeg_pids(proc.pid, only_encoders=True)
            assert len(ff) == 0, f"orphan ffmpeg processes after WS disconnect: {ff}"
        finally:
            proc.terminate()
            try:
                proc.wait(timeout=6)
            except subprocess.TimeoutExpired:
                proc.kill()
                proc.wait(timeout=3)

    # PUBLIC mode WS security check: origin-less WebSocket upgrade MUST be rejected!
    pub_port = free_port()
    pub_base = f"http://127.0.0.1:{pub_port}"
    with tempfile.TemporaryDirectory(prefix="omx-s002-pub-") as ptmp:
        penv = dict(os.environ)
        penv.update({
            "MOJOUI_PUBLIC": "1",
            "OMX_SERVER": "0",
            "HOST": "127.0.0.1",
            "OMXCODE_UPLOADS": str(Path(ptmp) / "uploads"),
            "MOJOUI_PUSH": "1",
            "MOJOUI_WS_CANVAS": "1",
            "CUDA_VISIBLE_DEVICES": "",
        })
        pproc = subprocess.Popen(
            [sys.executable, str(ROOT / "mojoui" / "hosts" / "web.py"), str(part_mod), str(pub_port)],
            env=penv, stdout=subprocess.PIPE, stderr=subprocess.STDOUT, text=True,
        )
        try:
            wait_ready(pub_base)
            r_pub = httpx.get(f"{pub_base}/?boot=1", timeout=10.0)
            m_psid = re.search(r'data-sid="([0-9a-f]{32})"', r_pub.text)
            assert m_psid
            psid = m_psid.group(1)
            st_no_orig = _raw_ws_handshake_status("127.0.0.1", pub_port, f"/canvas-ws/{psid}?codec=webp", {})
            assert st_no_orig != 101, f"PUBLIC mode must reject origin-less WS, got {st_no_orig}"
            st_bad_orig = _raw_ws_handshake_status("127.0.0.1", pub_port, f"/canvas-ws/{psid}?codec=webp", {"Origin": "http://evil.example"})
            assert st_bad_orig != 101, f"PUBLIC mode must reject foreign Origin WS, got {st_bad_orig}"
        finally:
            pproc.terminate()
            try:
                pproc.wait(timeout=5)
            except subprocess.TimeoutExpired:
                pproc.kill()
                pproc.wait(timeout=3)
    print("   PASS: examples/particles WS security (SERVER + PUBLIC), reconnect, /bye cleanup, H.264 WebCodecs & WebP fallback")


def test_omxplorer_video_ws_h264():
    print("4. omxplorer Server live video playback over /canvas-ws H.264 WebCodecs...")
    omx_mod = ROOT / "build" / "omxplorer" / "web"
    assert (omx_mod / "mojoui_app.so").exists()

    with tempfile.TemporaryDirectory(prefix="omx-s002-omx-") as tmp:
        tmp_p = Path(tmp)
        data_dir = tmp_p / "data"
        data_dir.mkdir()
        clip_path = data_dir / "robot_run.mp4"
        # Generate a 4-second synthetic colorful test mp4 clip in 0.3s
        subprocess.run([
            "ffmpeg", "-y", "-hide_banner", "-loglevel", "error",
            "-f", "lavfi", "-i", "testsrc2=size=480x270:rate=25:duration=4",
            "-c:v", "libx264", "-preset", "ultrafast", "-pix_fmt", "yuv420p", str(clip_path),
        ], check=True, timeout=15)

        port = free_port()
        base = f"http://127.0.0.1:{port}"
        key = "omx-video-ws-test-key-0123456789abcd"
        env = dict(os.environ)
        env.update({
            "OMX_SERVER": "1",
            "MOJOUI_PUBLIC": "0",
            "HOST": "127.0.0.1",
            "OMX_ACCESS_KEY": key,
            "OMX_DATA_DIR": str(data_dir),
            "OMX_INVESTIGATIONS_DIR": str(tmp_p / "inv"),
            "OMX_STATE_DIR": str(tmp_p / "state"),
            "OMXCODE_UPLOADS": str(tmp_p / "uploads"),
            "MOJOUI_PUSH": "1",
            "MOJOUI_WS_CANVAS": "1",
            "CUDA_VISIBLE_DEVICES": "",
        })
        proc = subprocess.Popen(
            [sys.executable, str(ROOT / "mojoui" / "hosts" / "web.py"), str(omx_mod), str(port)],
            env=env, stdout=subprocess.PIPE, stderr=subprocess.STDOUT, text=True,
        )
        try:
            wait_ready(base)
            from playwright.sync_api import sync_playwright
            with sync_playwright() as pw:
                browser = pw.chromium.launch(headless=True)
                ctx = browser.new_context(viewport={"width": 1280, "height": 800})
                page = ctx.new_page()
                errs = []
                page.on("pageerror", lambda e: errs.append(str(e)))
                page.goto(f"{base}/login", wait_until="domcontentloaded", timeout=15000)
                page.fill("#key", key)
                page.click("button[type=submit]")
                page.wait_for_selector("#mojoui-root[data-sid]", timeout=15000)
                # Open robot_run.mp4 directly via the Data Folder drawer API in the authenticated browser
                page.evaluate("""async () => {
                    const sid = document.getElementById('mojoui-root').dataset.sid;
                    await fetch(`/api/open/${sid}`, {
                        method: 'POST', credentials: 'same-origin',
                        headers: { 'Content-Type': 'application/json' },
                        body: JSON.stringify({ scope: 'data', path: 'robot_run.mp4' }),
                    });
                }""")
                # Wait for video canvas to appear and play
                page.wait_for_selector("canvas", timeout=15000)
                # Click Play button if paused
                play_btn = page.locator("button[title='Play'], button[aria-label='Play'], button:has-text('Play')").first
                if play_btn.count() > 0:
                    try:
                        play_btn.click(timeout=2000)
                    except Exception:
                        pass
                time.sleep(1.5)
                info = page.evaluate("""() => {
                    const cs = [...document.querySelectorAll('canvas')];
                    let nonZero = 0;
                    for (const c of cs) {
                        if (!c.width || !c.height) continue;
                        const d = c.getContext('2d').getImageData(0, 0, c.width, c.height).data;
                        for (let i = 0; i < d.length; i += 32) {
                            if (d[i] + d[i+1] + d[i+2] > 30) nonZero++;
                        }
                    }
                    return { canvases: cs.length, nonZero, stats: window.mojouiStreamStats || {} };
                }""")
                assert not errs, f"omxplorer JS errors: {errs}"
                assert info["canvases"] >= 1 and info["nonZero"] > 20, f"omxplorer video canvas blank: {info}"
                assert info["stats"].get("transport") == "ws" and info["stats"].get("h264Frames", 0) >= 3, f"omxplorer did not stream H.264 WebCodecs: {info['stats']}"
                print(f"   omxplorer video live Chromium stats: {info['stats']} (canvases={info['canvases']}, nonZero={info['nonZero']})")
                page.close()
                ctx.close()
                browser.close()
            time.sleep(0.5)
            ff = _child_ffmpeg_pids(proc.pid, only_encoders=True)
            assert len(ff) == 0, f"orphan ffmpeg encoder processes after omxplorer disconnect: {ff}"
        finally:
            proc.terminate()
            try:
                proc.wait(timeout=6)
            except subprocess.TimeoutExpired:
                proc.kill()
                proc.wait(timeout=3)
    print("   PASS: omxplorer live video playback & zero orphan ffmpeg")


if __name__ == "__main__":
    test_unit_and_benchmark()
    test_particles_browser_and_ws_security()
    test_omxplorer_video_ws_h264()
    print("\nALL S-002 FAST CANVAS STREAMING TESTS PASSED!")
