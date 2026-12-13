#if canImport(Merry) && !CHINA_BUILD && !targetEnvironment(macCatalyst)

import Foundation
import Merry

/// Maps the AI agent's selected model and authentication mode onto a Merry provider.
enum MerryProviderResolver {
    enum Failure: LocalizedError {
        case noModel
        case missingKey(String)
        case chatGPTSignInRequired
        case unsupported(String)

        var errorDescription: String? {
            switch self {
            case .noModel:
                return "no AI model is configured. Add a provider in Settings > AI Assistant."
            case .missingKey(let provider):
                return "no API key is stored for \(provider)."
            case .chatGPTSignInRequired:
                return "Sign in with ChatGPT and enable plan usage in Settings > AI Assistant."
            case .unsupported(let provider):
                return "\(provider) is not supported by merry yet. Pick another model in Settings > AI Assistant."
            }
        }
    }

    static func resolve(modelID requested: String? = nil) -> Result<Merry.Provider, Failure> {
        let credentials = AICredentialsManager.shared
        let modelID = requested ?? credentials.validatedSelectedModelID
        guard !modelID.isEmpty else {
            if credentials.openAIAuthMode == .chatgptSignIn && !credentials.hasChatGPTSignIn {
                return .failure(.chatGPTSignInRequired)
            }
            return .failure(.noModel)
        }

        if let custom = credentials.customProvider(for: modelID) {
            guard let key = credentials.loadAPIKey(for: custom) else {
                return .failure(.missingKey(custom.name))
            }
            let window = contextWindow(custom.allModels.first { $0.id == modelID })
            switch custom.apiFormat {
            case .openAIResponses, .openAIChatCompletions:
                return .success(.openAICompatible(
                    apiKey: key,
                    model: modelID,
                    baseURL: custom.resolvedAPIRoot,
                    protocol: custom.apiFormat == .openAIResponses ? .responses : .chatCompletions,
                    contextWindowTokens: window
                ))
            case .anthropicMessages:
                // Merry appends /v1/messages itself.
                var root = custom.resolvedAPIRoot
                if root.hasSuffix("/v1") { root.removeLast(3) }
                return .success(.anthropic(apiKey: key, model: modelID, baseURL: root, contextWindowTokens: window))
            }
        }

        if let model = AIProviderModel.anthropicModel(id: modelID) {
            guard let key = credentials.loadAnthropicAPIKey() else { return .failure(.missingKey("Anthropic")) }
            return .success(.anthropic(apiKey: key, model: modelID, contextWindowTokens: contextWindow(model)))
        }

        if AIProviderModel.bedrockModel(id: modelID) != nil {
            return .failure(.unsupported("AWS Bedrock"))
        }

        if let model = AIProviderModel.googleModel(id: modelID) {
            guard let key = credentials.loadGoogleAPIKey() else { return .failure(.missingKey("Google")) }
            return .success(.openAICompatible(
                apiKey: key,
                model: modelID,
                baseURL: "https://generativelanguage.googleapis.com/v1beta/openai",
                protocol: .chatCompletions,
                contextWindowTokens: contextWindow(model)
            ))
        }

        if let model = credentials.openRouterDiscoveredModels.first(where: { $0.id == modelID }) {
            guard let key = credentials.loadOpenRouterAPIKey() else { return .failure(.missingKey("OpenRouter")) }
            return .success(.openAICompatible(
                apiKey: key,
                model: modelID,
                baseURL: OpenRouterProvider.defaultBaseURL,
                protocol: .chatCompletions,
                contextWindowTokens: contextWindow(model)
            ))
        }

        if credentials.openAIAuthMode == .chatgptSignIn {
            guard credentials.hasChatGPTSignIn else { return .failure(.chatGPTSignInRequired) }
            let model = ChatGPTModelStore.shared.model(id: modelID)
            return .success(.chatGPTPlan(
                model: modelID,
                contextWindowTokens: model.flatMap { $0.contextWindow > 0 ? UInt64($0.contextWindow) : nil }
            ))
        }
        guard let key = credentials.loadAPIKey(for: OpenAIProvider.providerID) else {
            return .failure(.missingKey("OpenAI"))
        }
        let model = AIProviderModel.openAIModels.first { $0.id == modelID }
        return .success(.openAI(apiKey: key, model: modelID, protocol: .responses, contextWindowTokens: contextWindow(model)))
    }

    private static func contextWindow(_ model: AIProviderModel?) -> UInt64? {
        model?.contextWindowTokens.flatMap { $0 > 0 ? UInt64($0) : nil }
    }
}

#endif
