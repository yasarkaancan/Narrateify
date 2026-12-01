import Foundation

/// A minimal OpenAI chat-completions client shared by the text stages that run
/// before synthesis (translation, summarization). Uses the user's OpenAI key.
struct OpenAIChat {
    let apiKey: String
    var model: String = "gpt-4o-mini"
    var temperature: Double = 0.2

    enum ChatError: LocalizedError {
        case missingKey
        case http(Int, String)
        case empty

        var errorDescription: String? {
            switch self {
            case .missingKey: return "Add your OpenAI API key in Settings → Models."
            case .http(let code, let body):
                let detail = body.isEmpty ? "" : " – \(body.prefix(200))"
                return "OpenAI error \(code)\(detail)"
            case .empty: return "OpenAI returned no text."
            }
        }
    }

    func complete(system: String, user: String, maxTokens: Int? = nil) async throws -> String {
        guard !apiKey.isEmpty else { throw ChatError.missingKey }
        var request = URLRequest(url: URL(string: "https://api.openai.com/v1/chat/completions")!)
        request.httpMethod = "POST"
        request.setValue("Bearer \(apiKey)", forHTTPHeaderField: "Authorization")
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.timeoutInterval = 180

        var body: [String: Any] = [
            "model": model,
            "temperature": temperature,
            "messages": [
                ["role": "system", "content": system],
                ["role": "user", "content": user]
            ]
        ]
        if let maxTokens { body["max_tokens"] = maxTokens }
        request.httpBody = try JSONSerialization.data(withJSONObject: body)

        let (data, response) = try await URLSession.shared.data(for: request)
        guard let http = response as? HTTPURLResponse else { throw ChatError.empty }
        guard (200..<300).contains(http.statusCode) else {
            throw ChatError.http(http.statusCode, String(data: data, encoding: .utf8) ?? "")
        }
        struct ChatResponse: Decodable {
            struct Choice: Decodable {
                struct Message: Decodable { let content: String? }
                let message: Message
            }
            let choices: [Choice]
        }
        let decoded = try JSONDecoder().decode(ChatResponse.self, from: data)
        let content = decoded.choices.first?.message.content?
            .trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        guard !content.isEmpty else { throw ChatError.empty }
        return content
    }
}
