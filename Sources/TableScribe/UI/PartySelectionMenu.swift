import SwiftUI

struct PartySelectionMenu<Item: Identifiable>: View {
    struct Group: Identifiable {
        let id: String
        let name: String?
        let items: [Item]
    }

    let selectedID: Item.ID?
    let availableHeight: CGFloat
    let showsSearch: Bool
    let searchPrompt: String
    let noResults: String
    let rowSymbol: String
    let itemName: KeyPath<Item, String>
    let matching: (String) -> [Group]
    let select: (Item) -> Void
    let actionTitle: String
    let actionSymbol: String
    let action: () -> Void
    let dismiss: () -> Void

    @State private var query = ""
    @State private var highlight: Item.ID?
    @FocusState private var searchFocused: Bool
    @FocusState private var listFocused: Bool
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    private let muted = Color(hex: 0xbfc6bf)
    private let background = Color(hex: 0x2c312e)

    var body: some View {
        let groups = matching(query)
        let items = groups.flatMap(\.items)
        let ids = items.map(\.id)
        ScrollViewReader { reader in
            VStack(spacing: 0) {
                if showsSearch {
                    searchBar.padding(.bottom, 3)
                }
                optionList(groups, itemCount: items.count)
                if !showsSearch {
                    if !items.isEmpty { separator.frame(height: 7) }
                    Button(action: action) {
                        Label(actionTitle, systemImage: actionSymbol)
                            .padding(.horizontal, 10)
                            .frame(maxWidth: .infinity, minHeight: 22, alignment: .leading)
                            .contentShape(Rectangle())
                    }
                    .buttonStyle(PartyMenuButtonStyle())
                }
            }
            .padding(6)
            .foregroundStyle(Color(hex: 0xf3f4ed))
            .font(.system(size: 13))
            .background(background, in: RoundedRectangle(cornerRadius: 13))
            .overlay { RoundedRectangle(cornerRadius: 13).strokeBorder(.white.opacity(0.21)) }
            .shadow(color: .black.opacity(0.48), radius: 12, y: 7)
            .onAppear {
                if showsSearch { searchFocused = true } else { listFocused = true }
                if let selectedID, let index = ids.firstIndex(of: selectedID), index > 1 {
                    reader.scrollTo(selectedID, anchor: .center)
                }
            }
            .onChange(of: query) {
                highlight = nil
                if let first = ids.first { reader.scrollTo(first, anchor: .bottom) }
            }
            .onKeyPress(.escape) { dismiss(); return .handled }
            .onKeyPress(keys: [.upArrow, .downArrow]) { press in
                guard !ids.isEmpty else { return .handled }
                let down = press.key == .downArrow
                let current = highlight.flatMap { ids.firstIndex(of: $0) } ?? (down ? -1 : 0)
                let next = ids[(current + (down ? 1 : -1) + ids.count) % ids.count]
                highlight = next
                reader.scrollTo(next, anchor: .center)
                return .handled
            }
            .onKeyPress(.return) { chooseHighlightedOrFirst(items); return .handled }
            .onSubmit { chooseHighlightedOrFirst(items) }
        }
        .transition(reduceMotion ? .identity : .opacity.combined(with: .offset(y: -3)))
    }

    private func optionList(_ groups: [Group], itemCount: Int) -> some View {
        let headerCount = groups.compactMap(\.name).count
        let headerHeight = headerCount * 18 + max(0, headerCount - 1) * 5
        let contentHeight = groups.isEmpty ? 38 : headerHeight + itemCount * 22
        let limit = min(129, max(64, availableHeight - (showsSearch ? 43 : 41)))
        return ScrollView {
            LazyVStack(spacing: 0, pinnedViews: [.sectionHeaders]) {
                if groups.isEmpty {
                    Text(noResults)
                        .font(.system(size: 12)).foregroundStyle(muted)
                        .frame(maxWidth: .infinity, minHeight: 38)
                }
                ForEach(groups) { group in
                    Section {
                        ForEach(group.items) { item in
                            row(item, groupName: group.name).id(item.id)
                        }
                    } header: {
                        if let name = group.name {
                            VStack(spacing: 0) {
                                if group.id != groups.first?.id { separator.frame(height: 5) }
                                Text(name)
                                    .font(.system(size: 11, weight: .semibold))
                                    .foregroundStyle(muted)
                                    .lineLimit(1)
                                    .padding(.horizontal, 10)
                                    .frame(maxWidth: .infinity, minHeight: 18, alignment: .leading)
                                    .help(name)
                            }
                            .background(background)
                        }
                    }
                }
            }
        }
        .frame(height: min(limit, CGFloat(contentHeight)))
        .scrollBounceBehavior(.basedOnSize)
        .focusable(!showsSearch)
        .focusEffectDisabled()
        .focused($listFocused)
    }

    private func chooseHighlightedOrFirst(_ items: [Item]) {
        if let item = items.first(where: { $0.id == highlight }) ?? items.first {
            select(item)
        } else if !showsSearch {
            action()
        }
    }

    private var separator: some View {
        Color.white.opacity(0.14).frame(height: 1).padding(.horizontal, 6)
    }

    private var searchBar: some View {
        HStack(spacing: 7) {
            Image(systemName: "magnifyingglass").foregroundStyle(muted)
            TextField(searchPrompt, text: $query)
                .textFieldStyle(.plain)
                .focused($searchFocused)
            if !query.isEmpty {
                Button { query = ""; searchFocused = true } label: {
                    Image(systemName: "xmark").font(.system(size: 11, weight: .semibold))
                }
                .help("Очистить поиск")
            }
            Button(action: action) { Image(systemName: actionSymbol) }
                .accessibilityLabel(actionTitle)
                .help(actionTitle)
        }
        .buttonStyle(.plain)
        .padding(.horizontal, 8)
        .frame(height: 28)
        .background(Color(hex: 0x1e2523), in: RoundedRectangle(cornerRadius: 7))
        .overlay {
            RoundedRectangle(cornerRadius: 7)
                .strokeBorder(Color(hex: searchFocused ? 0x9bbca7 : 0x859b8c))
        }
    }

    private func row(_ item: Item, groupName: String?) -> some View {
        let name = item[keyPath: itemName]
        let selected = item.id == selectedID
        return Button { select(item) } label: {
            HStack(spacing: 9) {
                Image(systemName: rowSymbol).font(.system(size: 11)).foregroundStyle(muted)
                    .frame(width: 15)
                Text(name).lineLimit(1).fontWeight(selected ? .semibold : .regular)
                Spacer(minLength: 0)
                if selected {
                    Image(systemName: "checkmark").font(.system(size: 11, weight: .semibold))
                        .foregroundStyle(Color(hex: 0xb4e3c4))
                }
            }
            .padding(.horizontal, 10)
            .frame(height: 22)
            .contentShape(Rectangle())
        }
        .buttonStyle(PartyMenuButtonStyle(highlighted: highlight == item.id))
        .onHover { if $0 { highlight = nil } }
        .help(groupName.map { "\($0) › \(name)" } ?? name)
        .accessibilityLabel(groupName.map { "\($0), \(name)" } ?? name)
        .accessibilityAddTraits(selected ? .isSelected : [])
    }
}

private struct PartyMenuButtonStyle: ButtonStyle {
    var highlighted = false
    @State private var hovered = false

    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .background {
                RoundedRectangle(cornerRadius: 6)
                    .fill(configuration.isPressed ? Color(hex: 0x34503e)
                          : hovered || highlighted ? Color(hex: 0x436854) : .clear)
            }
            .onHover { hovered = $0 }
    }
}
