import SwiftUI
import UniformTypeIdentifiers
import CryptoKit
import RNCryptor

enum SEBGeneratorError: LocalizedError {
    case invalidGoogleFormURL
    case missingQuitPassword

    var errorDescription: String? {
        switch self {
        case .invalidGoogleFormURL:
            return "Please paste a valid Google Forms link (docs.google.com/forms/... or forms.gle/...)."
        case .missingQuitPassword:
            return "Please enter a Teacher Unlock/Quit Password so devices can always be unlocked."
        }
    }
}

struct URLFilterRule: Identifiable, Codable, Equatable {
    var id: UUID = UUID()
    var expression: String
    var isAllowed: Bool
    var isActive: Bool = true
    var note: String = ""

    private static let storageKey = "SEBGenerator.SavedFilterRules.v1"

    /// Default working rules for Google Forms, Google Sign-In redirects, and Google Search blocking.
    static let defaultRules: [URLFilterRule] = [
        // Block rules (SEB evaluates Block rules before Allow rules)
        URLFilterRule(expression: "*.google.com/search*", isAllowed: false, note: "Block Google Search"),
        URLFilterRule(expression: "google.com/search*", isAllowed: false, note: "Block Google Search (root)"),
        URLFilterRule(expression: "www.google.com/webhp*", isAllowed: false, note: "Block Google Search homepage"),

        // Google Forms paths
        URLFilterRule(expression: "docs.google.com/forms/*", isAllowed: true, note: "Google Forms responder & paths"),
        URLFilterRule(expression: "docs.google.com/a/*/forms/*", isAllowed: true, note: "Google Workspace domain forms"),
        URLFilterRule(expression: "forms.gle/*", isAllowed: true, note: "Shortened Google Forms links"),

        // Google Account Sign-In & post-login cookie handoff hops
        URLFilterRule(expression: "accounts.google.com", isAllowed: true, note: "Google Account sign-in"),
        URLFilterRule(expression: "accounts.youtube.com", isAllowed: true, note: "Google/YouTube auth cookie sync"),
        URLFilterRule(expression: "www.google.com/accounts/*", isAllowed: true, note: "Google account session redirect"),
        URLFilterRule(expression: "google.com/accounts/*", isAllowed: true, note: "Google account redirect (root)"),
        URLFilterRule(expression: "gds.google.com", isAllowed: true, note: "Google Workspace interstitials"),
        URLFilterRule(expression: "myaccount.google.com", isAllowed: true, note: "Google post-login session check"),
        URLFilterRule(expression: "ogs.google.com", isAllowed: true, note: "Google account switcher widget"),

        // Required Google static assets, fonts, and embedded Form images
        URLFilterRule(expression: "*.gstatic.com", isAllowed: true, note: "Google scripts, CSS & fonts"),
        URLFilterRule(expression: "*.googleusercontent.com", isAllowed: true, note: "Embedded Google Form images"),
        URLFilterRule(expression: "apis.google.com", isAllowed: true, note: "Google client APIs"),
        URLFilterRule(expression: "*.googleapis.com", isAllowed: true, note: "Google web fonts & form APIs"),
        URLFilterRule(expression: "play.google.com/log*", isAllowed: true, note: "Google Forms telemetry endpoint")
    ]

    static func loadSavedRules() -> [URLFilterRule] {
        guard let data = UserDefaults.standard.data(forKey: storageKey),
              let decoded = try? JSONDecoder().decode([URLFilterRule].self, from: data),
              !decoded.isEmpty else {
            return defaultRules
        }
        return decoded
    }

    static func saveRules(_ rules: [URLFilterRule]) {
        if let encoded = try? JSONEncoder().encode(rules) {
            UserDefaults.standard.set(encoded, forKey: storageKey)
        }
    }

    static func resetSavedRules() -> [URLFilterRule] {
        UserDefaults.standard.removeObject(forKey: storageKey)
        return defaultRules
    }
}

struct ExamConfiguration {
    var rawFormURL: String = ""
    var quitPassword: String = ""
    var examStartPassword: String = ""
    var enableConfirmationQuitLink: Bool = true
    var customQuitURL: String = "https://safeexambrowser.org/quit"
    var allowSpellCheck: Bool = false
    var clearCookies: Bool = true
    var showBlockedURLAlert: Bool = true
    var optionalSSODomain: String = ""
    var filterRules: [URLFilterRule] = URLFilterRule.loadSavedRules()
}

enum SEBGenerator {

    /// Strips `http://` or `https://` and trailing slashes while preserving `/*` wildcards.
    static func sanitizeFilterExpression(_ raw: String) -> String {
        var cleaned = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        if cleaned.lowercased().hasPrefix("https://") {
            cleaned = String(cleaned.dropFirst("https://".count))
        } else if cleaned.lowercased().hasPrefix("http://") {
            cleaned = String(cleaned.dropFirst("http://".count))
        }
        while cleaned.hasSuffix("/") {
            cleaned.removeLast()
        }
        return cleaned
    }

    /// Cleans a Google Form URL and converts accidental `/edit` links into `/viewform` links.
    static func normalizeGoogleFormURL(_ input: String) throws -> String {
        let trimmed = input.trimmingCharacters(in: .whitespacesAndNewlines)
        guard var components = URLComponents(string: trimmed),
              let scheme = components.scheme?.lowercased(),
              (scheme == "https" || scheme == "http"),
              let host = components.host?.lowercased() else {
            throw SEBGeneratorError.invalidGoogleFormURL
        }

        components.scheme = "https"

        if host == "forms.gle" {
            let path = components.path.trimmingCharacters(in: CharacterSet(charactersIn: "/"))
            guard !path.isEmpty else { throw SEBGeneratorError.invalidGoogleFormURL }
            return "https://forms.gle/\(path)"
        }

        if host == "docs.google.com" && components.path.hasPrefix("/forms/") {
            var path = components.path
            if path.hasSuffix("/edit/") {
                path = String(path.dropLast("/edit/".count)) + "/viewform"
            } else if path.hasSuffix("/edit") {
                path = String(path.dropLast("/edit".count)) + "/viewform"
            } else if path.hasSuffix("/") {
                path += "viewform"
            }

            components.path = path
            components.query = nil
            components.fragment = nil

            guard let finalURL = components.url?.absoluteString else {
                throw SEBGeneratorError.invalidGoogleFormURL
            }
            return finalURL
        }

        throw SEBGeneratorError.invalidGoogleFormURL
    }

    /// Generates the binary .seb file Data per Safe Exam Browser's specification.
    static func generateSEBData(from config: ExamConfiguration) throws -> Data {
        let quitPass = config.quitPassword.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !quitPass.isEmpty else {
            throw SEBGeneratorError.missingQuitPassword
        }

        let cleanStartURL = try normalizeGoogleFormURL(config.rawFormURL)
        let hashedQuitPassword = sha256Hex(quitPass)

        // Convert user-configured filter rules into SEB plist dictionaries
        var filterRules: [[String: Any]] = config.filterRules.compactMap { rule in
            let expr = sanitizeFilterExpression(rule.expression)
            guard !expr.isEmpty else { return nil }
            return [
                "action": rule.isAllowed ? 1 : 0,
                "active": rule.isActive,
                "expression": expr,
                "regex": false
            ]
        }

        // Optional federated SSO domain (if entered directly on the main form)
        let sso = sanitizeFilterExpression(config.optionalSSODomain)
        if !sso.isEmpty {
            filterRules.append(makeRule(expression: sso, allow: true))
        }

        // Allow the Confirmation Quit URL and Google Forms' redirect wrapper for that exact link
        let quitURLTrimmed = config.customQuitURL.trimmingCharacters(in: .whitespacesAndNewlines)
        if config.enableConfirmationQuitLink && !quitURLTrimmed.isEmpty {
            let strippedQuit = sanitizeFilterExpression(quitURLTrimmed)
            let encodedQuit = strippedQuit.replacingOccurrences(of: "/", with: "%2F")

            filterRules.append(makeRule(expression: strippedQuit, allow: true))
            filterRules.append(makeRule(expression: "*.google.com/url?q=*\(strippedQuit)*", allow: true))
            filterRules.append(makeRule(expression: "*.google.com/url?q=*\(encodedQuit)*", allow: true))
        }

        var plistDict: [String: Any] = [
            "originatorVersion": "SEB_OSX_3.7",
            "sebConfigPurpose": 0,
            "sebMode": 0,
            "startURL": cleanStartURL,

            // Force modern WKWebView on macOS (value 3 = Force/Prefer Modern WebView)
            "browserWindowWebView": 3,
            "sendBrowserExamKey": false,

            // iPad Lockdown: Assessment Mode (AAC) & Autonomous Single App Mode (ASAM)
            "mobileEnableASAM": true,
            "mobileAllowSingleAppMode": true,
            "mobileEnableGuidedAccess": false,
            "mobilePreventAutoLock": true,
            "showSettingsInApp": false,

            // Exam Security & Popup Handling for Auth Flows
            "allowQuit": true,
            "ignoreExitKeys": false,
            "hashedQuitPassword": hashedQuitPassword,
            "allowSiri": false,
            "allowDictation": false,
            "allowSpellCheck": config.allowSpellCheck,
            "browserWindowAllowReload": true,
            "showReloadWarning": true,
            "blockPopUpWindows": false,
            "newBrowserWindowByLinkPolicy": 2,
            "newBrowserWindowByScriptPolicy": 2,

            // Shared-iPad Google Account Cookie Isolation
            "examSessionClearCookiesOnStart": config.clearCookies,
            "examSessionClearCookiesOnEnd": config.clearCookies,

            // URL Filtering
            "URLFilterEnable": true,
            "URLFilterEnableContentFilter": false,
            "URLFilterMessage": config.showBlockedURLAlert ? 1 : 0,
            "URLFilterRules": filterRules
        ]

        if config.enableConfirmationQuitLink && !quitURLTrimmed.isEmpty {
            plistDict["quitURL"] = quitURLTrimmed
            plistDict["quitURLConfirm"] = true
        }

        let xmlPlistData = try PropertyListSerialization.data(
            fromPropertyList: plistDict,
            format: .xml,
            options: 0
        )

        let innerGzipped = try xmlPlistData.gzipped()

        var prefixedPayload = Data()
        let startPass = config.examStartPassword.trimmingCharacters(in: .whitespacesAndNewlines)

        if !startPass.isEmpty {
            let encryptedData = RNCryptor.encrypt(data: innerGzipped, withPassword: startPass)
            prefixedPayload.append(Data("pswd".utf8))
            prefixedPayload.append(encryptedData)
        } else {
            prefixedPayload.append(Data("plnd".utf8))
            prefixedPayload.append(innerGzipped)
        }

        return try prefixedPayload.gzipped()
    }

    private static func makeRule(expression: String, allow: Bool) -> [String: Any] {
        return [
            "action": allow ? 1 : 0,
            "active": true,
            "expression": expression,
            "regex": false
        ]
    }

    private static func sha256Hex(_ input: String) -> String {
        let digest = SHA256.hash(data: Data(input.utf8))
        return digest.map { String(format: "%02x", $0) }.joined()
    }
}

struct SEBFileDocument: FileDocument {
    static var readableContentTypes: [UTType] {
        [UTType(filenameExtension: "seb", conformingTo: .data) ?? .data]
    }

    var data: Data

    init(data: Data = Data()) {
        self.data = data
    }

    init(configuration: ReadConfiguration) throws {
        self.data = configuration.file.regularFileContents ?? Data()
    }

    func fileWrapper(configuration: WriteConfiguration) throws -> FileWrapper {
        FileWrapper(regularFileWithContents: data)
    }
}
