import SwiftUI

/// One choice in a `SearchablePicker`: a model or a voice.
struct SearchableChoice: Identifiable, Equatable {
    let id: String
    let title: String
    var detail = ""
    var tag: String?

    /// Every query word must appear in the title, the id, the detail or the tag.
    func matches(_ query: String) -> Bool {
        let haystack = [title, id, detail, tag ?? ""].joined(separator: " ")
        return query.split(whereSeparator: \.isWhitespace).allSatisfy {
            haystack.localizedCaseInsensitiveContains($0)
        }
    }

    static func filter(_ choices: [SearchableChoice], query: String) -> [SearchableChoice] {
        let trimmed = query.trimmingCharacters(in: .whitespacesAndNewlines)
        return trimmed.isEmpty ? choices : choices.filter { $0.matches(trimmed) }
    }

    static func models(_ models: [SpeechModel], provider: DictationProvider) -> [SearchableChoice] {
        models.map { SearchableChoice(id: $0.id, title: $0.label, detail: $0.priceLabel, tag: provider.liveTag) }
    }

    static func speechModels(_ models: [SpeechModel]) -> [SearchableChoice] {
        models.map { SearchableChoice(id: $0.id, title: $0.label, detail: $0.priceLabel, tag: $0.lowLatency ? "fast" : nil) }
    }

    static func voices(_ voices: [SpeechVoice]) -> [SearchableChoice] {
        voices.map { SearchableChoice(id: $0.id, title: $0.displayName, detail: $0.character ?? "") }
    }
}

/// A dropdown button that opens a fixed-size popover with a search field and
/// a scrolling list. A long native menu grows past the screen from the
/// bottom-anchored panel and traps scrolling; this list never changes size.
struct SearchablePicker: View {
    static let popoverSize = CGSize(width: 330, height: 300)

    let label: String
    let prompt: String
    let choices: [SearchableChoice]
    @Binding var selection: String
    var width: CGFloat = 220
    @State private var open = false

    private var current: SearchableChoice? { choices.first { $0.id == selection } }

    var body: some View {
        Button { open.toggle() } label: {
            HStack(spacing: 6) {
                Text(current?.title ?? selection)
                    .lineLimit(1)
                    .truncationMode(.tail)
                    .foregroundStyle(Color(nsColor: Theme.text))
                if let detail = current?.detail, !detail.isEmpty {
                    Text(detail)
                        .lineLimit(1)
                        .fixedSize()
                        .foregroundStyle(Color(nsColor: Theme.text3))
                }
                Spacer(minLength: 0)
                Image(systemName: "chevron.up.chevron.down")
                    .font(.system(size: 8, weight: .semibold))
                    .foregroundStyle(Color(nsColor: Theme.text2))
            }
            .font(.system(size: 11))
            .padding(.horizontal, 8)
            .frame(height: 22)
            .background(RoundedRectangle(cornerRadius: 6).fill(Color(nsColor: Theme.cardHover)))
            .overlay(RoundedRectangle(cornerRadius: 6).strokeBorder(Color(nsColor: Theme.borderHover)))
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .frame(maxWidth: width)
        .accessibilityLabel(label)
        .accessibilityValue(current?.title ?? selection)
        .popover(isPresented: $open, arrowEdge: .bottom) {
            SearchablePickerList(prompt: prompt, choices: choices, selection: selection) { picked in
                selection = picked
                open = false
            }
        }
    }
}

struct SearchablePickerList: View {
    let prompt: String
    let choices: [SearchableChoice]
    let selection: String
    let onPick: (String) -> Void
    @State private var query: String
    @FocusState private var searching: Bool

    init(prompt: String, choices: [SearchableChoice], selection: String, query: String = "",
         onPick: @escaping (String) -> Void) {
        self.prompt = prompt
        self.choices = choices
        self.selection = selection
        self.onPick = onPick
        _query = State(initialValue: query)
    }

    private var shown: [SearchableChoice] { SearchableChoice.filter(choices, query: query) }

    var body: some View {
        VStack(spacing: 0) {
            HStack(spacing: 6) {
                Image(systemName: "magnifyingglass").foregroundStyle(Color(nsColor: Theme.text3))
                TextField(prompt, text: $query)
                    .textFieldStyle(.plain)
                    .focused($searching)
                    .onSubmit {
                        // Return with nothing typed keeps the current choice.
                        guard !query.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty, let first = shown.first else { return }
                        onPick(first.id)
                    }
                if !query.isEmpty {
                    Button { query = "" } label: {
                        Image(systemName: "xmark.circle.fill").foregroundStyle(Color(nsColor: Theme.text3))
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel("Clear search")
                }
            }
            .font(.system(size: 12))
            .padding(.horizontal, 10)
            .frame(height: 34)
            Divider()
            ScrollViewReader { proxy in
                ScrollView(.vertical, showsIndicators: true) {
                    LazyVStack(spacing: 1) {
                        ForEach(shown) { choice in
                            SearchablePickerRow(choice: choice, selected: choice.id == selection) { onPick(choice.id) }
                                .id(choice.id)
                        }
                        if shown.isEmpty {
                            Text("No match for “\(query)”")
                                .font(.system(size: 11))
                                .foregroundStyle(Color(nsColor: Theme.text3))
                                .padding(.top, 24)
                        }
                    }
                    .padding(6)
                }
                .onAppear { proxy.scrollTo(selection, anchor: .center) }
            }
            .frame(maxHeight: .infinity)
            HStack {
                Text(shown.count == choices.count ? "\(choices.count) choices" : "\(shown.count) of \(choices.count)")
                Spacer()
            }
            .font(.system(size: 10))
            .foregroundStyle(Color(nsColor: Theme.text3))
            .padding(.horizontal, 10)
            .frame(height: 22)
        }
        .frame(width: SearchablePicker.popoverSize.width, height: SearchablePicker.popoverSize.height)
        .background(Color(nsColor: Theme.bgLighter))
        .preferredColorScheme(.dark)
        .onAppear { searching = true }
    }
}

private struct SearchablePickerRow: View {
    let choice: SearchableChoice
    let selected: Bool
    let onPick: () -> Void
    @State private var hover = false

    var body: some View {
        Button(action: onPick) {
            HStack(spacing: 8) {
                VStack(alignment: .leading, spacing: 2) {
                    Text(choice.title)
                        .font(.system(size: 12, weight: selected ? .semibold : .regular))
                        .foregroundStyle(Color(nsColor: Theme.text))
                        .lineLimit(2)
                        .fixedSize(horizontal: false, vertical: true)
                    HStack(spacing: 6) {
                        if !choice.detail.isEmpty {
                            Text(choice.detail).foregroundStyle(Color(nsColor: Theme.text3))
                        }
                        if let tag = choice.tag {
                            Text(tag)
                                .font(.system(size: 9, weight: .semibold))
                                .foregroundStyle(Color(nsColor: Theme.accent))
                                .padding(.horizontal, 5)
                                .padding(.vertical, 1)
                                .background(Capsule().fill(Color(nsColor: Theme.accentGlow)))
                        }
                    }
                    .font(.system(size: 10))
                }
                Spacer(minLength: 4)
                if selected {
                    Image(systemName: "checkmark")
                        .font(.system(size: 10, weight: .bold))
                        .foregroundStyle(Color(nsColor: Theme.accent))
                }
            }
            .padding(.horizontal, 8)
            .padding(.vertical, 5)
            .background(RoundedRectangle(cornerRadius: 6)
                .fill(Color(nsColor: hover ? Theme.cardHover : selected ? Theme.card : .clear)))
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .onHover { hover = $0 }
        .accessibilityLabel(choice.title)
        .accessibilityValue(selected ? "selected" : "")
    }
}
