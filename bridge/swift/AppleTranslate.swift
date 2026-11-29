// On-device translation (Apple's Translation framework, macOS 26+) for mojoui.appletranslate (goal 83 M5). Nothing leaves
// the Mac: a session made with installedSource only uses language packs already downloaded (System Settings → General →
// Language & Region → Translation Languages); the framework's own download sheet is SwiftUI-only, so a missing pack is
// a sentence, never a hang.
//   omx_translate_status(from, to) -> stream: FINAL "installed" | "supported" (pack not downloaded) | "unsupported"
//   omx_translate(from, to, text) -> stream: FINAL the translation, or ERROR why
import Foundation
#if canImport(Translation)
import Translation
#endif

@_cdecl("omx_translate_status")
public func omx_translate_status(_ f: Int, _ fl: Int, _ t: Int, _ tl: Int) -> Int {
    let from = omxString(f, fl), to = omxString(t, tl)
    return omxStart { s in
        #if canImport(Translation)
        if #available(macOS 26.0, *) {
            switch await LanguageAvailability().status(from: Locale.Language(identifier: from), to: Locale.Language(identifier: to)) {
            case .installed: s.push(EV_FINAL, "installed")
            case .supported: s.push(EV_FINAL, "supported")
            case .unsupported: s.push(EV_FINAL, "unsupported")
            @unknown default: s.push(EV_FINAL, "unsupported")
            }
            return
        }
        #endif
        s.push(EV_ERROR, "on-device translation needs macOS 26 or later")
    }
}

@_cdecl("omx_translate")
public func omx_translate(_ f: Int, _ fl: Int, _ t: Int, _ tl: Int, _ x: Int, _ xl: Int) -> Int {
    let from = omxString(f, fl), to = omxString(t, tl), text = omxString(x, xl)
    return omxStart { s in
        #if canImport(Translation)
        if #available(macOS 26.0, *) {
            let src = Locale.Language(identifier: from), dst = Locale.Language(identifier: to)
            switch await LanguageAvailability().status(from: src, to: dst) {
            case .installed: break
            case .supported:
                s.push(EV_ERROR, "the \(from) → \(to) language pack isn't downloaded (System Settings → General → Language & Region → Translation Languages)")
                return
            default:
                s.push(EV_ERROR, "on-device translation doesn't support \(from) → \(to)")
                return
            }
            do {
                let session = TranslationSession(installedSource: src, target: dst)
                let r = try await session.translate(text)
                if !s.isCancelled { s.push(EV_FINAL, r.targetText) }
            } catch {
                if !s.isCancelled { s.push(EV_ERROR, "the translation stopped: \(error.localizedDescription)") }
            }
            return
        }
        #endif
        s.push(EV_ERROR, "on-device translation needs macOS 26 or later")
    }
}
