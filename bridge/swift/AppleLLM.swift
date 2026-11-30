// Apple's on-device language model (Foundation Models, macOS 26+) for mojoui.applellm (goal 83 M2). No key, no
// network: SystemLanguageModel.default runs on this Mac when Apple Intelligence is on.
//   omx_llm_status() -> 0 available, 1 device not eligible, 2 Apple Intelligence off, 3 model not ready (downloading),
//                       4 macOS older than 26, 5 unknown
//   omx_llm_start(system, user, schema, temperature‰, max tokens) -> stream handle
//       plain: PART events carry the new text (append), FINAL the whole answer
//       schema (a JSON Schema, "" for none): guided generation; SNAP events carry the JSON so far, FINAL the whole JSON
//       errors: one ERROR event in words (guardrails, context too long, language, …), then END
// Cancel / free through Bridge.swift's omx_cancel / omx_free (the Task is cancelled; the model stops generating).

import Foundation
#if canImport(FoundationModels)
import FoundationModels
#endif

@_cdecl("omx_llm_status")
public func omx_llm_status() -> Int {
    #if canImport(FoundationModels)
    if #available(macOS 26.0, *) {
        switch SystemLanguageModel.default.availability {
        case .available: return 0
        case .unavailable(let why):
            switch why {
            case .deviceNotEligible: return 1
            case .appleIntelligenceNotEnabled: return 2
            case .modelNotReady: return 3
            @unknown default: return 5
            }
        @unknown default: return 5
        }
    }
    #endif
    return 4
}

@_cdecl("omx_llm_start")
public func omx_llm_start(_ sys: Int, _ sysLen: Int, _ user: Int, _ userLen: Int, _ schema: Int, _ schemaLen: Int,
                          _ tempMilli: Int, _ maxTokens: Int) -> Int {
    // (copied now: the caller's strings are only promised for the call)
    let system = omxString(sys, sysLen)
    let prompt = omxString(user, userLen)
    let schemaText = omxString(schema, schemaLen)
    return omxStart { s in
        #if canImport(FoundationModels)
        if #available(macOS 26.0, *) {
            await llmRun(s, system, prompt, schemaText, tempMilli, maxTokens)
            return
        }
        #endif
        s.push(EV_ERROR, "Apple's on-device model needs macOS 26 or later")
    }
}

#if canImport(FoundationModels)
@available(macOS 26.0, *)
func llmRun(_ s: OmxStream, _ system: String, _ prompt: String, _ schemaText: String, _ tempMilli: Int, _ maxTokens: Int) async {
    let st = omx_llm_status()
    if st != 0 {
        s.push(EV_ERROR, llmWhy(st))
        return
    }
    let session = system.isEmpty ? LanguageModelSession() : LanguageModelSession(instructions: system)
    let options = GenerationOptions(temperature: tempMilli >= 0 ? Double(tempMilli) / 1000.0 : nil,
                                    maximumResponseTokens: maxTokens > 0 ? maxTokens : nil)
    do {
        if schemaText.isEmpty {
            var sent = ""
            let stream = session.streamResponse(to: prompt, options: options)
            for try await snap in stream {
                if Task.isCancelled || s.isCancelled { return }
                let text = snap.content
                if text.hasPrefix(sent) {
                    let more = String(text.dropFirst(sent.count))
                    if !more.isEmpty { s.push(EV_PART, more) }
                } else {
                    s.push(EV_SNAP, text)  // (the model revised what it had said: replace)
                }
                sent = text
            }
            if Task.isCancelled || s.isCancelled { return }
            s.push(EV_FINAL, sent)
        } else {
            let gs = try llmSchema(schemaText)
            var last = ""
            let stream = session.streamResponse(to: prompt, schema: gs, options: options)
            for try await snap in stream {
                if Task.isCancelled || s.isCancelled { return }
                let json = snap.rawContent.jsonString
                if json != last { s.push(EV_SNAP, json); last = json }
            }
            if Task.isCancelled || s.isCancelled { return }
            s.push(EV_FINAL, last)
        }
    } catch is CancellationError {
        return
    } catch let e as LanguageModelSession.GenerationError {
        s.push(EV_ERROR, llmGenerationWhy(e))
    } catch {
        s.push(EV_ERROR, "Apple's on-device model stopped: \(error.localizedDescription)")
    }
}

@available(macOS 26.0, *)
func llmGenerationWhy(_ e: LanguageModelSession.GenerationError) -> String {
    switch e {
    case .exceededContextWindowSize: return "The request is too long for Apple's on-device model (its context window is full)."
    case .assetsUnavailable: return "Apple's on-device model isn't available right now (its files are missing or being updated)."
    case .guardrailViolation: return "Apple's on-device model declined: its safety guardrails flagged the request."
    case .unsupportedGuide: return "Apple's on-device model can't follow that output schema."
    case .unsupportedLanguageOrLocale: return "Apple's on-device model doesn't support this language."
    case .decodingFailure: return "Apple's on-device model's answer didn't fit the schema."
    default: return "Apple's on-device model stopped: \(e.localizedDescription)"
    }
}

/// A JSON Schema (object, string with enum, integer, number, boolean, array, nested objects; `required` marks what
/// must be there, everything else optional) as a GenerationSchema. Properties keep the order they are written in.
@available(macOS 26.0, *)
func llmSchema(_ text: String) throws -> GenerationSchema {
    guard let root = try JSONSerialization.jsonObject(with: Data(text.utf8)) as? [String: Any] else {
        throw NSError(domain: "omx", code: 1, userInfo: [NSLocalizedDescriptionKey: "the schema isn't a JSON object"])
    }
    var counter = 0
    func order(_ keys: [String]) -> [String] {
        // (JSONSerialization forgets the order: where each name first appears as a key in the text keeps it)
        return keys.sorted { (text.range(of: "\"\($0)\"")?.lowerBound ?? text.endIndex) < (text.range(of: "\"\($1)\"")?.lowerBound ?? text.endIndex) }
    }
    func build(_ node: [String: Any], _ name: String) throws -> DynamicGenerationSchema {
        let desc = node["description"] as? String
        if let choices = node["enum"] as? [String] {
            counter += 1
            return DynamicGenerationSchema(name: "\(name)Choice\(counter)", description: desc, anyOf: choices)
        }
        switch node["type"] as? String ?? "object" {
        case "string": return DynamicGenerationSchema(type: String.self)
        case "integer": return DynamicGenerationSchema(type: Int.self)
        case "number": return DynamicGenerationSchema(type: Double.self)
        case "boolean": return DynamicGenerationSchema(type: Bool.self)
        case "array":
            let items = node["items"] as? [String: Any] ?? ["type": "string"]
            return DynamicGenerationSchema(arrayOf: try build(items, name + "Item"),
                                           minimumElements: node["minItems"] as? Int, maximumElements: node["maxItems"] as? Int)
        case "object":
            let props = node["properties"] as? [String: Any] ?? [:]
            let required = Set(node["required"] as? [String] ?? Array(props.keys))
            var list: [DynamicGenerationSchema.Property] = []
            for key in order(Array(props.keys)) {
                guard let p = props[key] as? [String: Any] else { continue }
                list.append(DynamicGenerationSchema.Property(name: key, description: p["description"] as? String,
                                                             schema: try build(p, name + key.capitalized), isOptional: !required.contains(key)))
            }
            counter += 1
            return DynamicGenerationSchema(name: (node["title"] as? String) ?? "\(name)\(counter)", description: desc, properties: list)
        default:
            throw NSError(domain: "omx", code: 2, userInfo: [NSLocalizedDescriptionKey: "unsupported schema type \(node["type"] ?? "?")"])
        }
    }
    return try GenerationSchema(root: try build(root, "Answer"), dependencies: [])
}
#endif

func llmWhy(_ code: Int) -> String {
    switch code {
    case 1: return "This Mac can't run Apple Intelligence (Apple's on-device model needs Apple silicon and a supported region)."
    case 2: return "Apple Intelligence is off: turn it on in System Settings → Apple Intelligence & Siri."
    case 3: return "Apple's on-device model is still downloading or getting ready: try again in a few minutes."
    case 4: return "Apple's on-device model needs macOS 26 or later."
    default: return "Apple's on-device model is unavailable on this Mac."
    }
}

@_cdecl("omx_llm_why")
public func omx_llm_why(_ code: Int, _ out: Int, _ cap: Int) -> Int {
    return omxCopyOut(Array(llmWhy(code).utf8), out, cap)
}
