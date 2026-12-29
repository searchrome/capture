import Combine
import Foundation

@MainActor
final class AppSettings: ObservableObject {
    static let shared = AppSettings()

    enum OCREngine: String, Codable, CaseIterable {
        case llm
        case onDevice

        var other: Self { self == .llm ? .onDevice : .llm }
        var displayName: String { self == .llm ? "AI provider" : "On-device OCR" }
        var workingStatus: String { self == .llm ? "Using AI provider…" : "Using on-device OCR…" }
        var switchTitle: String { self == .llm ? "Use OCR" : "Use AI" }
    }

    enum TranslationDisplay: String, CaseIterable { case overlay, panel }

    static let languages = [
        "English", "Turkish", "German", "French", "Spanish", "Italian",
        "Portuguese", "Dutch", "Russian", "Ukrainian", "Polish", "Greek",
        "Arabic", "Persian", "Hebrew", "Hindi", "Chinese (Simplified)",
        "Chinese (Traditional)", "Japanese", "Korean", "Indonesian",
        "Vietnamese", "Thai", "Swedish"
    ]

    private let defaults: UserDefaults

    @Published var useOpenRouter: Bool {
        didSet {
            defaults.set(useOpenRouter, forKey: "useOpenRouter")
            apiKeyRequired = false
        }
    }
    @Published var creditsSlug: String { didSet { defaults.set(creditsSlug, forKey: "creditsSlug") } }
    @Published var creditsFeature: String { didSet { defaults.set(creditsFeature, forKey: "creditsFeature") } }
    @Published var creditsBalance: String?
    var activeVisionModel: String { useOpenRouter ? visionModel : creditsFeature }
    var activeChatModel: String { useOpenRouter ? chatModel : creditsFeature }
    var requestImageSide: Int { useOpenRouter ? maxImageSide : min(maxImageSide, 1536) }
    func aiClient() -> LLMClient { LLMClient(credits: !useOpenRouter) }

    @Published var apiKeyRequired = false
    @Published var hotkeyError: String?
    @Published var documentHotkey: Hotkey {
        didSet { defaults.set(try? JSONEncoder().encode(documentHotkey), forKey: "documentHotkey") }
    }
    @Published var hotkey: Hotkey {
        didSet { defaults.set(try? JSONEncoder().encode(hotkey), forKey: "hotkey") }
    }
    @Published var visionModel: String { didSet { defaults.set(visionModel, forKey: "visionModel") } }
    @Published var chatModel: String { didSet { defaults.set(chatModel, forKey: "chatModel") } }
    @Published var disableReasoning: Bool { didSet { defaults.set(disableReasoning, forKey: "disableReasoning") } }
    @Published var targetLanguage: String { didSet { defaults.set(targetLanguage, forKey: "targetLanguage") } }
    @Published var ocrEngine: OCREngine { didSet { defaults.set(ocrEngine.rawValue, forKey: "ocrEngine") } }
    @Published var preferFastOCR: Bool { didSet { defaults.set(preferFastOCR, forKey: "preferFastOCR") } }
    @Published var translationDisplay: TranslationDisplay { didSet { defaults.set(translationDisplay.rawValue, forKey: "translationDisplay") } }
    @Published var autoCopy: Bool { didSet { defaults.set(autoCopy, forKey: "autoCopy") } }
    @Published var maxImageSide: Int { didSet { defaults.set(maxImageSide, forKey: "maxImageSide") } }
    @Published var askBeforeActing: Bool { didSet { defaults.set(askBeforeActing, forKey: "askBeforeActing") } }

    init(defaults: UserDefaults = .standard) {
        self.defaults = defaults
        useOpenRouter = defaults.bool(forKey: "useOpenRouter")
        creditsSlug = defaults.string(forKey: "creditsSlug")
            ?? Bundle.main.object(forInfoDictionaryKey: "CookThisAppSlug") as? String ?? ""
        creditsFeature = defaults.string(forKey: "creditsFeature")
            ?? Bundle.main.object(forInfoDictionaryKey: "CookThisAppFeature") as? String ?? "default"
        defaults.register(defaults: [
            "visionModel": "qwen/qwen3.7-flash", "chatModel": "qwen/qwen3.7-flash",
            "disableReasoning": true, "targetLanguage": "English",
            "ocrEngine": OCREngine.llm.rawValue, "translationDisplay": TranslationDisplay.overlay.rawValue, "autoCopy": true,
            "maxImageSide": 2048, "askBeforeActing": true
        ])
        documentHotkey = defaults.data(forKey: "documentHotkey")
            .flatMap { try? JSONDecoder().decode(Hotkey.self, from: $0) } ?? .documentText
        hotkey = defaults.data(forKey: "hotkey")
            .flatMap { try? JSONDecoder().decode(Hotkey.self, from: $0) } ?? .default
        visionModel = defaults.string(forKey: "visionModel") ?? "qwen/qwen3.7-flash"
        chatModel = defaults.string(forKey: "chatModel") ?? "qwen/qwen3.7-flash"
        disableReasoning = defaults.bool(forKey: "disableReasoning")
        targetLanguage = defaults.string(forKey: "targetLanguage") ?? "English"
        ocrEngine = defaults.string(forKey: "ocrEngine").flatMap(OCREngine.init(rawValue:)) ?? .llm
        preferFastOCR = defaults.bool(forKey: "preferFastOCR")
        translationDisplay = defaults.string(forKey: "translationDisplay").flatMap(TranslationDisplay.init(rawValue:)) ?? .overlay
        autoCopy = defaults.bool(forKey: "autoCopy")
        maxImageSide = defaults.integer(forKey: "maxImageSide")
        askBeforeActing = defaults.bool(forKey: "askBeforeActing")
    }
}
