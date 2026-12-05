import SwiftUI
import UniformTypeIdentifiers

struct ContentView: View {
    @EnvironmentObject private var store: PlaylistStore
    @State private var showingImporter = false
    @State private var showingURLPrompt = false
    @State private var showingXtream = false
    @State private var playlistURL = ""
    @State private var fullScreen = false

    var body: some View {
        NavigationStack {
            VStack(spacing: 0) {
                playerSection
                addMenu
                if !store.channels.isEmpty {
                    filterBar
                }
                channelsHeader
                if store.channels.isEmpty {
                    emptyState
                } else {
                    channelList
                }
            }
            .background(Color(red: 0.035, green: 0.045, blue: 0.08))
            .overlay {
                if store.isLoading {
                    ProgressView("جارٍ التحميل...")
                        .padding(24)
                        .background(.ultraThinMaterial, in: RoundedRectangle(cornerRadius: 14))
                }
            }
            .navigationTitle("IPTV Player")
            .toolbar {
                ToolbarItemGroup(placement: .topBarTrailing) {
                    Button {
                        Task { await store.refresh() }
                    } label: {
                        Image(systemName: "arrow.clockwise")
                    }
                    .disabled(!store.canRefresh)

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
                    Task { await store.loadPlaylist(file: url) }
                case .failure(let error):
                    store.errorMessage = error.localizedDescription
                }
            }
            .sheet(isPresented: $showingXtream) {
                XtreamLoginSheet()
                    .environmentObject(store)
            }
            .alert("إضافة قائمة M3U", isPresented: $showingURLPrompt) {
                TextField("https://example.com/list.m3u", text: $playlistURL)
                    .textInputAutocapitalization(.never)
                    .autocorrectionDisabled()
                Button("تحميل") {
                    let value = playlistURL
                    Task { await store.loadPlaylist(address: value) }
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

    // MARK: - الأقسام

    private var addMenu: some View {
        Menu {
            Button {
                showingXtream = true
            } label: {
                Label("دخول بالكود (Xtream)", systemImage: "key")
            }
            Button {
                showingURLPrompt = true
            } label: {
                Label("رابط M3U", systemImage: "link")
            }
            Button {
                showingImporter = true
            } label: {
                Label("ملف من الجهاز", systemImage: "doc")
            }
        } label: {
            Label("إضافة قائمة", systemImage: "plus")
                .frame(maxWidth: .infinity)
        }
        .buttonStyle(.borderedProminent)
        .padding()
    }

    private var filterBar: some View {
        ScrollView(.horizontal, showsIndicators: false) {
            LazyHStack(spacing: 8) {
                chip("الكل", selected: store.selectedGroup == nil && !store.showFavoritesOnly) {
                    store.selectedGroup = nil
                    store.showFavoritesOnly = false
                }
                chip("⭐ المفضلة", selected: store.showFavoritesOnly) {
                    store.selectedGroup = nil
                    store.showFavoritesOnly.toggle()
                }
                ForEach(store.groups, id: \.self) { group in
                    chip(group, selected: store.selectedGroup == group) {
                        store.showFavoritesOnly = false
                        store.selectedGroup = (store.selectedGroup == group) ? nil : group
                    }
                }
            }
            .padding(.horizontal)
        }
        .frame(height: 40)
    }

    private func chip(_ title: String, selected: Bool, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Text(title)
                .font(.subheadline)
                .lineLimit(1)
                .padding(.horizontal, 12)
                .padding(.vertical, 6)
                .background(selected ? Color.accentColor : Color.white.opacity(0.08), in: Capsule())
                .foregroundStyle(selected ? Color.white : Color.primary)
        }
        .buttonStyle(.plain)
    }

    private var channelsHeader: some View {
        HStack {
            Text("القنوات")
                .font(.headline)
            Spacer()
            Text("\(store.filteredChannels.count) قناة")
                .font(.caption)
                .foregroundStyle(.secondary)
        }
        .padding(.horizontal)
        .padding(.vertical, 6)
    }

    private var emptyState: some View {
        ContentUnavailableView(
            "لا توجد قائمة تشغيل",
            systemImage: "tv",
            description: Text("ادخل بالكود، أو أضف رابط M3U، أو استورد ملفاً من جهازك.")
        )
        .frame(maxHeight: .infinity)
    }

    private var channelList: some View {
        List(store.filteredChannels) { channel in
            Button {
                store.selectedChannel = channel
            } label: {
                ChannelRow(
                    channel: channel,
                    isSelected: store.selectedChannel == channel,
                    isFavorite: store.isFavorite(channel)
                )
            }
            .buttonStyle(.plain)
            .swipeActions {
                Button {
                    store.toggleFavorite(channel)
                } label: {
                    Label("مفضلة", systemImage: "star")
                }
                .tint(.yellow)
            }
            .listRowBackground(Color.white.opacity(0.035))
        }
        .listStyle(.plain)
        .searchable(text: $store.searchText, prompt: "ابحث عن قناة")
    }

    @ViewBuilder
    private var playerSection: some View {
        if let channel = store.selectedChannel {
            VStack(alignment: .leading, spacing: 8) {
                VLCPlayerView(url: channel.streamURL)
                    .frame(height: 220)
                    .clipShape(RoundedRectangle(cornerRadius: 14))
                HStack {
                    Text(channel.name)
                        .font(.headline)
                        .lineLimit(1)
                    Spacer()
                    Button {
                        store.toggleFavorite(channel)
                    } label: {
                        Image(systemName: store.isFavorite(channel) ? "star.fill" : "star")
                            .foregroundStyle(.yellow)
                    }
                }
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

// MARK: - شاشة الدخول بالكود

private struct XtreamLoginSheet: View {
    @EnvironmentObject private var store: PlaylistStore
    @Environment(\.dismiss) private var dismiss
    @State private var server = ""
    @State private var username = ""
    @State private var password = ""

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    TextField("http://example.com:8080", text: $server)
                        .keyboardType(.URL)
                        .textInputAutocapitalization(.never)
                        .autocorrectionDisabled()
                    TextField("اسم المستخدم", text: $username)
                        .textInputAutocapitalization(.never)
                        .autocorrectionDisabled()
                    SecureField("كلمة المرور", text: $password)
                } header: {
                    Text("بيانات الاشتراك")
                } footer: {
                    Text("أدخل عنوان السيرفر واسم المستخدم وكلمة المرور كما أعطاك مزوّد الخدمة.")
                }
            }
            .navigationTitle("الدخول بالكود")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("إلغاء") { dismiss() }
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button("دخول") {
                        let s = server
                        let u = username
                        let p = password
                        dismiss()
                        Task { await store.loginXtream(server: s, username: u, password: p) }
                    }
                    .disabled(server.isEmpty || username.isEmpty || password.isEmpty)
                }
            }
        }
        .environment(\.layoutDirection, .rightToLeft)
        .preferredColorScheme(.dark)
    }
}

// MARK: - صف القناة

private struct ChannelRow: View {
    let channel: Channel
    let isSelected: Bool
    let isFavorite: Bool

    var body: some View {
        HStack(spacing: 12) {
            AsyncImage(url: channel.logoURL) { phase in
                if let image = phase.image {
                    image.resizable().scaledToFit()
                } else {
                    Image(systemName: "play.tv")
                        .font(.title3)
                        .foregroundStyle(.tint)
                }
            }
            .frame(width: 38, height: 38)
            .background(.white.opacity(0.08), in: RoundedRectangle(cornerRadius: 9))

            VStack(alignment: .leading, spacing: 3) {
                Text(channel.name)
                    .foregroundStyle(.primary)
                    .lineLimit(1)
                if let group = channel.group, !group.isEmpty {
                    Text(group)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                }
            }
            Spacer()
            if isFavorite {
                Image(systemName: "star.fill")
                    .font(.caption)
                    .foregroundStyle(.yellow)
            }
            if isSelected {
                Image(systemName: "waveform")
                    .foregroundStyle(.tint)
            }
        }
        .contentShape(Rectangle())
    }
}

// MARK: - ملء الشاشة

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
