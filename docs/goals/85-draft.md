# GOAL 85 (draft): mojoui.camera, a live camera on iPhone, Mac and Android

**Why:** goal 84 gave omxcode a phone runtime, but a phone app's first hardware ask is the camera (Soak Mission's Hunt tab
draws a viewfinder; its evidence frames are renders, not photos). Base: goal 84 (`examples/phonecheck`, `scripts/check 84`).
Status: draft, not approved.

## Shape
`mojoui.camera.Camera`: an effect like `mojoui.http`. `App.cameras() -> [CameraAsk(msg, facing, size)]` starts one; frames
arrive as `Event(msg)` with the latest frame in a shared `Surface` (never queued: the newest wins); `Camera.grab()` copies
one frame for the app to keep (on the device only).

## Milestones
| # | Milestone | Proof |
|---|---|---|
| M1 | iPhone/Simulator: `AVCaptureSession` + `AVCaptureVideoDataOutput` from Mojo (a sample-buffer delegate class made once with `new_class`/`add_method`, as `http_apple`'s), BGRA frames into a `Surface`; the camera permission string in Info.plist | the Simulator has no camera: a run on the owner's iPhone (wizard), plus `MOJOUI_CAMERA_FAKE=<png>` driving the same delegate path in the Simulator with `MOJOUI_TEST`; frames/s and latency printed |
| M2 | Mac (AppKit): the same file, the FaceTime camera | the owner's M4 over SSH, holding `~/.cache/omx-mac.lock`: ≥ 15 frames/s, a frame's mean colour changes when the lens is covered |
| M3 | Android: CameraX through JNI (one Java class beside MojoActivity: an ImageAnalysis analyzer handing YUV planes to Mojo) | the emulator's virtual scene camera: frames arrive, a grab is a valid PNG |
| M4 | GTK and the web: V4L2 / `getUserMedia` (the web already has `mojoui.webcamera`'s tag-3 frames: reuse it) | a fake V4L2 device (v4l2loopback) or Chromium's fake camera |
| M5 | phonecheck's 5th tab: a viewfinder canvas, hold to grab | `scripts/check 85`, reviewer PASS |

Risks: AVFoundation's sample buffers need `CVPixelBufferLockBaseAddress` (C functions: dlsym, as goal 84 did); Android's YUV
to RGB cost on the CPU; permission prompts can't be driven by a test (a fake source is the test, the device is the owner's).
