import Foundation

enum AssistantNVIDIA {
    private static let model = "nvidia/nemotron-3-nano-omni-30b-a3b-reasoning"
    private static let endpoint = URL(string: "https://integrate.api.nvidia.com/v1/chat/completions")!

    static func complete(_ messages: [[String: Any]], key: String, tools: [[String: Any]] = [],
                         maxTokens: Int, reasoningBudget: Int) async throws -> ([String: Any], Int?) {
        var request = URLRequest(url: endpoint, cachePolicy: .reloadIgnoringLocalCacheData, timeoutInterval: 100)
        request.httpMethod = "POST"
        request.setValue("Bearer " + key, forHTTPHeaderField: "Authorization")
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.setValue("application/json", forHTTPHeaderField: "Accept")
        var body: [String: Any] = [
            "model": model, "messages": messages, "max_tokens": maxTokens,
            "stream": false, "reasoning_budget": reasoningBudget, "temperature": 0.2
        ]
        if !tools.isEmpty {
            body["tools"] = tools
            body["tool_choice"] = "auto"
        }
        request.httpBody = try JSONSerialization.data(withJSONObject: body)
        let (data, response) = try await URLSession.shared.data(for: request)
        try Task.checkCancellation()
        switch (response as? HTTPURLResponse)?.statusCode {
        case 200: break
        case 401, 403: throw AssistantFailure.message("NVIDIA rejected this key or denied model access.")
        case 429: throw AssistantFailure.message("NVIDIA is rate limiting requests. Your completed edits are saved. Try again after the limit resets.")
        case 400, 413, 415, 422: throw AssistantFailure.message("NVIDIA rejected the request format or media size. Try a shorter passage or fewer frames.")
        case let status?: throw AssistantFailure.message("NVIDIA returned HTTP \(status).")
        case nil: throw AssistantFailure.message("NVIDIA did not return an HTTP response.")
        }
        guard let json = try JSONSerialization.jsonObject(with: data) as? [String: Any],
              let result = (json["choices"] as? [[String: Any]])?.first else {
            throw AssistantFailure.message("Could not read the NVIDIA response.")
        }
        return (result, (json["usage"] as? [String: Any])?["total_tokens"] as? Int)
    }
}
