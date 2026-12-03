// BuilderUI+Library.swift — craft files: launch / save / save-as / overwrite flow, the start chooser shown on
// entering the builder (New / Load / Continue) and the saved-rocket list (load, rename, delete).
// Depends on: GameEngine builder save / library API (CraftLibrary, CraftSave v1), BuilderUI alert state.
// Moved verbatim from BuilderUI.swift (organize pass); no behaviour change. Looks come from UI/Theme.

import SwiftUI
import UIKit

extension BuilderUI {

    // MARK: launch / save / load

    func launchTapped() {
        if let p = b.launchProblem {
            // was a silently disabled button: say why instead
            engine.builderEdit { $0.say(p) }
            tool = .stages
            return
        }
        if b.preflight?.ok == true { engine.builderLaunch() } else { preflightShown = true }
    }

    func saveTapped() {
        if b.hasSaveFile {
            engine.builderSave(as: nil)
        } else {
            saveAsMode = false
            nameDraft = b.craftName
            askName = true
        }
    }

    func trySave(_ name: String) {
        let n = CraftStore.clean(name)
        nameDraft = n
        if engine.builder.saveWouldOverwrite(n) {
            confirmOverwrite = true
        } else {
            engine.builderSave(as: n)
        }
    }

    func openLibrary() {
        library = engine.builderLibrary()
        showLibrary = true
    }

    // MARK: start chooser (entering the builder)

    var startCard: some View {
        ModalCard(dismiss: { engine.builderContinue() }) {
            VStack(alignment: .leading, spacing: 6 * s) {
                CardTitle(text: "Mega Bay")
                Text("What are we building?").font(Theme.title(12 * s)).foregroundColor(Theme.ink)
                HStack(spacing: 6 * s) {
                    startOption("New rocket", "Start from an empty build stand", "doc.badge.plus") { engine.builderStartNew() }
                    startOption("Load saved rocket", "Your designs and the TSR preset", "folder") {
                        engine.builderContinue()
                        openLibrary()
                    }
                }
                if b.partCount > 0 {
                    Button {
                        Haptics.tap()
                        engine.builderContinue()
                    } label: {
                        HStack(spacing: 5 * s) {
                            Image(systemName: "arrow.uturn.forward").font(Theme.icon(10 * s, .light))
                            Text("Continue “\(b.craftName)”").font(Theme.label(9 * s)).lineLimit(1)
                            Text("\(b.partCount) parts").font(Theme.number(8 * s)).foregroundColor(Theme.inkSoft)
                            Spacer(minLength: 0)
                            if b.unsaved { Text("unsaved").font(Theme.label(7 * s)).foregroundColor(Theme.warn) }
                        }
                        .foregroundColor(Theme.ink)
                        .padding(.horizontal, 8 * s).frame(height: 30 * s)
                        .background(RoundedRectangle(cornerRadius: Theme.tileRadius * s).fill(Theme.cardStrong))
                        .frame(minHeight: Theme.minTap).contentShape(Rectangle())
                    }
                    .buttonStyle(BouncyStyle())
                }
            }
            .frame(width: min(330 * s, size.width - 40))
        }
    }

    private func startOption(_ title: String, _ sub: String, _ symbol: String, _ action: @escaping () -> Void) -> some View {
        Button {
            Haptics.tap()
            action()
        } label: {
            VStack(alignment: .leading, spacing: 3 * s) {
                Image(systemName: symbol).font(Theme.icon(18 * s, .light)).foregroundColor(Theme.accent)
                Text(title).font(Theme.title(10.5 * s)).foregroundColor(Theme.ink).lineLimit(1).minimumScaleFactor(0.7)
                Text(sub).font(Theme.body(7.5 * s)).foregroundColor(Theme.inkSoft).lineLimit(2)
            }
            .padding(8 * s)
            .frame(maxWidth: .infinity, minHeight: 78 * s, alignment: .topLeading)
            .background(RoundedRectangle(cornerRadius: Theme.tileRadius * s).fill(Theme.cardStrong)
                .overlay(RoundedRectangle(cornerRadius: Theme.tileRadius * s).strokeBorder(Theme.cardStroke, lineWidth: 1)))
            .contentShape(Rectangle())
        }
        .buttonStyle(BouncyStyle())
    }

    // MARK: load list

    private static let dateFmt: DateFormatter = {
        let f = DateFormatter()
        f.dateStyle = .short
        f.timeStyle = .short
        return f
    }()

    var libraryCard: some View {
        ModalCard(dismiss: { showLibrary = false }) {
            VStack(alignment: .leading, spacing: 5 * s) {
                HStack {
                    CardTitle(text: "Load rocket")
                    Spacer()
                    SmallIconButton(symbol: "xmark") { showLibrary = false }
                }
                ScrollView(.vertical, showsIndicators: false) {
                    VStack(spacing: 3 * s) {
                        ForEach(library) { e in libraryRow(e) }
                    }
                }
                .frame(maxHeight: max(size.height - 120 * s, 120))
            }
            .frame(width: min(380 * s, size.width - 40))
        }
    }

    private func libraryRow(_ e: CraftEntry) -> some View {
        HStack(spacing: 4 * s) {
            Button {
                Haptics.tap()
                showLibrary = false
                engine.builderLoad(key: e.id)
            } label: {
                HStack(spacing: 6 * s) {
                    Image(systemName: e.builtIn ? "star" : "doc").font(Theme.icon(11 * s, .light))
                        .foregroundColor(e.builtIn ? Theme.warn : Theme.accent).frame(width: 16 * s)
                    VStack(alignment: .leading, spacing: 0) {
                        HStack(spacing: 4 * s) {
                            Text(e.name).font(Theme.title(9.5 * s)).foregroundColor(Theme.ink).lineLimit(1)
                            if e.builtIn { Text("PRESET").font(Theme.label(6 * s)).tracking(0.8).foregroundColor(Theme.warn) }
                        }
                        Text(String(format: "%d parts · %@ · Δv %@", e.partCount, GameSettings.mass(e.massKg), GameSettings.deltaV(e.deltaV))
                             + (e.date.map { " · " + BuilderUI.dateFmt.string(from: $0) } ?? ""))
                            .font(Theme.number(7 * s)).foregroundColor(Theme.inkSoft).lineLimit(1).minimumScaleFactor(0.7)
                    }
                    Spacer(minLength: 0)
                }
                .frame(minHeight: Theme.minTap)
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            if !e.builtIn {
                SmallIconButton(symbol: "pencil") { renameDraft = e.name; renameKey = e.id }
            }
            SmallIconButton(symbol: "plus.square.on.square") {
                if let n = engine.builderDuplicateSaved(key: e.id) { engine.builderEdit { $0.say("Copied as “\(n)”") } }
                library = engine.builderLibrary()
            }
            if !e.builtIn {
                SmallIconButton(symbol: "trash", tint: Theme.danger) { deleteKey = e.id }
            }
        }
        .padding(.horizontal, 6 * s)
        .background(RoundedRectangle(cornerRadius: Theme.tileRadius * s).fill(Theme.cardStrong))
    }
}
