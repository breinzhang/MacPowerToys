import Foundation

extension ModuleID: CodingKeyRepresentable {}
extension HotkeyAction: CodingKeyRepresentable {}
public typealias HotkeyBinding = KeyCombo

public struct InputMethodRuleRecord: Codable, Sendable, Equatable {
    public var bundleID, displayName, sourceID, sourceName: String
    public var modeID: String?
    public var enabled: Bool

    public init(bundleID: String, displayName: String, sourceID: String, modeID: String? = nil,
                sourceName: String, enabled: Bool = true) {
        self.bundleID = bundleID
        self.displayName = displayName
        self.sourceID = sourceID
        self.modeID = modeID
        self.sourceName = sourceName
        self.enabled = enabled
    }
}

public struct PomodoroPreferencesRecord: Codable, Sendable, Equatable {
    public var focusMinutes = 25
    public var shortBreakMinutes = 5
    public var longBreakMinutes = 15
    public var longBreakInterval = 4
    public var notificationsEnabled = false
    public var showCountdown = true
    public init() {}

    public init(from decoder: Decoder) throws {
        let values = try decoder.container(keyedBy: CodingKeys.self)
        focusMinutes = try values.decode(Int.self, forKey: .focusMinutes)
        shortBreakMinutes = try values.decode(Int.self, forKey: .shortBreakMinutes)
        longBreakMinutes = try values.decode(Int.self, forKey: .longBreakMinutes)
        longBreakInterval = try values.decode(Int.self, forKey: .longBreakInterval)
        notificationsEnabled = try values.decode(Bool.self, forKey: .notificationsEnabled)
        showCountdown = try values.decodeIfPresent(Bool.self, forKey: .showCountdown) ?? true
    }
}

public struct TranslationPreferencesRecord: Codable, Sendable, Equatable {
    public var targetLanguage = "简体中文"
    public init() {}
}

public struct RecordingPreferencesRecord: Codable, Sendable, Equatable {
    public enum OutputMode: String, Codable, Sendable { case file, clipboard }
    public var outputMode: OutputMode = .file
    public var audioDirectoryBookmarkBase64, textDirectoryBookmarkBase64: String?
    public var audioDirectoryDisplayPath, textDirectoryDisplayPath: String?
    public init() {}
}

public struct ScreenCapturePreferencesRecord: Codable, Sendable, Equatable {
    public enum ImageFormat: String, CaseIterable, Codable, Sendable {
        case png, jpeg
    }

    public var saveDirectoryBookmarkBase64: String?
    public var saveDirectoryDisplayPath: String?
    public var imageFormat: ImageFormat = .png
    public var jpegQuality: Double = 0.9
    public var maxScrollHeightPixels: Int = 20_000

    public init(
        saveDirectoryBookmarkBase64: String? = nil,
        saveDirectoryDisplayPath: String? = nil,
        imageFormat: ImageFormat = .png,
        jpegQuality: Double = 0.9,
        maxScrollHeightPixels: Int = 20_000
    ) {
        self.saveDirectoryBookmarkBase64 = saveDirectoryBookmarkBase64
        self.saveDirectoryDisplayPath = saveDirectoryDisplayPath
        self.imageFormat = imageFormat
        self.jpegQuality = jpegQuality
        self.maxScrollHeightPixels = maxScrollHeightPixels
    }

    public init(from decoder: Decoder) throws {
        let values = try decoder.container(keyedBy: CodingKeys.self)
        saveDirectoryBookmarkBase64 = try values.decodeIfPresent(String.self, forKey: .saveDirectoryBookmarkBase64)
        saveDirectoryDisplayPath = try values.decodeIfPresent(String.self, forKey: .saveDirectoryDisplayPath)
        imageFormat = try values.decodeIfPresent(ImageFormat.self, forKey: .imageFormat) ?? .png
        jpegQuality = try values.decodeIfPresent(Double.self, forKey: .jpegQuality) ?? 0.9
        maxScrollHeightPixels = try values.decodeIfPresent(Int.self, forKey: .maxScrollHeightPixels) ?? 20_000
    }
}

public enum AIServiceRole: String, CaseIterable, Codable, CodingKeyRepresentable, Sendable {
    case translate
    case dictationASR = "dictation.asr"
    case dictationPolish = "dictation.polish"
    case recordingASR = "recording.asr"
    case recordingPolish = "recording.polish"
}

public struct AIServiceProfile: Codable, Sendable, Equatable, Identifiable {
    public let id: UUID
    public var name, baseURLString, modelID: String
    public internal(set) var credentialVersion = 0
    public internal(set) var hasStoredCredential = false
    public internal(set) var revision = 0

    public init(id: UUID = UUID(), name: String, baseURLString: String, modelID: String) {
        self.id = id
        self.name = name
        self.baseURLString = baseURLString
        self.modelID = modelID
    }

    public static func localTemplate() -> Self {
        Self(name: "oMLX", baseURLString: "http://127.0.0.1:8000/v1", modelID: "")
    }

    func updated(from old: Self?, replacingCredential: Bool) -> Self {
        var profile = self
        profile.revision = (old?.revision ?? 0) + 1
        let addressChanged = old?.baseURLString != baseURLString
        profile.credentialVersion = addressChanged ? 0 : (old?.credentialVersion ?? 0)
        if replacingCredential {
            profile.credentialVersion = (old?.credentialVersion ?? 0) + 1
        }
        profile.hasStoredCredential = profile.credentialVersion > 0
        return profile
    }

    public var canActivate: Bool {
        guard let url = try? EndpointURLValidator.validate(baseURLString) else { return false }
        return !modelID.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty &&
            (EndpointURLValidator.isLoopback(url) || hasStoredCredential)
    }
}

public struct LegacyAICandidate: Codable, Sendable, Equatable {
    public let name, baseURLString: String
}

public struct AIServiceRoleConfig: Codable, Sendable, Equatable {
    public internal(set) var profiles: [AIServiceProfile] = []
    public internal(set) var activeProfileID: UUID?
    public internal(set) var legacyCandidates: [LegacyAICandidate] = []
    public init() {}
}

public enum SettingsError: Error, Equatable {
    case invalidDocument, invalidEndpoint, readOnly, storage, credentialUnavailable, cleanupRequired
}

public enum EndpointURLValidator {
    public static func isLoopback(_ url: URL) -> Bool {
        ["127.0.0.1", "[::1]"].contains(URLComponents(url: url, resolvingAgainstBaseURL: false)?.percentEncodedHost)
    }

    @discardableResult public static func validate(_ string: String) throws -> URL {
        guard let parts = URLComponents(string: string, encodingInvalidCharacters: false),
              let url = parts.url, let host = parts.percentEncodedHost, !host.isEmpty,
              !host.contains("%"), parts.user == nil, parts.password == nil,
              parts.query == nil, parts.fragment == nil,
              let scheme = parts.scheme?.lowercased(),
              scheme == "https" || (scheme == "http" && isLoopback(url)),
              let authority = string.components(separatedBy: "://").dropFirst().first?.split(
                separator: "/", omittingEmptySubsequences: false).first,
              authority == host || (parts.port.map { (1...65535).contains($0) && authority == "\(host):\($0)" } ?? false)
        else { throw SettingsError.invalidEndpoint }

        var path = parts.percentEncodedPath
        while path.contains("%") {
            guard let decoded = path.removingPercentEncoding else { throw SettingsError.invalidEndpoint }
            path = decoded
        }
        let segments = path.lowercased().split(separator: "/")
        let normalized = "/" + segments.joined(separator: "/") + "/"
        guard !path.contains("\\"), !segments.contains("."), !segments.contains(".."),
              !["/models/", "/chat/completions/", "/audio/transcriptions/", "/v1/v1/"]
                .contains(where: normalized.contains) else { throw SettingsError.invalidEndpoint }
        return url
    }
}

public struct DictationPreferencesRecord: Codable, Sendable, Equatable {
    public var polishEnabled = true
    public init() {}

    public init(from decoder: Decoder) throws {
        let values = try decoder.container(keyedBy: CodingKeys.self)
        polishEnabled = try values.decodeIfPresent(Bool.self, forKey: .polishEnabled) ?? true
    }
}

private extension KeyedDecodingContainer {
    func decode(_ type: DictationPreferencesRecord.Type, forKey key: Key) throws -> DictationPreferencesRecord {
        try decodeIfPresent(type, forKey: key) ?? DictationPreferencesRecord()
    }
}

public struct AppSettingsDocument: Codable, Sendable, Equatable {
    private static let legacyHotkeyKeys: Set<String> = ["selectionTranslate"]

    public private(set) var schemaVersion = 3
    public var modules = Dictionary(uniqueKeysWithValues: ModuleID.allCases.map { ($0, true) })
    public var hotkeys = Dictionary(uniqueKeysWithValues: HotkeyAction.allCases.map { ($0, $0.defaultCombo) })
    public var inputMethodRules: [InputMethodRuleRecord] = []
    public var pomodoroPreferences = PomodoroPreferencesRecord()
    public var translationPreferences = TranslationPreferencesRecord()
    public var dictationPreferences = DictationPreferencesRecord()
    public var recordingPreferences = RecordingPreferencesRecord()
    public var screenCapturePreferences = ScreenCapturePreferencesRecord()
    public internal(set) var aiServices = Dictionary(uniqueKeysWithValues: AIServiceRole.allCases.map {
        ($0, AIServiceRoleConfig())
    })
    public init() {}

    public init(from decoder: Decoder) throws {
        let values = try decoder.container(keyedBy: CodingKeys.self)
        schemaVersion = try values.decode(Int.self, forKey: .schemaVersion)
        var decodedModules = try values.decode([ModuleID: Bool].self, forKey: .modules)
        if !decodedModules.isEmpty, decodedModules[.screenCapture] == nil {
            decodedModules[.screenCapture] = true
        }
        modules = decodedModules
        let rawHotkeys = try values.decode([String: KeyCombo].self, forKey: .hotkeys)
        var parsedHotkeys: [HotkeyAction: KeyCombo] = [:]
        for (rawKey, combo) in rawHotkeys {
            if Self.legacyHotkeyKeys.contains(rawKey) { continue }
            guard let action = HotkeyAction(rawValue: rawKey) else {
                throw DecodingError.dataCorruptedError(
                    forKey: .hotkeys, in: values, debugDescription: "Unknown hotkey action: \(rawKey)")
            }
            parsedHotkeys[action] = combo
        }
        if !parsedHotkeys.isEmpty {
            for added in [HotkeyAction.screenCapture, .scrollingCapture] where parsedHotkeys[added] == nil {
                var combo = added.defaultCombo
                if (try? HotkeyConflictValidator.validate(combo, for: added, in: parsedHotkeys)) == nil {
                    combo.enabled = false
                }
                parsedHotkeys[added] = combo
            }
        }
        hotkeys = parsedHotkeys
        inputMethodRules = try values.decode([InputMethodRuleRecord].self, forKey: .inputMethodRules)
        pomodoroPreferences = try values.decode(PomodoroPreferencesRecord.self, forKey: .pomodoroPreferences)
        translationPreferences = try values.decode(TranslationPreferencesRecord.self, forKey: .translationPreferences)
        dictationPreferences = try values.decode(DictationPreferencesRecord.self, forKey: .dictationPreferences)
        recordingPreferences = try values.decode(RecordingPreferencesRecord.self, forKey: .recordingPreferences)
        screenCapturePreferences = try values.decodeIfPresent(
            ScreenCapturePreferencesRecord.self, forKey: .screenCapturePreferences) ?? ScreenCapturePreferencesRecord()
        aiServices = try values.decode([AIServiceRole: AIServiceRoleConfig].self, forKey: .aiServices)
    }

    public func validate() throws {
        let p = pomodoroPreferences
        let s = screenCapturePreferences
        guard schemaVersion == 3, modules.count == ModuleID.allCases.count,
              hotkeys.count == HotkeyAction.allCases.count, aiServices.count == AIServiceRole.allCases.count,
              [p.focusMinutes, p.shortBreakMinutes, p.longBreakMinutes].allSatisfy((1...120).contains),
              (1...12).contains(p.longBreakInterval),
              (0.1...1.0).contains(s.jpegQuality),
              (2_000...50_000).contains(s.maxScrollHeightPixels),
              Set(inputMethodRules.map(\.bundleID)).count == inputMethodRules.count,
              inputMethodRules.allSatisfy({ !$0.bundleID.isEmpty && !$0.sourceID.isEmpty }),
              !translationPreferences.targetLanguage.isEmpty else { throw SettingsError.invalidDocument }
        for (action, combo) in hotkeys {
            try HotkeyConflictValidator.validate(combo, for: action, in: hotkeys)
        }
        for config in aiServices.values {
            guard Set(config.profiles.map(\.id)).count == config.profiles.count else {
                throw SettingsError.invalidDocument
            }
            for candidate in config.legacyCandidates { try EndpointURLValidator.validate(candidate.baseURLString) }
            for profile in config.profiles {
                try EndpointURLValidator.validate(profile.baseURLString)
                guard !profile.name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
                      (0..<Int.max).contains(profile.revision), (0..<Int.max).contains(profile.credentialVersion),
                      profile.hasStoredCredential == (profile.credentialVersion > 0)
                else { throw SettingsError.invalidDocument }
            }
            if let id = config.activeProfileID,
               !config.profiles.contains(where: { $0.id == id && $0.canActivate }) {
                throw SettingsError.invalidDocument
            }
        }
    }

    static func migrate(_ data: Data) throws -> Self {
        typealias Object = [String: Any]
        guard let old = try JSONSerialization.jsonObject(with: data) as? Object,
              var fields = try JSONSerialization.jsonObject(with: JSONEncoder().encode(Self())) as? Object
        else { throw SettingsError.invalidDocument }
        for key in fields.keys where key != "schemaVersion" && key != "aiServices" {
            guard let value = old[key] else { continue }
            if let defaults = fields[key] as? Object, let changes = value as? Object {
                fields[key] = defaults.merging(changes) { _, new in new }
            } else { fields[key] = value }
        }
        var document = try JSONDecoder().decode(Self.self, from: JSONSerialization.data(withJSONObject: fields))
        var candidates: [LegacyAICandidate] = []
        func collect(_ value: Any) {
            if let array = value as? [Any] { array.forEach(collect) }
            guard let object = value as? Object else { return }
            if let name = object["name"] as? String,
               let address = (object["baseURLString"] ?? object["baseURL"]) as? String,
               (try? EndpointURLValidator.validate(address)) != nil {
                let candidate = LegacyAICandidate(name: name, baseURLString: address)
                if !candidates.contains(candidate) { candidates.append(candidate) }
            }
            for key in object.keys.sorted() { if let child = object[key] { collect(child) } }
        }
        collect(old)
        for role in AIServiceRole.allCases { document.aiServices[role]?.legacyCandidates = candidates }
        try document.validate()
        return document
    }
}

public enum SettingsLoadState: Sendable, Equatable {
    case loaded(AppSettingsDocument)
    case migrated(AppSettingsDocument, backupDirectoryURL: URL)
    case readOnlyCorrupted(reason: SettingsError, rawFileURL: URL)
    case readOnlyUnsupportedSchema(version: Int, rawFileURL: URL)
}
