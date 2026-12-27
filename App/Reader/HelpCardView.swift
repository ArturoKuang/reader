import AppKit
import ReaderCore
import SwiftUI

/// What the card needs from the window around it.
struct HelpCardActions {
    var more: () -> Void = {}
    var light: (Int?) -> Void = { _ in }
    var showSource: (String) -> Void = { _ in }
    var openNote: (EarlierNote) -> Void = { _ in }
    var resized: (CGFloat) -> Void = { _ in }
}

/// Help with one passage. It starts as the smallest offer, and grows only when the reader asks.
struct HelpCardView: View {
    @ObservedObject var model: PassageHelpModel
    var actions: HelpCardActions
    /// Beside the page a red line leads to the card. Under the passage the card carries the red edge itself.
    var beside: Bool
    @State private var hovering = false
    @State private var askHeight: CGFloat = 28
    @State private var wordsHeight: CGFloat = 66
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        ScrollView(.vertical) {
            content
                .font(.system(size: 14))
                .lineSpacing(3)
                .foregroundStyle(Color(nsColor: HelpInk.text))
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(insets)
                .onGeometryChange(for: CGFloat.self) { $0.size.height } action: { actions.resized($0) }
        }
        .scrollBounceBehavior(.basedOnSize)
        .overlay(alignment: .leading) {
            if !beside, model.phase == .thinking || model.phase == .answer {
                UnevenRoundedRectangle(bottomTrailingRadius: 2, topTrailingRadius: 2)
                    .fill(Color(nsColor: HelpInk.tutor)).frame(width: 3).padding(.vertical, 15)
            }
        }
        .overlay(alignment: .topTrailing) {
            if model.phase == .thinking || model.phase == .answer { closeButton }
        }
        .onHover { hovering = $0 }
        .animation(reduceMotion ? nil : .timingCurve(0.2, 0.8, 0.2, 1, duration: 0.3), value: model.pieces.count)
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier(AccessibilityID.helpCard)
        .accessibilityLabel("Help with this passage")
    }

    private var insets: EdgeInsets {
        model.phase == .offer && model.gloss == nil
            ? EdgeInsets(top: 6, leading: 6, bottom: 6, trailing: 6)
            : EdgeInsets(top: 14, leading: 15, bottom: 12, trailing: 15)
    }

    private var closeButton: some View {
        Button { model.close() } label: {
            Image(systemName: "xmark").font(.system(size: 11, weight: .semibold)).frame(width: 26, height: 26)
        }
        .buttonStyle(HelpQuietButtonStyle(padded: false))
        .padding(7)
        .opacity(hovering ? 1 : 0.001)
        .help("Close (Esc)")
        .accessibilityLabel("Close")
        .accessibilityIdentifier(AccessibilityID.helpCloseButton)
    }

    @ViewBuilder private var content: some View {
        switch model.phase {
        case .offer: offer
        case .thinking: thinking
        case .answer: answer
        case .writing: writing
        }
    }

    // MARK: - Before anything is asked

    private var offer: some View {
        VStack(alignment: .leading, spacing: 6) {
            if let gloss = model.gloss { glossText(gloss).padding(.bottom, 4) }
            ForEach(model.related) { found in
                Button { model.peeking = found } label: { RelatedNoteRow(found: found, here: model.fingerprint) }
                    .buttonStyle(.plain)
                    .accessibilityIdentifier(AccessibilityID.helpRelatedNote)
                    .popover(isPresented: Binding(get: { model.peeking?.id == found.id }, set: { if !$0 { model.peeking = nil } }), arrowEdge: .leading) {
                        NotePeek(found: found, here: model.fingerprint) {
                            model.peeking = nil
                            actions.openNote(found.note)
                        }
                    }
            }
            HStack(spacing: 6) {
                Button { model.start() } label: {
                    HStack(spacing: 8) {
                        Text(model.offerTitle)
                        Text("↩").opacity(0.55).accessibilityHidden(true)
                    }
                }
                .buttonStyle(HelpPrimaryButtonStyle())
                .accessibilityIdentifier(AccessibilityID.helpStartButton)
                Spacer(minLength: 0)
                Button(action: actions.more) {
                    Image(systemName: "ellipsis").font(.system(size: 14, weight: .medium)).frame(width: 32, height: 32)
                }
                .buttonStyle(HelpQuietButtonStyle(padded: false))
                .help("Highlight, write a note, listen, copy")
                .accessibilityLabel("More")
                .accessibilityIdentifier(AccessibilityID.helpMoreButton)
            }
        }
    }

    // MARK: - Asking

    private var thinking: some View {
        VStack(alignment: .leading, spacing: 10) {
            if let gloss = model.gloss { glossText(gloss) }
            HStack(alignment: .center, spacing: 12) {
                TutorRibbon(size: model.gloss == nil ? 28 : 16)
                Text(model.thinkingTitle).foregroundStyle(Color(nsColor: HelpInk.muted))
            }
            .frame(minHeight: model.gloss == nil ? 40 : 24)
        }
        .padding(.trailing, 20)
        .accessibilityElement(children: .combine)
    }

    private func glossText(_ gloss: PassageHelpModel.Gloss) -> some View {
        VStack(alignment: .leading, spacing: 3) {
            if gloss.meaning.isEmpty {
                Text(model.term).fontWeight(.semibold)
            } else {
                (Text(model.term).fontWeight(.semibold) + Text(": ") + Text(gloss.meaning))
            }
            if !gloss.here.isEmpty { Text(gloss.here).foregroundStyle(Color(nsColor: HelpInk.muted)) }
        }
        .textSelection(.enabled)
        .fixedSize(horizontal: false, vertical: true)
        .padding(.trailing, 20)
    }

    private var answer: some View {
        VStack(alignment: .leading, spacing: 0) {
            VStack(alignment: .leading, spacing: model.size == .argument ? 0 : 5) {
                if model.size == .word {
                    if let gloss = model.gloss { glossText(gloss) } else if model.failure == nil { Text("No meaning found for “\(model.term)”.") }
                }
                ForEach(model.pieces) { piece in
                    HelpPieceRow(piece: piece, step: model.size == .argument ? piece.id + 1 : nil) { inside in
                        actions.light(inside ? piece.id : nil)
                    }
                    .transition(reduceMotion ? .opacity : .opacity.combined(with: .offset(y: 6)))
                }
            }
            .accessibilityElement(children: .contain)
            .accessibilityIdentifier(AccessibilityID.helpAnswer)
            if let failure = model.failure { problem(failure, retry: model.start) }
            ForEach(model.turns) { turn in exchange(turn) }
            if model.asking { askBox.padding(.top, 11) }
            HStack(spacing: 6) {
                if model.size == .word {
                    if model.gloss.map({ !$0.meaning.isEmpty || !$0.here.isEmpty }) == true {
                        Button("Keep meaning") { model.keepMeaning() }
                            .buttonStyle(HelpPrimaryButtonStyle())
                            .accessibilityIdentifier(AccessibilityID.helpKeepMeaningButton)
                    }
                } else {
                    Button("In my words") { model.write() }
                        .buttonStyle(HelpPrimaryButtonStyle())
                        .accessibilityIdentifier(AccessibilityID.helpWriteButton)
                }
                if model.canOfferAnotherWay {
                    Button("Another way") { model.anotherWay() }
                        .buttonStyle(HelpQuietButtonStyle())
                        .accessibilityIdentifier(AccessibilityID.helpAnotherWayButton)
                }
                if !model.asking {
                    Button("Ask") { model.asking = true }
                        .buttonStyle(HelpQuietButtonStyle())
                        .accessibilityIdentifier(AccessibilityID.helpAskButton)
                }
            }
            .disabled(model.isWaiting)
            .padding(.top, 12)
        }
    }

    private func problem(_ failure: AIErrorDiagnostic, retry: (() -> Void)?) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            Text(failure.headline).fontWeight(.medium)
            if !failure.recoveryHint.isEmpty { Text(failure.recoveryHint).foregroundStyle(Color(nsColor: HelpInk.muted)) }
            HStack(spacing: 6) {
                if let retry {
                    Button("Try again", action: retry).buttonStyle(HelpQuietButtonStyle()).accessibilityIdentifier(AccessibilityID.helpRetryButton)
                }
                if failure.needsSettings {
                    Button("Open Settings") { NSApp.sendAction(#selector(AppDelegate.showSettings(_:)), to: nil, from: nil) }
                        .buttonStyle(HelpQuietButtonStyle())
                }
            }
            .padding(.leading, -10)
        }
        .font(.system(size: 13))
        .fixedSize(horizontal: false, vertical: true)
        .padding(.top, model.gloss == nil && model.pieces.isEmpty ? 0 : 10)
        .padding(.trailing, 20)
    }

    private func exchange(_ turn: PassageHelpModel.Turn) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            Divider().overlay(Color(nsColor: HelpInk.line)).padding(.vertical, 8)
            if let question = turn.question { Text(question).fontWeight(.semibold) }
            if let answer = turn.answer {
                Text(answer.text).textSelection(.enabled)
                if answer.beyond {
                    Text("Beyond this book")
                        .font(.system(size: 12)).foregroundStyle(Color(nsColor: HelpInk.muted))
                        .padding(.horizontal, 6).padding(.vertical, 1)
                        .overlay(RoundedRectangle(cornerRadius: 5).strokeBorder(Color(nsColor: HelpInk.muted), style: StrokeStyle(lineWidth: 1, dash: [3, 2])))
                }
                if let source = answer.source {
                    Button("Show the line") { actions.showSource(source) }
                        .buttonStyle(.plain)
                        .font(.system(size: 13)).underline()
                        .foregroundStyle(Color(nsColor: HelpInk.tutor))
                        .help("“\(source)”")
                        .accessibilityIdentifier(AccessibilityID.helpShowLineButton)
                }
            } else if let failure = turn.failure {
                problem(failure, retry: nil)
            } else {
                HStack(spacing: 10) {
                    TutorRibbon(size: 16)
                    Text("Thinking").font(.system(size: 13)).foregroundStyle(Color(nsColor: HelpInk.muted))
                }
                .frame(minHeight: 26)
            }
        }
        .fixedSize(horizontal: false, vertical: true)
    }

    private var askBox: some View {
        HStack(alignment: .bottom, spacing: 6) {
            AskComposerTextView(
                text: $model.draft, placeholder: "Ask about this", focusToken: 1, history: [],
                onSubmit: { model.sendQuestion() }, onEscape: { model.asking = false }, measuredHeight: $askHeight,
                identifier: .helpAskField, label: "Ask about this passage", fontSize: 14,
                textColor: HelpInk.text, placeholderColor: HelpInk.muted, focusesOnAppear: true
            )
            .frame(height: askHeight)
            Button { model.sendQuestion() } label: {
                Image(systemName: "arrow.up").font(.system(size: 13, weight: .semibold))
                    .foregroundStyle(Color(nsColor: HelpInk.buttonText))
                    .frame(width: 28, height: 28)
                    .background(Color(nsColor: HelpInk.button), in: RoundedRectangle(cornerRadius: 7))
            }
            .buttonStyle(.plain)
            .disabled(!model.draft.contains { !$0.isWhitespace })
            .accessibilityLabel("Send")
            .accessibilityIdentifier(AccessibilityID.helpAskSendButton)
        }
        .padding(EdgeInsets(top: 3, leading: 8, bottom: 3, trailing: 3))
        .overlay(RoundedRectangle(cornerRadius: 10).strokeBorder(Color(nsColor: HelpInk.text), lineWidth: 1.2))
    }

    // MARK: - The reader's own words

    private var writing: some View {
        VStack(alignment: .leading, spacing: 0) {
            VStack(alignment: .leading, spacing: 4) {
                TextField("", text: $model.question, prompt: Text("Your question, if you have one").foregroundColor(Color(nsColor: HelpInk.ownMuted)))
                    .textFieldStyle(.plain)
                    .font(.system(size: 13))
                    .foregroundStyle(Color(nsColor: HelpInk.ownMuted))
                    .padding(.horizontal, 5)
                    .accessibilityLabel("Your question")
                    .accessibilityIdentifier(AccessibilityID.helpQuestionField)
                AskComposerTextView(
                    text: $model.words, placeholder: "In your own words", focusToken: 1, history: [],
                    onSubmit: {}, onEscape: { model.back() }, measuredHeight: $wordsHeight, submitsOnReturn: false,
                    identifier: .helpWordsField, label: "In your own words", fontSize: 15,
                    textColor: HelpInk.ownText, placeholderColor: HelpInk.ownMuted, heights: 66...220, focusesOnAppear: true
                )
                .frame(height: wordsHeight)
            }
            .padding(EdgeInsets(top: 10, leading: 8, bottom: 8, trailing: 8))
            .background(Color(nsColor: HelpInk.ownFill), in: RoundedRectangle(cornerRadius: 10))
            .overlay(RoundedRectangle(cornerRadius: 10).strokeBorder(Color(nsColor: HelpInk.ownLine), lineWidth: 2))
            if model.comparing {
                VStack(alignment: .leading, spacing: 2) {
                    Text("The passage says").font(.system(size: 13, weight: .semibold)).padding(.bottom, 1)
                    ForEach(model.pieces) { piece in
                        HelpPieceRow(piece: piece, bullet: true) { inside in actions.light(inside ? piece.id : nil) }
                    }
                }
                .padding(.top, 12)
            }
            HStack(spacing: 6) {
                Button("Keep") { model.keep() }
                    .buttonStyle(HelpPrimaryButtonStyle())
                    .keyboardShortcut(.return, modifiers: .command)
                    .disabled(!model.hasDraftNote)
                    .help("Keep this note (⌘↩)")
                    .accessibilityIdentifier(AccessibilityID.helpKeepButton)
                if !model.pieces.isEmpty {
                    Button("Compare") { model.compare() }
                        .buttonStyle(HelpQuietButtonStyle())
                        .disabled(!model.hasDraftNote || model.comparing)
                        .help("See what the passage says next to your words")
                        .accessibilityIdentifier(AccessibilityID.helpCompareButton)
                }
                Button("Back") { model.back() }
                    .buttonStyle(HelpQuietButtonStyle())
                    .accessibilityIdentifier(AccessibilityID.helpBackButton)
            }
            .padding(.top, 12)
        }
    }
}

/// One of the book's phrases with its plain wording, or one numbered step.
private struct HelpPieceRow: View {
    var piece: HelpPiece
    var step: Int?
    var bullet = false
    var hovered: (Bool) -> Void
    @State private var inside = false

    var body: some View {
        HStack(alignment: .firstTextBaseline, spacing: 10) {
            if let step {
                Text("\(step)")
                    .font(.system(size: 11, weight: .semibold)).foregroundStyle(Color(nsColor: HelpInk.panel))
                    .frame(width: 18, height: 18).background(Color(nsColor: HelpInk.tutor), in: Circle())
            } else if bullet {
                Circle().fill(Color(nsColor: HelpInk.tutor)).frame(width: 5, height: 5).alignmentGuide(.firstTextBaseline) { $0[.bottom] + 3 }
            }
            VStack(alignment: .leading, spacing: 1) {
                if step == nil, !bullet, !piece.quote.isEmpty {
                    Text(piece.quote).font(Paper.serif(13.5, italic: true)).foregroundStyle(Color(nsColor: HelpInk.muted))
                }
                Text(piece.plain)
            }
            .textSelection(.enabled)
        }
        .fixedSize(horizontal: false, vertical: true)
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(.horizontal, 8).padding(.vertical, step == nil ? 4 : 6)
        .background(inside ? Color(nsColor: HelpInk.hover) : .clear, in: RoundedRectangle(cornerRadius: 8))
        .padding(.horizontal, -8)
        .onHover {
            inside = $0
            hovered($0)
        }
        .onDisappear { if inside { hovered(false) } }
        .accessibilityElement(children: .combine)
    }
}

/// One of the reader's earlier notes, with the words that tie it to this passage.
private struct RelatedNoteRow: View {
    var found: RelatedNote
    var here: String
    @State private var inside = false

    var body: some View {
        VStack(alignment: .leading, spacing: 2) {
            NoteWords(note: found.note).lineLimit(3)
            Text(found.reason + " · " + found.note.place(from: here))
                .font(.system(size: 12))
                .foregroundStyle(Color(nsColor: found.note.word == nil ? HelpInk.ownMuted : HelpInk.muted))
                .lineLimit(2)
        }
        .multilineTextAlignment(.leading)
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(.horizontal, 12).padding(.vertical, 9)
        .modifier(OwnWordsSurface(word: found.note.word != nil))
        .brightness(inside ? -0.02 : 0)
        .contentShape(Rectangle())
        .onHover { inside = $0 }
    }
}

private struct NoteWords: View {
    var note: EarlierNote

    var body: some View {
        if let word = note.word {
            Text(word).fontWeight(.semibold) + Text(": ") + Text(note.body)
        } else {
            Text(note.body)
        }
    }
}

/// Notes are yellow. A saved word is white with a yellow outline.
struct OwnWordsSurface: ViewModifier {
    var word: Bool

    func body(content: Content) -> some View {
        let shape = RoundedRectangle(cornerRadius: 8)
        content
            .foregroundStyle(Color(nsColor: word ? HelpInk.text : HelpInk.ownText))
            .background(Color(nsColor: word ? HelpInk.panel : HelpInk.ownFill), in: shape)
            .overlay { if word { shape.strokeBorder(Color(nsColor: HelpInk.ownLine), lineWidth: 1.5) } }
    }
}

/// An earlier note with the passage it came from, before deciding to go there.
private struct NotePeek: View {
    var found: RelatedNote
    var here: String
    var open: () -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text(found.note.bookTitle).font(.system(size: 13, weight: .semibold)).lineLimit(2)
            VStack(alignment: .leading, spacing: 2) {
                if let question = found.note.question {
                    Text(question).font(.system(size: 13)).foregroundStyle(Color(nsColor: HelpInk.ownMuted))
                }
                NoteWords(note: found.note)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(.horizontal, 14).padding(.vertical, 11)
            .modifier(OwnWordsSurface(word: found.note.word != nil))
            if !found.note.quote.isEmpty {
                Text(found.note.quote).font(Paper.serif(15)).lineSpacing(4).lineLimit(8)
                    .foregroundStyle(Color(nsColor: HelpInk.muted))
            }
            Button(found.note.fingerprint == here ? "Go to this line" : "Open the book here", action: open)
                .buttonStyle(HelpPrimaryButtonStyle())
                .accessibilityIdentifier(AccessibilityID.helpOpenNoteButton)
        }
        .font(.system(size: 14))
        .textSelection(.enabled)
        .fixedSize(horizontal: false, vertical: true)
        .padding(16)
        .frame(width: 320)
    }
}

/// The tutor, seen only while it is thinking.
struct TutorRibbon: View {
    var size: CGFloat
    @State private var moving = false
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        let unit = size / 26
        ZStack(alignment: .topLeading) {
            RibbonCloth().fill(Color(nsColor: HelpInk.tutor))
            Group {
                Circle().fill(.white).frame(width: 7.2 * unit, height: 7.2 * unit).position(x: 9 * unit, y: 12 * unit)
                Circle().fill(.white).frame(width: 7.2 * unit, height: 7.2 * unit).position(x: 17 * unit, y: 12 * unit)
            }
            Group {
                Circle().fill(.black.opacity(0.86)).frame(width: 3.2 * unit, height: 3.2 * unit).position(x: 9 * unit, y: 12.4 * unit)
                Circle().fill(.black.opacity(0.86)).frame(width: 3.2 * unit, height: 3.2 * unit).position(x: 17 * unit, y: 12.4 * unit)
            }
            .offset(x: (moving ? 1.6 : -1.5) * unit)
            .animation(reduceMotion ? nil : .easeInOut(duration: 0.8).repeatForever(autoreverses: true), value: moving)
        }
        .frame(width: size, height: 36 * unit)
        .rotationEffect(.degrees(reduceMotion ? 0 : (moving ? 5 : -5)), anchor: .top)
        .animation(reduceMotion ? nil : .easeInOut(duration: 0.65).repeatForever(autoreverses: true), value: moving)
        .onAppear { moving = !reduceMotion }
        .accessibilityHidden(true)
    }
}

private struct RibbonCloth: Shape {
    func path(in rect: CGRect) -> Path {
        let x = rect.width / 26, y = rect.height / 36
        return Path { path in
            path.move(to: CGPoint(x: 3 * x, y: 0))
            path.addLine(to: CGPoint(x: 23 * x, y: 0))
            path.addLine(to: CGPoint(x: 23 * x, y: 34 * y))
            path.addLine(to: CGPoint(x: 13 * x, y: 27 * y))
            path.addLine(to: CGPoint(x: 3 * x, y: 34 * y))
            path.closeSubpath()
        }
    }
}

struct HelpPrimaryButtonStyle: ButtonStyle {
    func makeBody(configuration: Configuration) -> some View { Face(configuration: configuration) }

    private struct Face: View {
        var configuration: Configuration
        @Environment(\.isEnabled) private var enabled
        @State private var inside = false

        var body: some View {
            configuration.label
                .font(.system(size: 14, weight: .medium)).lineLimit(1).fixedSize()
                .foregroundStyle(Color(nsColor: enabled ? HelpInk.buttonText : HelpInk.muted))
                .padding(.horizontal, 14).frame(minHeight: 32)
                .background(Color(nsColor: enabled ? HelpInk.button : HelpInk.line), in: RoundedRectangle(cornerRadius: 9))
                .opacity(inside && enabled ? 0.86 : 1)
                .scaleEffect(configuration.isPressed ? 0.97 : 1)
                .contentShape(Rectangle())
                .onHover { inside = $0 }
        }
    }
}

struct HelpQuietButtonStyle: ButtonStyle {
    var padded = true

    func makeBody(configuration: Configuration) -> some View { Face(configuration: configuration, padded: padded) }

    private struct Face: View {
        var configuration: Configuration
        var padded: Bool
        @Environment(\.isEnabled) private var enabled
        @State private var inside = false

        var body: some View {
            configuration.label
                .font(.system(size: 14)).lineLimit(1).fixedSize()
                .foregroundStyle(Color(nsColor: inside && enabled ? HelpInk.text : HelpInk.muted))
                .padding(.horizontal, padded ? 10 : 0).frame(minHeight: padded ? 32 : 0)
                .background(inside && enabled ? Color(nsColor: HelpInk.hover) : .clear, in: RoundedRectangle(cornerRadius: 9))
                .opacity(enabled ? 1 : 0.6)
                .contentShape(Rectangle())
                .onHover { inside = $0 }
        }
    }
}
