// Text in pictures for omxcode apps (goal 101, mojoui.applevision): Apple's Vision framework reads the words in a picture
// file on this Mac (VNRecognizeTextRequest, accurate, with language correction), so an app can find a screenshot by what it
// says. On-device; no permission (the app reads its own files).
//   omx_picture_text(path) -> stream: FINAL the words found, one line per line of text ("" when none) | ERROR why
import Foundation
import Vision

@_cdecl("omx_picture_text")
public func omx_picture_text(_ p: Int, _ pl: Int) -> Int {
    let path = omxString(p, pl)
    return omxStart { s in
        let url = URL(fileURLWithPath: path)
        guard FileManager.default.fileExists(atPath: path) else { s.push(EV_ERROR, "no picture at \(path)"); return }
        let req = VNRecognizeTextRequest()
        req.recognitionLevel = .accurate
        req.usesLanguageCorrection = true
        do {
            try VNImageRequestHandler(url: url, options: [:]).perform([req])
            let lines = (req.results ?? []).compactMap { $0.topCandidates(1).first?.string }
            if !s.isCancelled { s.push(EV_FINAL, lines.joined(separator: "\n")) }
        } catch {
            s.push(EV_ERROR, "Vision couldn't read \(url.lastPathComponent): \(error.localizedDescription)")
        }
    }
}
