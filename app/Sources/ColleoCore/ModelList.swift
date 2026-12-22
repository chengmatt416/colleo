import Foundation

/// The models a service offers, read from its own `/models` list once a key is
/// saved, so nobody has to look up a model id.
public struct ModelInfo: Equatable, Sendable, Identifiable {
    public let id: String
    /// Takes pictures, so it can read the screen. nil when neither the service nor the name says so.
    public let sees: Bool?

    public init(id: String, sees: Bool?) {
        self.id = id
        self.sees = sees
    }
}

public enum ModelList {
    /// Names of models that do something else than chat.
    static let otherWork = ["embed", "whisper", "tts", "audio", "speech", "voice", "rerank", "moderation", "guard", "dall-e", "image",
                            "imagine", "flux", "veo", "sora", "video", "transcribe", "ocr", "realtime", "live", "asr", "wan2", "diffusion"]
    static let seeing = ["gpt-", "claude", "gemini", "grok-4", "llama-4", "pixtral", "kimi-k2.5", "kimi-k2.6", "glm-4.5v", "glm-4.6v", "omni"]
        + ModelChoice.visionHints

    /// Every chat model in the answer, the ones that read the screen first. The services
    /// share OpenAI's shape and each say "takes images" in a way of their own.
    public static func parse(_ data: Data) -> [ModelInfo] {
        guard let json = try? JSONSerialization.jsonObject(with: data) else { return [] }
        let object = json as? [String: Any]
        let rows = (object?["data"] ?? object?["models"] ?? json) as? [[String: Any]] ?? []
        var seen = Set<String>()
        let all = rows.compactMap { row -> ModelInfo? in
            guard let raw = (row["id"] ?? row["name"]) as? String, !raw.isEmpty, raw.count < 200 else { return nil }
            let id = raw.hasPrefix("models/") ? String(raw.dropFirst(7)) : raw  // Gemini
            let name = id.lowercased()
            if let type = row["type"] as? String, !["language", "chat", "model"].contains(type) { return nil }
            guard !otherWork.contains(where: name.contains), seen.insert(id).inserted else { return nil }
            return ModelInfo(id: id, sees: takesImages(row) ?? (seeing.contains(where: name.contains) ? true : nil))
        }
        return all.filter { $0.sees == true } + all.filter { $0.sees != true }
    }

    static func takesImages(_ row: [String: Any]) -> Bool? {
        if let a = row["architecture"] as? [String: Any], let m = a["input_modalities"] as? [String] { return m.contains("image") }  // OpenRouter
        if let c = row["capabilities"] as? [String: Any], let v = c["vision"] as? Bool { return v }  // Mistral
        for key in ["supports_image_in", "supports_image_input"] { if let v = row[key] as? Bool { return v } }  // Moonshot, Fireworks
        if let tags = row["tags"] as? [String] { return tags.contains("vision") }  // Vercel
        return nil
    }

    /// The request for a service's list; nil without a key or a list to read.
    public static func request(provider: String, key: String, baseURL: String?, allowCleartext: Bool) -> URLRequest? {
        guard case .send(var r, _) = KeyCheck.plan(provider: provider, key: key, baseURL: baseURL, allowCleartext: allowCleartext),
              let url = r.url else { return nil }
        if ["key", "credits"].contains(url.lastPathComponent) { r.url = url.deletingLastPathComponent().appendingPathComponent("models") }  // OpenRouter and Vercel check a key elsewhere
        return r
    }
}
