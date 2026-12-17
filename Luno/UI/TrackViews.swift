import SwiftUI

struct ImportButton: View {
    @EnvironmentObject private var model: AppModel
    var body: some View {
        Button { model.showImporter = true } label: { Label("Імпортувати з «Файлів»", systemImage: "plus") }
            .disabled(model.importing != nil)
    }
}

struct SettingsButton: View {
    @EnvironmentObject private var model: AppModel
    var body: some View {
        Button { model.showSettings = true } label: {
            Label("Налаштування", systemImage: "slider.horizontal.3")
        }
    }
}

struct SourceLine: View {
    let item: Track
    var body: some View {
        HStack(spacing: 5) {
            Text(item.artist).foregroundStyle(.secondary)
            if item.source != item.artist {
                Text("·").foregroundStyle(.secondary)
                Text(item.source).foregroundStyle(.tint).layoutPriority(1)
            }
            if item.local {
                Image(systemName: "arrow.down.circle.fill").foregroundStyle(.secondary)
                    .accessibilityLabel("На iPhone")
            }
        }
        .font(.caption.weight(.medium))
        .lineLimit(1)
    }
}

struct TrackHeart: View {
    @EnvironmentObject private var model: AppModel
    @Environment(\.accessibilityReduceMotion) private var reduced
    @State private var touched = false
    let item: Track
    var size: CGFloat = 18
    var activeColor: Color = .accentColor
    var inactiveColor: Color = .primary.opacity(0.7)

    var body: some View {
        let liked = model.library.likes.contains(item.id)
        Button {
            model.like(item)
            touched.toggle()
        } label: {
            Image(systemName: liked ? "checkmark.circle.fill" : "plus.circle")
                .font(.system(size: size, weight: .semibold))
                .foregroundStyle(liked ? activeColor : inactiveColor)
                .symbolEffect(.bounce, value: reduced ? false : touched)
                .frame(width: 44, height: 44)
                .contentShape(Rectangle())
        }
        .sensoryFeedback(.selection, trigger: touched)
        .buttonStyle(.plain)
        .accessibilityLabel(liked ? "Прибрати з улюблених" : "До улюблених")
        .accessibilityValue(item.title)
    }
}

struct AddToPlaylistButton: View {
    let item: Track
    @State private var selection: Track?

    var body: some View {
        Button { selection = item } label: {
            Image(systemName: "text.badge.plus")
                .font(.system(size: 19, weight: .medium))
                .frame(width: 44, height: 44).contentShape(Rectangle())
        }
        .accessibilityLabel("Додати до плейлиста")
        .buttonStyle(.plain)
        .sheet(item: $selection) { PlaylistPicker(item: $0).lunoAccent() }
    }
}

private struct PlaylistPicker: View {
    let item: Track
    @EnvironmentObject private var model: AppModel
    @Environment(\.dismiss) private var dismiss
    @State private var name = ""
    @State private var creating = false
    @State private var latest: UUID?
    @FocusState private var naming: Bool

    private var trimmed: String { name.trimmingCharacters(in: .whitespacesAndNewlines) }

    var body: some View {
        NavigationStack {
            List {
                Section {
                    HStack(spacing: 12) {
                        Cover(item: item).frame(width: 54, height: 54)
                        VStack(alignment: .leading, spacing: 4) {
                            Text(item.title).font(.headline).lineLimit(2)
                            SourceLine(item: item)
                        }
                    }
                    .accessibilityElement(children: .combine)
                }
                Section {
                    if creating || model.library.playlists.isEmpty {
                        HStack {
                            TextField("Назва плейлиста", text: $name)
                                .focused($naming)
                                .submitLabel(.done).onSubmit { create() }
                            Button("Створити", action: create)
                                .buttonStyle(.borderless)
                                .disabled(trimmed.isEmpty)
                        }
                    } else {
                        Button { creating = true; naming = true } label: {
                            Label("Новий плейлист", systemImage: "plus.circle.fill")
                        }
                    }
                    ForEach(model.library.playlists) { list in
                        let added = list.tracks.contains(item.id)
                        Button {
                            model.add(item, to: list.id)
                            latest = list.id
                        } label: {
                            HStack(spacing: 12) {
                                if let first = list.tracks.first, let song = model.library.tracks[first] {
                                    Cover(item: song, radius: 7).frame(width: 42, height: 42)
                                } else {
                                    PlainSleeve(symbol:"music.note.list").frame(width: 42, height: 42)
                                        .clipShape(RoundedRectangle(cornerRadius: 7))
                                }
                                Text(list.name).font(.body.weight(.medium)).lineLimit(2)
                                Spacer()
                                Image(systemName: added ? "checkmark.circle.fill" : "plus.circle")
                                    .font(.title2).foregroundStyle(added ? Color.accentColor : Color.secondary)
                            }
                            .contentShape(Rectangle())
                        }
                        .buttonStyle(.plain)
                        .disabled(added)
                        .accessibilityValue(added ? "Уже додано" : "Додати")
                    }
                }
            }
            .scrollDismissesKeyboard(.immediately)
            .navigationTitle("Додати до плейлиста")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar { Button("Готово") { dismiss() } }
            .sensoryFeedback(.success, trigger: latest)
        }
        .presentationDetents([.medium, .large])
        .presentationDragIndicator(.visible)
    }

    private func create() {
        guard !trimmed.isEmpty else { return }
        model.addPlaylist(trimmed, with: item)
        latest = model.library.playlists.last?.id
        naming = false
        creating = false
        name = ""
    }
}

struct TrackRow: View {
    @EnvironmentObject private var model: AppModel
    @Environment(\.dynamicTypeSize) private var dynamicSize
    let track: Track
    let collection: [Track]
    var occurrence: Int? = nil
    private var item: Track { model.resolved(track) }
    var body: some View {
        let playing = item.id == model.current?.id
        let layout = dynamicSize.isAccessibilitySize ? AnyLayout(VStackLayout(alignment: .leading, spacing: 0)) :
                                                      AnyLayout(HStackLayout(spacing: 0))
        layout {
            Button { model.play(item, among: collection, at: occurrence) } label: {
                HStack(spacing: 12) {
                    Cover(item: item, radius: 9).frame(width: 52, height: 52)
                        .overlay {
                            if playing {
                                RoundedRectangle(cornerRadius: 9)
                                    .fill(.black.opacity(0.50))
                                    .overlay { Image(systemName: "waveform").foregroundStyle(.white) }
                            } else if model.downloading.contains(item.id) {
                                ProgressView().tint(.white).padding(5).background(.black.opacity(0.6), in: Circle())
                            }
                        }
                    VStack(alignment: .leading, spacing: 5) {
                        Text(item.title)
                            .font(.body.weight(.semibold))
                            .foregroundStyle(playing ? Color.accentColor : Color.primary)
                            .lineLimit(dynamicSize.isAccessibilitySize ? 3 : 1)
                        SourceLine(item: item)
                    }
                    Spacer(minLength: 0)
                }
                .contentShape(Rectangle()).opacity(model.playable(item) ? 1 : 0.55)
            }
            .buttonStyle(.plain)
            .accessibilityHint("Відтворити трек")
            HStack(spacing: 0) {
                if item.networkSource && !item.local && item.canDownload && model.playable(item) {
                    Button { model.download(item) } label: {
                        Image(systemName:"arrow.down.circle").font(.title3).frame(width:40,height:44)
                    }.disabled(model.downloading.contains(item.id)).accessibilityLabel("Завантажити оригінал")
                }
                TrackHeart(item: item)
                TrackMenu(item: item)
            }
        }
        .padding(.vertical, 4)
    }
}

struct TrackMenu: View {
    @EnvironmentObject private var model: AppModel
    let item: Track
    @State private var adding: Track?
    @State private var removal: Track?

    var body: some View {
        Menu {
            Button { adding = item } label: { Label("Додати до плейлиста", systemImage: "text.badge.plus") }
            let liked = model.library.likes.contains(item.id)
            Button { model.like(item) } label: {
                Label(liked ? "Прибрати з улюблених" : "До улюблених", systemImage: liked ? "minus.circle" : "plus.circle")
            }
            Divider()
            Button { model.enqueue(item, next: true) } label: {
                Label("Відтворити далі", systemImage: "text.insert")
            }
            Button { model.enqueue(item, next: false) } label: {
                Label("У кінець черги", systemImage: "text.append")
            }
            if let url = item.webURL, url.scheme == "https" {
                Link(destination: url) { Label("Відкрити в \(item.source)", systemImage: "arrow.up.right.square") }
                ShareLink(item: url) { Label("Поділитися посиланням", systemImage: "square.and.arrow.up") }
            }
            Divider()
            if model.downloading.contains(item.id) {
                Button("Скасувати завантаження", role: .destructive) { model.cancelDownload(item.id) }
            } else {
                if item.networkSource && !item.local {
                    if item.canDownload && model.playable(item) {
                        Button { model.download(item) } label: { Label("Завантажити оригінал", systemImage: "arrow.down.circle") }
                    } else {
                        Text(item.isPublicStream ? "Автор не дозволив завантаження" : "Завантаження недоступне")
                    }
                }
                if model.library.order.contains(item.id) {
                    Button(role: .destructive) { removal = item } label: { Label("Вилучити…", systemImage: "trash") }
                }
            }
        } label: {
            Image(systemName: "ellipsis").font(.body.bold()).frame(width: 44, height: 44)
                .contentShape(Rectangle()).foregroundStyle(Color.primary.opacity(0.76))
        }
        .accessibilityLabel("Дії з треком \(item.title)")
        .buttonStyle(.borderless)
        .sheet(item: $adding) { PlaylistPicker(item: $0).lunoAccent() }
        .confirmationDialog("Вилучити «\(removal?.title ?? "")»?", isPresented: Binding(
            get: { removal != nil }, set: { if !$0 { removal = nil } }
        ), titleVisibility: .visible, presenting: removal) { song in
            if song.networkSource && song.local {
                Button("Лише офлайн-копію", role: .destructive) { model.remove(song, onlyCopy: true) }
            }
            Button("З медіатеки й плейлистів", role: .destructive) { model.remove(song, onlyCopy: false) }
            Button("Скасувати", role: .cancel) {}
        } message: { _ in Text("Оригінал у «Файлах» або на сервері залишиться.") }
    }
}

struct TrackList: View {
    let items: [Track]
    var body: some View {
        LazyVStack(spacing: 5) {
            ForEach(Array(items.enumerated()), id: \.offset) { index, item in
                TrackRow(track: item, collection: items, occurrence: index)
            }
        }
    }
}

struct RowHeading: View {
    let title: String
    var count: Int? = nil
    var body: some View {
        HStack(alignment: .firstTextBaseline) {
            Text(title).font(.title3.bold())
            if let count { Text("\(count)").font(.subheadline.monospacedDigit()).foregroundStyle(.secondary) }
            Spacer()
        }
    }
}

struct OfflineHint: View {
    @EnvironmentObject private var model: AppModel
    var body: some View {
        if !model.online {
            HStack(spacing: 10) {
                Image(systemName: "wifi.slash").foregroundStyle(.tint)
                VStack(alignment: .leading, spacing: 2) {
                    Text(model.library.offline ? "Офлайн-режим" : "Немає з’єднання")
                        .font(.subheadline.weight(.semibold))
                    Text(model.connected ? "Пошук у мережі вимкнено" : "Доступні треки на iPhone")
                        .font(.caption).foregroundStyle(.secondary)
                }
                Spacer(minLength: 0)
                if model.library.offline {
                    Button("Увімкнути онлайн") { model.setOffline(false) }
                        .buttonStyle(.bordered)
                        .buttonBorderShape(.capsule)
                        .font(.footnote.bold())
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
            .padding(12)
            .background(.tint.opacity(0.10), in: RoundedRectangle(cornerRadius: 16))
        }
    }
}

struct SaveCollection: View {
    @EnvironmentObject private var model: AppModel
    let items: [Track]
    @State private var confirm = false
    var body: some View {
        let eligible = model.downloadCandidates(items)
        if !eligible.isEmpty {
            Button { confirm = true } label: {
                Image(systemName:"arrow.down.circle").font(.title2).frame(width:44,height:44)
            }.disabled(model.batch != nil)
                .accessibilityLabel("Завантажити доступні оригінали · \(eligible.count)")
                .confirmationDialog("Завантажити оригінали на iPhone?",isPresented:$confirm,titleVisibility:.visible) {
                    Button("Завантажити · \(eligible.count)") { model.startBatch(eligible) }
                    Button("Скасувати",role:.cancel) {}
                } message: {
                    Text("Лише дозволені записи без повторів. Завантаження може використати багато трафіку й місця. Залиш Luno відкритою до завершення.")
                }
        }
    }
}
