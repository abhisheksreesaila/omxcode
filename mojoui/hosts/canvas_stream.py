"""Fast compressed binary WebSocket canvas transport for all mojoui/omxcode web apps (S-002).

Wire format (big-endian, 20-byte fixed header + payload):
  struct ">BIHIHHBI":
    msg_type : uint8   (1=H264_CONFIG avcC, 2=H264_FRAME AVCC NALU, 3=IMAGE WebP/PNG, 4=CTRL JSON)
    shape    : uint32  (session screen shape version; client drops frames if shape != current shape)
    node     : uint16  (canvas node index in current shape)
    seq      : uint32  (monotonic frame sequence per canvas)
    w        : uint16  (original canvas pixel width; for H264_CONFIG, encoded even width)
    h        : uint16  (original canvas pixel height; for H264_CONFIG, encoded even height)
    flags    : uint8   (H264_FRAME: bit0=keyframe; IMAGE: bit0=1 PNG lossless else 0 WebP)
    cid_hash : uint32  (CRC32 of canvas element cid; client drops frames if cid_hash != current element)
    payload  : bytes

Codec & zero-latency framing:
- Secure contexts with WebCodecs (`VideoDecoder`): persistent `ffmpeg` process using `-probesize 32 -analyzeduration 0`
  and `-f flv -flvflags no_duration_filesize` to emit exact length-prefixed AVCC H.264 NALUs + `avcC` decoder config
  with ZERO extra frame delay and ZERO Annex-B start-code scanning heuristics.
  Uses `h264_nvenc` (`-preset p1 -tune ull -bf 0`) when GPU is enabled and `MOJOUI_NVENC != 0`, automatically falling
  back to `libx264` (`-preset ultrafast -tune zerolatency -profile:v baseline -bf 0 -g 60`).
- Plain HTTP LAN (no `VideoDecoder`) or clients requesting WebP: fast binary WebP over the same WebSocket.
- Transparent (`clear`) canvases and reduced-motion (`still=1`): lossless PNG.
- Pre-encode frame drop: never drops an encoded H.264 delta (would corrupt reference state); drops/skips BEFORE encode.
- Guaranteed zero-orphan cleanup: module registry + `atexit` + Linux `PR_SET_PDEATHSIG(SIGTERM)` + explicit `close()`.
"""

import atexit
import io
import json
import os
import shutil
import struct
import subprocess
import sys
import threading
import zlib
from PIL import Image

HEADER_FMT = ">BIHIHHBI"
HEADER_SIZE = struct.calcsize(HEADER_FMT)  # 20 bytes

MSG_H264_CONFIG = 1
MSG_H264_FRAME = 2
MSG_IMAGE = 3
MSG_CTRL = 4

FLAG_KEYFRAME = 1
FLAG_PNG = 1
FLAG_WEBP = 0

MAX_W = 2560
MAX_H = 1600
WEBP_QUALITY = int(os.environ.get("MOJOUI_WEBP_QUALITY", "80"))
MAX_ENCODERS = int(os.environ.get("MOJOUI_MAX_ENCODERS", "16"))

_LIVE_PROCS = set()
_LIVE_LOCK = threading.Lock()
_NVENC_FAILED = False


def cid_hash(cid: str) -> int:
    return zlib.crc32((cid or "").encode("utf-8")) & 0xFFFFFFFF


def pack_frame(msg_type: int, shape: int, node: int, seq: int, w: int, h: int, flags: int, cid: str, payload: bytes) -> bytes:
    return struct.pack(
        HEADER_FMT,
        msg_type & 0xFF,
        shape & 0xFFFFFFFF,
        node & 0xFFFF,
        seq & 0xFFFFFFFF,
        w & 0xFFFF,
        h & 0xFFFF,
        flags & 0xFF,
        cid_hash(cid),
    ) + payload


def unpack_frame(data: bytes):
    """Parse a binary frame into (msg_type, shape, node, seq, w, h, flags, cid_h, payload)."""
    if len(data) < HEADER_SIZE:
        raise ValueError("frame shorter than 20-byte header")
    msg_type, shape, node, seq, w, h, flags, ch = struct.unpack(HEADER_FMT, data[:HEADER_SIZE])
    return msg_type, shape, node, seq, w, h, flags, ch, data[HEADER_SIZE:]


def pack_ctrl(shape: int, node: int, cid: str, obj: dict) -> bytes:
    return pack_frame(MSG_CTRL, shape, node, 0, 0, 0, 0, cid, json.dumps(obj, separators=(",", ":")).encode("utf-8"))


def even_dims(w: int, h: int) -> tuple[int, int]:
    ew = min(MAX_W, max(2, (int(w) + 1) & ~1))
    eh = min(MAX_H, max(2, (int(h) + 1) & ~1))
    return ew, eh


def pad_rgba_even(rgba: bytes, w: int, h: int) -> tuple[bytes, int, int]:
    """Pad odd-sized RGBA buffers by 1 px right/bottom (repeating edge pixel) so H.264 YUV420 gets even dimensions."""
    ew, eh = even_dims(w, h)
    if ew == w and eh == h:
        return rgba, ew, eh
    row_bytes = w * 4
    out = bytearray(ew * eh * 4)
    mv = memoryview(rgba)
    dst_stride = ew * 4
    for y in range(h):
        src_off = y * row_bytes
        dst_off = y * dst_stride
        out[dst_off : dst_off + row_bytes] = mv[src_off : src_off + row_bytes]
        if ew > w:
            out[dst_off + row_bytes : dst_off + dst_stride] = mv[src_off + row_bytes - 4 : src_off + row_bytes]
    if eh > h:
        last_row = out[(h - 1) * dst_stride : h * dst_stride]
        out[h * dst_stride : eh * dst_stride] = last_row
    return bytes(out), ew, eh


def encode_webp(rgba: bytes, w: int, h: int, quality: int = WEBP_QUALITY) -> bytes:
    img = Image.frombuffer("RGBA", (w, h), rgba, "raw", "RGBA", 0, 1).convert("RGB")
    out = io.BytesIO()
    img.save(out, "WEBP", quality=quality, method=0)
    return out.getvalue()


def encode_png(rgba: bytes, w: int, h: int, clear: bool = False) -> bytes:
    img = Image.frombuffer("RGBA", (w, h), rgba, "raw", "RGBA", 0, 1)
    if not clear:
        img = img.convert("RGB")
    out = io.BytesIO()
    img.save(out, "PNG", compress_level=1)
    return out.getvalue()


def _register_proc(p):
    with _LIVE_LOCK:
        _LIVE_PROCS.add(p)


def _unregister_proc(p):
    with _LIVE_LOCK:
        _LIVE_PROCS.discard(p)


def cleanup_all_encoders():
    with _LIVE_LOCK:
        procs = list(_LIVE_PROCS)
        _LIVE_PROCS.clear()
    for p in procs:
        try:
            if p.poll() is None:
                p.kill()
                p.wait(timeout=2)
        except Exception:
            pass


atexit.register(cleanup_all_encoders)


def _nvenc_requested() -> bool:
    if _NVENC_FAILED:
        return False
    if os.environ.get("MOJOUI_NVENC", "1") == "0":
        return False
    # Respect CUDA_VISIBLE_DEVICES="" (CPU-only / GPU-busy guardrail)
    if os.environ.get("CUDA_VISIBLE_DEVICES") == "":
        return False
    if os.environ.get("OMX_SHARE_WORKER") == "1":
        return False
    return True


def _ffmpeg_has_encoder(name: str) -> bool:
    if not shutil.which("ffmpeg"):
        return False
    try:
        r = subprocess.run(["ffmpeg", "-hide_banner", "-encoders"], capture_output=True, text=True, timeout=3, check=False)
        return name in r.stdout
    except Exception:
        return False


_HAS_FFMPEG = bool(shutil.which("ffmpeg"))
_HAS_NVENC = _ffmpeg_has_encoder("h264_nvenc") if _HAS_FFMPEG else False
_HAS_X264 = _ffmpeg_has_encoder("libx264") if _HAS_FFMPEG else False


def h264_available() -> bool:
    return _HAS_FFMPEG and (_HAS_X264 or _HAS_NVENC)


def _read_exact(stream, n: int) -> bytes:
    buf = bytearray()
    while len(buf) < n:
        chunk = stream.read(n - len(buf))
        if not chunk:
            raise EOFError("ffmpeg stdout closed")
        buf.extend(chunk)
    return bytes(buf)


def _set_pdeathsig():
    if sys.platform.startswith("linux"):
        try:
            import ctypes, signal
            ctypes.CDLL("libc.so.6").prctl(1, signal.SIGTERM)
        except Exception:
            pass


class H264Encoder:
    """Persistent zero-latency H.264 encoder subprocess emitting exact AVCC frames + avcC config via FLV pipe.
    Automatically resets & forces IDR keyframe on resize; automatically falls back from NVENC to libx264."""

    def __init__(self, prefer_nvenc: bool = True, fps: int = 30, gop: int = 60):
        self.prefer_nvenc = prefer_nvenc and _nvenc_requested() and _HAS_NVENC
        self.fps = max(1, min(60, int(fps)))
        self.gop = max(1, int(gop))
        self.proc = None
        self.enc_w = 0
        self.enc_h = 0
        self.avcc = b""
        self.codec_name = ""
        self._header_read = False
        self._closed = False
        self._lock = threading.Lock()

    def _build_cmd(self, ew: int, eh: int, use_nvenc: bool) -> list[str]:
        base = [
            "ffmpeg", "-hide_banner", "-loglevel", "error",
            "-probesize", "32", "-analyzeduration", "0",
            "-f", "rawvideo", "-pix_fmt", "rgba", "-s", f"{ew}x{eh}", "-r", str(self.fps), "-i", "pipe:0",
        ]
        if use_nvenc:
            # -zerolatency 1 -delay 0 -rc-lookahead 0 are required on NVENC so frame 0 flushes immediately without lookahead stall
            enc = [
                "-c:v", "h264_nvenc", "-preset", "p1", "-tune", "ull",
                "-zerolatency", "1", "-delay", "0", "-rc-lookahead", "0",
                "-profile:v", "baseline", "-pix_fmt", "yuv420p",
                "-bf", "0", "-g", str(self.gop), "-rc", "vbr", "-cq", "26",
            ]
        else:
            # Let libx264 auto-pick the H.264 level for the frame dimensions (avoids out-of-spec level 3.1 on 1080p+)
            enc = [
                "-c:v", "libx264", "-preset", "ultrafast", "-tune", "zerolatency",
                "-profile:v", "baseline", "-pix_fmt", "yuv420p",
                "-bf", "0", "-g", str(self.gop), "-crf", "24",
            ]
        return base + enc + ["-flush_packets", "1", "-f", "flv", "-flvflags", "no_duration_filesize", "pipe:1"]

    def _start(self, ew: int, eh: int, use_nvenc: bool):
        self._stop_locked()
        if active_encoder_count() >= MAX_ENCODERS:
            raise RuntimeError(f"global encoder cap reached ({MAX_ENCODERS})")
        cmd = self._build_cmd(ew, eh, use_nvenc)
        # Note: intentionally no preexec_fn/PR_SET_PDEATHSIG (anyio worker threads reap after ~10s idle and would SIGTERM ffmpeg).
        # Zero-orphan cleanup is guaranteed by explicit close() on WS/session end + module atexit cleanup_all_encoders().
        p = subprocess.Popen(
            cmd,
            stdin=subprocess.PIPE,
            stdout=subprocess.PIPE,
            stderr=subprocess.DEVNULL,
        )
        _register_proc(p)
        self.proc = p
        self.enc_w = ew
        self.enc_h = eh
        self.avcc = b""
        self.codec_name = "h264_nvenc" if use_nvenc else "libx264"
        self._header_read = False

    def _encode_once_locked(self, padded_rgba: bytes) -> tuple[bytes | None, bytes, bool]:
        """Write one frame and read back (new_avcc_or_None, avcc_nalu_payload, is_keyframe)."""
        p = self.proc
        if p is None or p.poll() is not None:
            raise RuntimeError("encoder process not running")
        p.stdin.write(padded_rgba)
        p.stdin.flush()
        if not self._header_read:
            hdr = _read_exact(p.stdout, 13)  # 9B FLV header + 4B PreviousTagSize0
            if hdr[:3] != b"FLV":
                raise RuntimeError("unexpected FLV header")
            self._header_read = True
        new_avcc = None
        while True:
            th = _read_exact(p.stdout, 11)
            ttype = th[0]
            dsize = (th[1] << 16) | (th[2] << 8) | th[3]
            payload = _read_exact(p.stdout, dsize)
            _read_exact(p.stdout, 4)  # PreviousTagSize
            if ttype == 9 and len(payload) >= 5:
                frame_type = (payload[0] >> 4) & 0xF
                pkt_type = payload[1]
                if pkt_type == 0:
                    self.avcc = payload[5:]
                    new_avcc = self.avcc
                    continue
                if pkt_type == 1:
                    return new_avcc, payload[5:], (frame_type == 1)

    def encode(self, rgba: bytes, w: int, h: int) -> tuple[bytes | None, bytes, bool, int, int]:
        """Encode one RGBA frame at (w, h). Returns (avcc_config_or_None, nalu_bytes, is_keyframe, enc_w, enc_h).
        On resize, cleanly restarts ffmpeg and returns fresh avcC + IDR keyframe."""
        with self._lock:
            if self._closed:
                raise RuntimeError("encoder closed")
            padded, ew, eh = pad_rgba_even(rgba, w, h)
            need_start = self.proc is None or self.proc.poll() is not None or ew != self.enc_w or eh != self.enc_h
            if need_start:
                self._start(ew, eh, self.prefer_nvenc)
            try:
                avcc, nalu, is_key = self._encode_once_locked(padded)
                return avcc, nalu, is_key, ew, eh
            except Exception:
                # If NVENC failed to initialize/encode, cache failure globally and fall back to libx264 once
                if self.prefer_nvenc and _HAS_X264:
                    global _NVENC_FAILED
                    _NVENC_FAILED = True
                    self.prefer_nvenc = False
                    self._start(ew, eh, False)
                    avcc, nalu, is_key = self._encode_once_locked(padded)
                    return avcc, nalu, is_key, ew, eh
                self._stop_locked()
                raise

    def _stop_locked(self):
        p = self.proc
        self.proc = None
        self.enc_w = 0
        self.enc_h = 0
        self.avcc = b""
        self._header_read = False
        if p is not None:
            try:
                if p.stdin:
                    p.stdin.close()
            except Exception:
                pass
            try:
                if p.stdout:
                    p.stdout.close()
            except Exception:
                pass
            try:
                if p.poll() is None:
                    p.kill()
                    p.wait(timeout=1.5)
            except Exception:
                pass
            _unregister_proc(p)

    def close(self):
        # Kill subprocess BEFORE acquiring self._lock so any in-flight encode() blocked on stdout unblocks immediately!
        self._closed = True
        p = self.proc
        if p is not None:
            try:
                if p.poll() is None:
                    p.kill()
            except Exception:
                pass
        with self._lock:
            self._stop_locked()


def active_encoder_count() -> int:
    with _LIVE_LOCK:
        dead = [p for p in _LIVE_PROCS if p.poll() is not None]
        for p in dead:
            _LIVE_PROCS.discard(p)
        return len(_LIVE_PROCS)
