import Foundation
import Security
import AppKit
import Combine

struct Credential: Identifiable, Codable, Hashable, Sendable {
    var id: UUID
    var title: String
    var domain: String
    var username: String
    var password: String
    var notes: String
    var otpAuth: String
    var createdAt: Date
    var updatedAt: Date
    var lastUsed: Date?

    init(id: UUID = UUID(), title: String = "", domain: String, username: String, password: String, notes: String = "", otpAuth: String = "", createdAt: Date = Date(), updatedAt: Date = Date(), lastUsed: Date? = nil) {
        self.id = id
        self.title = title
        self.domain = domain
        self.username = username
        self.password = password
        self.notes = notes
        self.otpAuth = otpAuth
        self.createdAt = createdAt
        self.updatedAt = updatedAt
        self.lastUsed = lastUsed
    }

    var displayTitle: String {
        if !title.isEmpty { return title }
        return domain.isEmpty ? username : domain
    }
}

enum PasswordVaultError: LocalizedError {
    case unreadableCSV
    case emptyCSV
    case missingColumns

    var errorDescription: String? {
        switch self {
        case .unreadableCSV: return "The selected file is not a readable UTF-8 CSV."
        case .emptyCSV: return "The selected CSV does not contain any password rows."
        case .missingColumns: return "The CSV must include Username and Password columns. Apple Passwords exports Title, URL, Username, Password, Notes, and OTPAuth."
        }
    }
}

@MainActor
final class PasswordVault: ObservableObject {
    @Published private(set) var credentials: [Credential] = []
    @Published var lastError: String?
    @Published var lastMessage: String?

    private let service = "com.sling.browser.password-vault"
    private let account = "primary"

    init() {
        load()
    }

    func load() {
        let query: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecAttrAccount as String: account,
            kSecReturnData as String: true,
            kSecMatchLimit as String: kSecMatchLimitOne
        ]
        var item: CFTypeRef?
        let status = SecItemCopyMatching(query as CFDictionary, &item)
        if status == errSecItemNotFound {
            credentials = []
            return
        }
        guard status == errSecSuccess, let data = item as? Data else {
            lastError = "The password vault could not be opened (Keychain status \(status))."
            return
        }
        do {
            credentials = try JSONDecoder().decode([Credential].self, from: data)
        } catch {
            lastError = "The password vault could not be decoded."
        }
    }

    func upsert(_ credential: Credential) {
        var updated = credential
        updated.domain = Self.domain(from: credential.domain) ?? Self.normalizedHost(credential.domain)
        updated.updatedAt = Date()
        if let index = credentials.firstIndex(where: { $0.id == credential.id }) {
            credentials[index] = updated
        } else if let index = credentials.firstIndex(where: { $0.domain.caseInsensitiveCompare(updated.domain) == .orderedSame && $0.username == updated.username }) {
            updated.id = credentials[index].id
            updated.createdAt = credentials[index].createdAt
            credentials[index] = updated
        } else {
            credentials.append(updated)
        }
        sortCredentials()
        persist()
    }

    func delete(_ credential: Credential) {
        credentials.removeAll { $0.id == credential.id }
        persist()
    }

    func markUsed(_ credential: Credential) {
        guard let index = credentials.firstIndex(where: { $0.id == credential.id }) else { return }
        credentials[index].lastUsed = Date()
        persist()
    }

    func credentials(for host: String) -> [Credential] {
        let normalized = Self.normalizedHost(host)
        guard !normalized.isEmpty else { return [] }
        return credentials.filter { credential in
            let domain = Self.normalizedHost(credential.domain)
            guard !domain.isEmpty else { return false }
            return normalized == domain || normalized.hasSuffix("." + domain) || domain.hasSuffix("." + normalized)
        }
        .sorted { ($0.lastUsed ?? .distantPast) > ($1.lastUsed ?? .distantPast) }
    }

    func allCredentials(matching query: String) -> [Credential] {
        let trimmed = query.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return credentials }
        return credentials.filter {
            $0.displayTitle.localizedCaseInsensitiveContains(trimmed) ||
            $0.domain.localizedCaseInsensitiveContains(trimmed) ||
            $0.username.localizedCaseInsensitiveContains(trimmed)
        }
    }

    @discardableResult
    func importApplePasswordsCSV(from url: URL) throws -> Int {
        let accessed = url.startAccessingSecurityScopedResource()
        defer { if accessed { url.stopAccessingSecurityScopedResource() } }
        let data = try Data(contentsOf: url)
        return try importApplePasswordsCSV(data: data)
    }

    @discardableResult
    func importApplePasswordsCSV(data: Data) throws -> Int {
        guard var text = String(data: data, encoding: .utf8) else {
            throw PasswordVaultError.unreadableCSV
        }
        if text.hasPrefix("\u{FEFF}") { text.removeFirst() }
        let rows = CSVParser.rows(from: text)
        guard rows.count > 1 else { throw PasswordVaultError.emptyCSV }

        let headers = rows[0].map { $0.trimmingCharacters(in: .whitespacesAndNewlines).lowercased() }
        func index(_ names: [String]) -> Int? {
            for name in names {
                if let found = headers.firstIndex(of: name) { return found }
            }
            return nil
        }
        guard let usernameIndex = index(["username", "user name", "login", "email"]),
              let passwordIndex = index(["password", "pass"]) else {
            throw PasswordVaultError.missingColumns
        }
        let titleIndex = index(["title", "name", "label"])
        let urlIndex = index(["url", "website", "site"])
        let notesIndex = index(["notes", "note"])
        let otpIndex = index(["otpauth", "otp", "one-time password"])

        var imported = 0
        for row in rows.dropFirst() {
            guard row.count > max(usernameIndex, passwordIndex) else { continue }
            let username = row[usernameIndex].trimmingCharacters(in: .whitespacesAndNewlines)
            let password = row[passwordIndex]
            guard !password.isEmpty else { continue }
            let urlString = urlIndex.flatMap { row.indices.contains($0) ? row[$0] : nil } ?? ""
            let domain = Self.domain(from: urlString) ?? ""
            let title = titleIndex.flatMap { row.indices.contains($0) ? row[$0] : nil } ?? ""
            let notes = notesIndex.flatMap { row.indices.contains($0) ? row[$0] : nil } ?? ""
            let otp = otpIndex.flatMap { row.indices.contains($0) ? row[$0] : nil } ?? ""

            if let existing = credentials.firstIndex(where: {
                $0.domain.caseInsensitiveCompare(domain) == .orderedSame && $0.username == username
            }) {
                credentials[existing].title = title.isEmpty ? credentials[existing].title : title
                credentials[existing].password = password
                credentials[existing].notes = notes
                credentials[existing].otpAuth = otp
                credentials[existing].updatedAt = Date()
            } else {
                credentials.append(Credential(
                    title: title,
                    domain: domain,
                    username: username,
                    password: password,
                    notes: notes,
                    otpAuth: otp
                ))
            }
            imported += 1
        }
        sortCredentials()
        persist()
        lastMessage = "Imported \(imported) password\(imported == 1 ? "" : "s") from Apple Passwords."
        return imported
    }

    func exportCSV() -> String {
        var lines = ["Title,URL,Username,Password,Notes,OTPAuth"]
        for credential in credentials {
            let fields = [
                credential.displayTitle,
                credential.domain.isEmpty ? "" : "https://\(credential.domain)",
                credential.username,
                credential.password,
                credential.notes,
                credential.otpAuth
            ]
            lines.append(fields.map(CSVParser.escape).joined(separator: ","))
        }
        return lines.joined(separator: "\n") + "\n"
    }

    func openApplePasswords() {
        if let url = NSWorkspace.shared.urlForApplication(withBundleIdentifier: "com.apple.Passwords") {
            NSWorkspace.shared.openApplication(at: url, configuration: NSWorkspace.OpenConfiguration()) { [weak self] _, error in
                if let error {
                    Task { @MainActor in self?.lastError = "Could not open Passwords: \(error.localizedDescription)" }
                }
            }
        } else if let url = URL(string: "x-apple.systempreferences:com.apple.Passwords-Settings.extension") {
            NSWorkspace.shared.open(url)
        }
    }

    func openAutoFillSettings() {
        if let url = URL(string: "x-apple.systempreferences:com.apple.AutoFill-Settings.extension") {
            NSWorkspace.shared.open(url)
        } else if let url = URL(string: "x-apple.systempreferences:com.apple.Passwords-Settings.extension") {
            NSWorkspace.shared.open(url)
        }
    }

    private func sortCredentials() {
        credentials.sort {
            $0.displayTitle.localizedCaseInsensitiveCompare($1.displayTitle) == .orderedAscending
        }
    }

    private func persist() {
        do {
            let data = try JSONEncoder().encode(credentials)
            let query: [String: Any] = [
                kSecClass as String: kSecClassGenericPassword,
                kSecAttrService as String: service,
                kSecAttrAccount as String: account
            ]
            let updateAttributes: [String: Any] = [
                kSecValueData as String: data
            ]
            let status = SecItemUpdate(query as CFDictionary, updateAttributes as CFDictionary)
            if status == errSecItemNotFound {
                var addQuery = query
                addQuery[kSecValueData as String] = data
                addQuery[kSecAttrAccessible as String] = kSecAttrAccessibleWhenUnlocked
                let addStatus = SecItemAdd(addQuery as CFDictionary, nil)
                if addStatus != errSecSuccess {
                    lastError = "Could not save passwords to Keychain (status \(addStatus))."
                }
            } else if status != errSecSuccess {
                lastError = "Could not update Keychain (status \(status))."
            }
        } catch {
            lastError = "Could not encode passwords: \(error.localizedDescription)"
        }
    }

    static func normalizedHost(_ host: String) -> String {
        var value = host.lowercased()
            .trimmingCharacters(in: .whitespacesAndNewlines)
            .trimmingCharacters(in: CharacterSet(charactersIn: "."))
        if value.hasPrefix("www.") {
            value.removeFirst(4)
        }
        return value
    }

    static func domain(from urlString: String) -> String? {
        var value = urlString.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !value.isEmpty else { return nil }
        if !value.contains("://") { value = "https://" + value }
        guard let host = URLComponents(string: value)?.host else { return nil }
        return normalizedHost(host)
    }

}

enum CSVParser {
    static func rows(from text: String) -> [[String]] {
        var rows: [[String]] = []
        var row: [String] = []
        var field = ""
        var inQuotes = false
        let characters = Array(text)
        var index = 0

        while index < characters.count {
            let character = characters[index]
            if inQuotes {
                if character == "\"" {
                    if index + 1 < characters.count, characters[index + 1] == "\"" {
                        field.append("\"")
                        index += 2
                        continue
                    }
                    inQuotes = false
                } else {
                    field.append(character)
                }
            } else {
                switch character {
                case "\"":
                    inQuotes = true
                case ",":
                    row.append(field)
                    field = ""
                case "\n":
                    row.append(field)
                    rows.append(row)
                    row = []
                    field = ""
                case "\r":
                    break
                default:
                    field.append(character)
                }
            }
            index += 1
        }
        if !field.isEmpty || !row.isEmpty {
            row.append(field)
            rows.append(row)
        }
        return rows.filter { !$0.allSatisfy { $0.trimmingCharacters(in: .whitespaces).isEmpty } }
    }

    static func escape(_ value: String) -> String {
        if value.contains(",") || value.contains("\"") || value.contains("\n") || value.contains("\r") {
            return "\"" + value.replacingOccurrences(of: "\"", with: "\"\"") + "\""
        }
        return value
    }
}
