import SwiftUI
import AppKit
import UniformTypeIdentifiers

struct PasswordPopoverView: View {
    @EnvironmentObject private var browser: BrowserModel
    @EnvironmentObject private var vault: PasswordVault
    @EnvironmentObject private var webStore: WebViewStore
    @Environment(\.dismiss) private var dismiss

    @State private var search = ""
    @State private var showingAdd = false
    @State private var draft: Credential?

    private var host: String { webStore.currentHost ?? "" }
    private var matches: [Credential] { vault.credentials(for: host) }
    private var results: [Credential] { vault.allCredentials(matching: search) }

    var body: some View {
        VStack(spacing: 0) {
            HStack(spacing: 8) {
                Image(systemName: "key.fill")
                    .foregroundStyle(.yellow)
                VStack(alignment: .leading, spacing: 1) {
                    Text("Passwords")
                        .font(.system(size: 13, weight: .semibold))
                    Text(host.isEmpty ? "Sling's encrypted vault" : "For \(host)")
                        .font(.system(size: 10.5))
                        .foregroundStyle(.secondary)
                }
                Spacer()
                Button { showingAdd = true } label: {
                    Image(systemName: "plus")
                }
                .buttonStyle(.plain)
                .help("Add Password")
            }
            .padding(12)

            HStack(spacing: 6) {
                Image(systemName: "magnifyingglass")
                    .font(.system(size: 10))
                    .foregroundStyle(.secondary)
                TextField("Search passwords", text: $search)
                    .textFieldStyle(.plain)
                    .font(.system(size: 11.5))
            }
            .padding(.horizontal, 9)
            .padding(.vertical, 6)
            .background(Color.primary.opacity(0.06), in: RoundedRectangle(cornerRadius: 8))
            .padding(.horizontal, 12)

            Divider().padding(.top, 10)

            ScrollView {
                LazyVStack(alignment: .leading, spacing: 4) {
                    if !matches.isEmpty {
                        sectionHeader("Saved for this site")
                        ForEach(matches) { credential in
                            credentialRow(credential)
                        }
                    }

                    if !results.isEmpty {
                        sectionHeader(search.isEmpty ? "All Passwords" : "Results")
                        ForEach(results.prefix(30)) { credential in
                            credentialRow(credential)
                        }
                    } else if matches.isEmpty {
                        VStack(spacing: 8) {
                            Image(systemName: "key.slash")
                                .font(.system(size: 22))
                                .foregroundStyle(.secondary)
                            Text("No saved passwords yet")
                                .font(.system(size: 12, weight: .medium))
                            Text("Import an Apple Passwords CSV or add a login manually.")
                                .font(.system(size: 10.5))
                                .foregroundStyle(.secondary)
                                .multilineTextAlignment(.center)
                        }
                        .frame(maxWidth: .infinity)
                        .padding(.vertical, 28)
                    }
                }
                .padding(.horizontal, 10)
                .padding(.bottom, 8)
            }

            if let message = vault.lastMessage {
                Text(message)
                    .font(.system(size: 10))
                    .foregroundStyle(.secondary)
                    .padding(.horizontal, 12)
                    .padding(.bottom, 6)
            }

            Divider()

            HStack(spacing: 12) {
                Button {
                    captureCurrentLogin()
                } label: {
                    Label("Save Login", systemImage: "square.and.arrow.down")
                }
                Button {
                    vault.openApplePasswords()
                } label: {
                    Label("Passwords App", systemImage: "key")
                }
                Spacer()
                Button {
                    browser.showPasswordManager = true
                    dismiss()
                } label: {
                    Label("Manage", systemImage: "slider.horizontal.3")
                }
            }
            .font(.system(size: 10.5))
            .buttonStyle(.plain)
            .padding(.horizontal, 12)
            .padding(.vertical, 9)
        }
        .frame(width: 350, height: 440)
        .sheet(isPresented: $showingAdd) {
            CredentialEditorView(credential: Credential(domain: host, username: "", password: ""), isNew: true)
                .environmentObject(vault)
        }
        .sheet(item: $draft) { credential in
            CredentialEditorView(credential: credential, isNew: true)
                .environmentObject(vault)
        }
    }

    private func sectionHeader(_ title: String) -> some View {
        Text(title.uppercased())
            .font(.system(size: 9, weight: .semibold))
            .foregroundStyle(.secondary)
            .padding(.horizontal, 5)
            .padding(.top, 8)
            .padding(.bottom, 2)
    }

    private func credentialRow(_ credential: Credential) -> some View {
        Button {
            webStore.fill(credential, in: browser.selectedTabID)
            dismiss()
        } label: {
            HStack(spacing: 8) {
                Image(systemName: "person.crop.circle.fill")
                    .font(.system(size: 18))
                    .foregroundStyle(Color.accentColor.opacity(0.8))
                VStack(alignment: .leading, spacing: 1) {
                    Text(credential.displayTitle)
                        .font(.system(size: 11.5, weight: .medium))
                        .lineLimit(1)
                    Text(credential.username.isEmpty ? credential.domain : credential.username)
                        .font(.system(size: 10))
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                }
                Spacer()
                Image(systemName: "arrow.up.right")
                    .font(.system(size: 9, weight: .semibold))
                    .foregroundStyle(.secondary)
            }
            .padding(.horizontal, 7)
            .padding(.vertical, 6)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
    }

    private func captureCurrentLogin() {
        Task {
            if let login = await webStore.captureLogin(in: browser.selectedTabID) {
                draft = Credential(title: login.title, domain: login.host, username: login.username, password: login.password)
            } else {
                vault.lastMessage = "No password field with a value was found on this page."
            }
        }
    }
}

struct PasswordManagerView: View {
    @EnvironmentObject private var browser: BrowserModel
    @EnvironmentObject private var vault: PasswordVault
    @Environment(\.dismiss) private var dismiss

    @State private var search = ""
    @State private var selection: UUID?
    @State private var showingAdd = false
    @State private var editing: Credential?
    @State private var revealPassword = false
    @State private var showDeleteConfirmation = false
    @State private var alertMessage: String?
    @State private var showExportConfirmation = false

    private var filtered: [Credential] { vault.allCredentials(matching: search) }
    private var selected: Credential? { vault.credentials.first { $0.id == selection } }

    var body: some View {
        VStack(spacing: 0) {
            HStack(spacing: 9) {
                Image(systemName: "key.fill")
                    .foregroundStyle(.yellow)
                VStack(alignment: .leading, spacing: 1) {
                    Text("Sling Passwords")
                        .font(.system(size: 15, weight: .semibold))
                    Text("Encrypted in your macOS Keychain")
                        .font(.system(size: 10.5))
                        .foregroundStyle(.secondary)
                }
                Spacer()
                Button { showingAdd = true } label: { Label("Add", systemImage: "plus") }
                Button { importCSV() } label: { Label("Import Apple Passwords", systemImage: "square.and.arrow.down") }
                Button { showExportConfirmation = true } label: { Label("Export", systemImage: "square.and.arrow.up") }
                Button { vault.openApplePasswords() } label: { Label("Passwords App", systemImage: "key") }
                Button { dismiss() } label: { Image(systemName: "xmark.circle.fill") }
                    .buttonStyle(.plain)
                    .foregroundStyle(.secondary)
            }
            .buttonStyle(.bordered)
            .controlSize(.small)
            .padding(14)

            Divider()

            HStack(spacing: 6) {
                Image(systemName: "magnifyingglass")
                    .foregroundStyle(.secondary)
                TextField("Search passwords", text: $search)
                    .textFieldStyle(.plain)
                Text("\(vault.credentials.count) saved")
                    .font(.system(size: 10))
                    .foregroundStyle(.secondary)
            }
            .padding(.horizontal, 12)
            .padding(.vertical, 7)
            .background(Color.primary.opacity(0.05), in: RoundedRectangle(cornerRadius: 9))
            .padding(12)

            HSplitView {
                List(filtered, selection: $selection) { credential in
                    HStack(spacing: 8) {
                        Image(systemName: "person.crop.circle.fill")
                            .foregroundStyle(Color.accentColor.opacity(0.8))
                        VStack(alignment: .leading, spacing: 1) {
                            Text(credential.displayTitle).lineLimit(1)
                            Text(credential.username.isEmpty ? credential.domain : credential.username)
                                .font(.caption)
                                .foregroundStyle(.secondary)
                                .lineLimit(1)
                        }
                    }
                    .tag(credential.id)
                }
                .frame(minWidth: 250, idealWidth: 280)

                Group {
                    if let credential = selected {
                        detail(for: credential)
                    } else {
                        ContentUnavailableView("Select a Password", systemImage: "key", description: Text("Choose a login to view or edit it."))
                    }
                }
                .frame(minWidth: 360)
            }

            Divider()

            HStack(alignment: .top, spacing: 7) {
                Image(systemName: "info.circle")
                    .foregroundStyle(.secondary)
                Text("Apple Passwords doesn't expose Safari's password store to third-party browsers on macOS. Export your logins from the Passwords app (File > Export All Passwords to File), then import the CSV here. Passkeys still work natively through WebKit.")
                    .font(.system(size: 10))
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
            .padding(12)
        }
        .frame(width: 820, height: 580)
        .sheet(isPresented: $showingAdd) {
            CredentialEditorView(credential: Credential(domain: "", username: "", password: ""), isNew: true)
                .environmentObject(vault)
        }
        .sheet(item: $editing) { credential in
            CredentialEditorView(credential: credential, isNew: false)
                .environmentObject(vault)
        }
        .alert("Sling Passwords", isPresented: Binding(
            get: { alertMessage != nil },
            set: { if !$0 { alertMessage = nil } }
        )) {
            Button("OK") { alertMessage = nil }
        } message: {
            Text(alertMessage ?? "")
        }
        .confirmationDialog("Delete this password?", isPresented: $showDeleteConfirmation) {
            Button("Delete", role: .destructive) {
                if let selected { vault.delete(selected) }
                selection = nil
            }
            Button("Cancel", role: .cancel) {}
        }
        .confirmationDialog("Export passwords as plain text?", isPresented: $showExportConfirmation) {
            Button("Export CSV") { exportCSV() }
            Button("Cancel", role: .cancel) {}
        } message: {
            Text("The exported CSV is not encrypted. Delete it after importing it into another password manager.")
        }
    }

    private func detail(for credential: Credential) -> some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 14) {
                HStack(spacing: 10) {
                    Image(systemName: "person.crop.circle.fill")
                        .font(.system(size: 34))
                        .foregroundStyle(Color.accentColor.opacity(0.8))
                    VStack(alignment: .leading, spacing: 2) {
                        Text(credential.displayTitle)
                            .font(.system(size: 17, weight: .semibold))
                        Text(credential.domain)
                            .font(.system(size: 11))
                            .foregroundStyle(.secondary)
                    }
                    Spacer()
                }

                detailRow("Website", credential.domain)
                detailRow("Username", credential.username)
                HStack {
                    Text("Password")
                        .font(.system(size: 10.5, weight: .medium))
                        .foregroundStyle(.secondary)
                        .frame(width: 76, alignment: .leading)
                    Text(revealPassword ? credential.password : String(repeating: "•", count: min(credential.password.count, 18)))
                        .font(.system(size: 12, design: .monospaced))
                        .textSelection(.enabled)
                    Spacer()
                    Button { revealPassword.toggle() } label: {
                        Image(systemName: revealPassword ? "eye.slash" : "eye")
                    }
                    .buttonStyle(.plain)
                    Button { copy(credential.password) } label: {
                        Image(systemName: "doc.on.doc")
                    }
                    .buttonStyle(.plain)
                }

                if !credential.notes.isEmpty {
                    VStack(alignment: .leading, spacing: 4) {
                        Text("Notes")
                            .font(.system(size: 10.5, weight: .medium))
                            .foregroundStyle(.secondary)
                        Text(credential.notes)
                            .font(.system(size: 11.5))
                            .textSelection(.enabled)
                    }
                }

                if !credential.otpAuth.isEmpty {
                    detailRow("One-Time Password", credential.otpAuth)
                }

                HStack {
                    Button { editing = credential } label: { Label("Edit", systemImage: "pencil") }
                    Button(role: .destructive) { showDeleteConfirmation = true } label: { Label("Delete", systemImage: "trash") }
                    Spacer()
                    Text("Updated \(credential.updatedAt.formatted(date: .abbreviated, time: .shortened))")
                        .font(.system(size: 9.5))
                        .foregroundStyle(.secondary)
                }
                .buttonStyle(.bordered)
                .controlSize(.small)
            }
            .padding(18)
        }
    }

    private func detailRow(_ label: String, _ value: String) -> some View {
        HStack(alignment: .top) {
            Text(label)
                .font(.system(size: 10.5, weight: .medium))
                .foregroundStyle(.secondary)
                .frame(width: 76, alignment: .leading)
            Text(value.isEmpty ? "—" : value)
                .font(.system(size: 12))
                .textSelection(.enabled)
            Spacer()
        }
    }

    private func copy(_ value: String) {
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(value, forType: .string)
    }

    private func importCSV() {
        let panel = NSOpenPanel()
        panel.canChooseFiles = true
        panel.canChooseDirectories = false
        panel.allowedContentTypes = [.commaSeparatedText, .plainText]
        panel.message = "Choose the CSV exported from Apple Passwords."
        panel.begin { response in
            guard response == .OK, let url = panel.url else { return }
            Task { @MainActor in
                do {
                    let count = try vault.importApplePasswordsCSV(from: url)
                    alertMessage = "Imported \(count) passwords."
                } catch {
                    alertMessage = error.localizedDescription
                }
            }
        }
    }

    private func exportCSV() {
        let panel = NSSavePanel()
        panel.allowedContentTypes = [.commaSeparatedText]
        panel.nameFieldStringValue = "Sling Passwords.csv"
        panel.begin { response in
            guard response == .OK, let url = panel.url else { return }
            Task { @MainActor in
                do {
                    try vault.exportCSV().write(to: url, atomically: true, encoding: .utf8)
                    alertMessage = "Exported passwords. Delete the CSV when you are done."
                } catch {
                    alertMessage = error.localizedDescription
                }
            }
        }
    }
}

struct CredentialEditorView: View {
    @Environment(\.dismiss) private var dismiss
    @EnvironmentObject private var vault: PasswordVault

    @State private var credential: Credential
    @State private var revealPassword = false
    let isNew: Bool

    init(credential: Credential, isNew: Bool) {
        _credential = State(initialValue: credential)
        self.isNew = isNew
    }

    var body: some View {
        VStack(spacing: 0) {
            HStack {
                Text(isNew ? "Add Password" : "Edit Password")
                    .font(.system(size: 15, weight: .semibold))
                Spacer()
                Button { dismiss() } label: { Image(systemName: "xmark.circle.fill") }
                    .buttonStyle(.plain)
                    .foregroundStyle(.secondary)
            }
            .padding(14)
            Divider()

            Form {
                Section("Website") {
                    TextField("Name", text: $credential.title)
                    TextField("Website (example.com)", text: $credential.domain)
                }
                Section("Credentials") {
                    TextField("Username", text: $credential.username)
                    HStack {
                        if revealPassword {
                            TextField("Password", text: $credential.password)
                        } else {
                            SecureField("Password", text: $credential.password)
                        }
                        Button { revealPassword.toggle() } label: {
                            Image(systemName: revealPassword ? "eye.slash" : "eye")
                        }
                        .buttonStyle(.plain)
                    }
                }
                Section("Notes") {
                    TextField("Notes", text: $credential.notes, axis: .vertical)
                        .lineLimit(3...6)
                    TextField("OTPAuth URL (optional)", text: $credential.otpAuth)
                }
            }
            .formStyle(.grouped)

            Divider()
            HStack {
                Button("Cancel") { dismiss() }
                Spacer()
                Button("Save") {
                    var saved = credential
                    saved.domain = PasswordVault.domain(from: saved.domain) ?? PasswordVault.normalizedHost(saved.domain)
                    vault.upsert(saved)
                    dismiss()
                }
                .keyboardShortcut(.defaultAction)
                .disabled(credential.domain.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty || credential.password.isEmpty)
            }
            .padding(14)
        }
        .frame(width: 460, height: 470)
    }
}

struct SaveLoginSheet: View {
    @Environment(\.dismiss) private var dismiss
    @EnvironmentObject private var vault: PasswordVault
    let login: CapturedLogin

    @State private var title: String
    @State private var domain: String
    @State private var username: String
    @State private var password: String
    @State private var notes = ""

    init(login: CapturedLogin) {
        self.login = login
        _title = State(initialValue: login.title)
        _domain = State(initialValue: login.host)
        _username = State(initialValue: login.username)
        _password = State(initialValue: login.password)
    }

    var body: some View {
        VStack(spacing: 0) {
            HStack(spacing: 9) {
                Image(systemName: "key.fill").foregroundStyle(.yellow)
                VStack(alignment: .leading, spacing: 1) {
                    Text("Save this login?")
                        .font(.system(size: 15, weight: .semibold))
                    Text("Sling will store it in your macOS Keychain.")
                        .font(.system(size: 10.5))
                        .foregroundStyle(.secondary)
                }
                Spacer()
            }
            .padding(14)
            Divider()

            Form {
                TextField("Name", text: $title)
                TextField("Website", text: $domain)
                TextField("Username", text: $username)
                SecureField("Password", text: $password)
                TextField("Notes", text: $notes)
            }
            .formStyle(.grouped)

            Divider()
            HStack {
                Button("Not Now") { dismiss() }
                Spacer()
                Button("Save Password") {
                    let normalized = PasswordVault.domain(from: domain) ?? PasswordVault.normalizedHost(domain)
                    vault.upsert(Credential(title: title, domain: normalized, username: username, password: password, notes: notes))
                    dismiss()
                }
                .keyboardShortcut(.defaultAction)
                .disabled(domain.isEmpty || password.isEmpty)
            }
            .padding(14)
        }
        .frame(width: 440, height: 380)
    }
}
