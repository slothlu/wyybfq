import SwiftUI

@MainActor
struct PlaylistView: View {
    let api: NeteaseAPIClient
    let account: NeteaseAccount
    let play: (NeteaseTrack, [NeteaseTrack]) -> Void
    @State private var playlists: [NeteasePlaylist] = []
    @State private var recommendations: [NeteaseTrack] = []
    @State private var playlistError: String?
    @State private var recommendationError: String?
    @State private var loading = true

    var body: some View {
        NavigationStack {
            List {
                Section {
                    VStack(alignment: .leading, spacing: 9) {
                        Text("音乐库")
                            .font(.system(.largeTitle, design: .rounded, weight: .bold))
                        Text(account.nickname)
                            .font(.subheadline)
                            .foregroundStyle(.secondary)
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(.vertical, 14)
                    .padding(.horizontal, 8)
                    .accessibilityAddTraits(.isHeader)
                    .listRowBackground(Color.clear)
                    .listRowSeparator(.hidden)
                }

                Section("每日推荐") {
                    if loading && recommendations.isEmpty {
                        ProgressView("正在获取推荐")
                    } else if let recommendationError {
                        Text(recommendationError).foregroundStyle(.secondary)
                    } else if recommendations.isEmpty {
                        Text("今日暂无推荐。").foregroundStyle(.secondary)
                    } else {
                        NavigationLink {
                            TrackListScreen(title: "每日推荐", tracks: recommendations, play: play)
                        } label: {
                            Label("全部 \(recommendations.count) 首", systemImage: "sparkles")
                        }
                        ForEach(Array(recommendations.prefix(4))) { track in
                            TrackRow(track: track) { play(track, recommendations) }
                        }
                    }
                }

                Section("我的歌单") {
                    if loading && playlists.isEmpty {
                        ProgressView("正在获取歌单")
                    } else if let playlistError {
                        Text(playlistError).foregroundStyle(.secondary)
                    } else if playlists.isEmpty {
                        Text("暂无歌单。").foregroundStyle(.secondary)
                    } else {
                        ForEach(playlists) { playlist in
                            NavigationLink {
                                PlaylistDetailView(api: api, playlist: playlist, play: play)
                            } label: {
                                HStack(spacing: 13) {
                                    Image(systemName: "music.note.list")
                                        .font(.system(size: 17, weight: .semibold))
                                        .foregroundStyle(CloudTheme.accent)
                                        .frame(width: 42, height: 42)
                                        .background(CloudTheme.accent.opacity(0.12), in: RoundedRectangle(cornerRadius: 10))
                                    VStack(alignment: .leading, spacing: 4) {
                                        Text(playlist.name).lineLimit(1)
                                        if let count = playlist.trackCount {
                                            Text("\(count) 首").font(.caption).foregroundStyle(.secondary)
                                        }
                                    }
                                }
                            }
                        }
                    }
                }
            }
            .listStyle(.insetGrouped)
            .scrollContentBackground(.hidden)
            .background(CloudTheme.canvas)
            .toolbar(.hidden, for: .navigationBar)
            .task(id: account.id) { await reload() }
            .refreshable { await reload() }
        }
    }

    private func reload() async {
        loading = true
        playlistError = nil
        recommendationError = nil
        async let saved = api.playlists(userID: account.id)
        async let daily = api.dailyRecommendations()
        do {
            let result = try await saved
            try Task.checkCancellation()
            playlists = result
        } catch {
            if !Task.isCancelled { playlistError = error.localizedDescription }
        }
        do {
            let result = try await daily
            try Task.checkCancellation()
            recommendations = result
        } catch {
            if !Task.isCancelled { recommendationError = error.localizedDescription }
        }
        if !Task.isCancelled { loading = false }
    }
}

@MainActor
private struct PlaylistDetailView: View {
    let api: NeteaseAPIClient
    let playlist: NeteasePlaylist
    let play: (NeteaseTrack, [NeteaseTrack]) -> Void
    @State private var tracks: [NeteaseTrack] = []
    @State private var loading = true
    @State private var message: String?

    var body: some View {
        TrackListScreen(title: playlist.name, tracks: tracks, loading: loading, message: message, play: play)
            .task(id: playlist.id) { await reload() }
            .refreshable { await reload() }
    }

    private func reload() async {
        loading = true
        message = nil
        do {
            let result = try await api.tracks(playlistID: playlist.id)
            try Task.checkCancellation()
            tracks = result
        } catch {
            if !Task.isCancelled { message = error.localizedDescription }
        }
        if !Task.isCancelled { loading = false }
    }
}

@MainActor
private struct TrackListScreen: View {
    let title: String
    let tracks: [NeteaseTrack]
    var loading = false
    var message: String?
    let play: (NeteaseTrack, [NeteaseTrack]) -> Void

    var body: some View {
        List {
            if loading { ProgressView("正在加载") }
            if let message { Text(message).foregroundStyle(.secondary) }
            if !loading, message == nil, tracks.isEmpty {
                Text("没有可显示的歌曲。").foregroundStyle(.secondary)
            }
            ForEach(tracks) { track in TrackRow(track: track) { play(track, tracks) } }
        }
        .listStyle(.insetGrouped)
        .scrollContentBackground(.hidden)
        .background(CloudTheme.canvas)
        .navigationTitle(title)
        .navigationBarTitleDisplayMode(.inline)
        .toolbar(.visible, for: .navigationBar)
    }
}

struct TrackRow: View {
    let track: NeteaseTrack
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            HStack(spacing: 12) {
                TrackCover(hue: track.coverHue, size: 42)
                VStack(alignment: .leading, spacing: 4) {
                    Text(track.name).font(.body.weight(.medium)).lineLimit(1)
                    Text(track.artistName).font(.caption).foregroundStyle(.secondary).lineLimit(1)
                }
                Spacer(minLength: 8)
                Image(systemName: "play.fill")
                    .font(.system(size: 13, weight: .semibold))
                    .foregroundStyle(CloudTheme.accent)
                    .accessibilityHidden(true)
            }
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityHint("播放歌曲")
    }
}
