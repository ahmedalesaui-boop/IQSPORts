import SwiftUI
import UniformTypeIdentifiers

struct ContentView: View {
    @EnvironmentObject private var store: PlaylistStore
    @State private var showingImporter = false
    @State private var showingURLPrompt = false
    @State private var playlistURL = ""
    @State private var fullScreen = false

    var body: some View {
        NavigationStack {
            VStack(spacing: 0) {
                playerSection
                HStack(spacing: 10) {
                    Button {
                        showingURLPrompt = true
                    } label: {
                        Label("إضافة رابط", systemImage: "link")
                            .frame(maxWidth: .infinity)
                    }
                    .buttonStyle(.borderedProminent)

                    Button {
                        showingImporter = true
                    } label: {
                        Label("استيراد ملف", systemImage: "doc")
                            .frame(maxWidth: .infinity)
                    }
                    .buttonStyle(.bordered)
                }
                .padding()

                HStack {
                    Text("القنوات")
                        .font(.headline)
                    Spacer()
                    Text("\(store.channels.count) قناة")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
                .padding(.horizontal)

                if store.channels.isEmpty {
                    ContentUnavailableView(
                        "لا توجد قائمة تشغيل",
                        systemImage: "tv",
                        description: Text("أضف رابط M3U أو استورد ملفاً من جهازك.")
                    )
                    .frame(maxHeight: .infinity)
                } else {
                    List(store.filteredChannels) { channel in
                        Button {
                            store.selectedChannel = channel
                        } label: {
                            HStack(spacing: 12) {
                                Image(systemName: "play.tv")
                                    .font(.title3)
                                    .foregroundStyle(.tint)
                                    .frame(width: 34, height: 34)
                                    .background(.white.opacity(0.08), in: RoundedRectangle(cornerRadius: 9))
                                VStack(alignment: .leading, spacing: 3) {
                                    Text(channel.name)
                                        .foregroundStyle(.primary)
                                    if let group = channel.group, !group.isEmpty {
                                        Text(group)
                                            .font(.caption)
                                            .foregroundStyle(.secondary)
                                    }
                                }
                                Spacer()
                                if store.selectedChannel == channel {
                                    Image(systemName: "waveform")
                                        .foregroundStyle(.tint)
                                }
                            }
                        }
                        .listRowBackground(Color.white.opacity(0.035))
                    }
                    .listStyle(.plain)
                    .searchable(text: $store.searchText, prompt: "ابحث عن قناة")
                }
            }
            .background(Color(red: 0.035, green: 0.045, blue: 0.08))
            .navigationTitle("IPTV Player")
            .toolbar {
                ToolbarItem(placement: .topBarTrailing) {
                    Button {
                        fullScreen = true
                    } label: {
                        Image(systemName: "arrow.up.left.and.arrow.down.right")
                    }
                    .disabled(store.selectedChannel == nil)
                }
            }
            .fileImporter(
                isPresented: $showingImporter,
                allowedContentTypes: [.plainText, .data],
                allowsMultipleSelection: false
            ) { result in
                switch result {
                case .success(let urls):
                    guard let url = urls.first else { return }
                    Task { await store.loadPlaylist(from: url) }
                case .failure(let error):
                    store.errorMessage = error.localizedDescription
                }
            }
            .alert("إضافة قائمة M3U", isPresented: $showingURLPrompt) {
                TextField("https://example.com/list.m3u", text: $playlistURL)
                    .textInputAutocapitalization(.never)
                    .autocorrectionDisabled()
                Button("تحميل") {
                    let value = playlistURL
                    Task { await store.loadPlaylist(from: value) }
                }
                Button("إلغاء", role: .cancel) {}
            } message: {
                Text("ألصق رابط قائمة M3U أو M3U8 تملك حق استخدامها.")
            }
            .alert("تنبيه", isPresented: Binding(
                get: { store.errorMessage != nil },
                set: { if !$0 { store.errorMessage = nil } }
            )) {
                Button("حسناً", role: .cancel) { store.errorMessage = nil }
            } message: {
                Text(store.errorMessage ?? "")
            }
            .fullScreenCover(isPresented: $fullScreen) {
                if let channel = store.selectedChannel {
                    FullPlayerScreen(channel: channel)
                }
            }
        }
        .environment(\.layoutDirection, .rightToLeft)
    }

    @ViewBuilder
    private var playerSection: some View {
        if let channel = store.selectedChannel {
            VStack(alignment: .leading, spacing: 8) {
                VLCPlayerView(url: channel.streamURL)
                    .frame(height: 220)
                    .clipShape(RoundedRectangle(cornerRadius: 14))
                Text(channel.name)
                    .font(.headline)
                    .padding(.horizontal, 2)
            }
            .padding(.horizontal)
            .padding(.top, 8)
        } else {
            ZStack {
                Color.black
                VStack(spacing: 8) {
                    Image(systemName: "play.rectangle")
                        .font(.system(size: 38))
                    Text("مشغل IPTV")
                        .font(.headline)
                }
                .foregroundStyle(.white.opacity(0.65))
            }
            .frame(height: 220)
            .clipShape(RoundedRectangle(cornerRadius: 14))
            .padding(.horizontal)
            .padding(.top, 8)
        }
    }
}

private struct FullPlayerScreen: View {
    let channel: Channel
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        ZStack(alignment: .topTrailing) {
            Color.black.ignoresSafeArea()
            VLCPlayerView(url: channel.streamURL)
                .ignoresSafeArea()
            Button {
                dismiss()
            } label: {
                Image(systemName: "xmark")
                    .font(.headline)
                    .padding(12)
                    .background(.ultraThinMaterial, in: Circle())
            }
            .padding()
        }
        .statusBarHidden()
    }
}
