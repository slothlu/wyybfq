import SwiftUI

@MainActor
struct SearchView: View {
    let api: NeteaseAPIClient
    let play: (NeteaseTrack, [NeteaseTrack]) -> Void
    @State private var query = ""
    @State private var submitted = ""
    @State private var revision = 0
    @State private var songs: [NeteaseTrack] = []
    @State private var message: String?
    @State private var loading = false

    var body: some View {
        NavigationStack {
            List {
                if loading {
                    ProgressView("正在搜索")
                } else if let message {
                    Text(message).foregroundStyle(.secondary)
                    Button("重试") { revision += 1 }
                } else if submitted.isEmpty {
                    Text("输入歌曲名或艺术家，点击搜索。").foregroundStyle(.secondary)
                } else if songs.isEmpty {
                    Text("没有找到匹配的歌曲。").foregroundStyle(.secondary)
                } else {
                    ForEach(songs) { track in TrackRow(track: track) { play(track, songs) } }
                }
            }
            .listStyle(.insetGrouped)
            .scrollContentBackground(.hidden)
            .background(CloudTheme.canvas)
            .navigationTitle("搜索")
            .navigationBarTitleDisplayMode(.inline)
            .searchable(text: $query, placement: .navigationBarDrawer(displayMode: .always), prompt: "歌曲或艺术家")
            .onSubmit(of: .search) {
                submitted = query.trimmingCharacters(in: .whitespacesAndNewlines)
                revision += 1
            }
            .onChange(of: query) { value in
                if value.isEmpty {
                    submitted = ""
                    revision += 1
                }
            }
            .task(id: revision) { await search(submitted) }
        }
    }

    private func search(_ keyword: String) async {
        songs = []
        message = nil
        loading = !keyword.isEmpty
        guard !keyword.isEmpty else { return }
        do {
            let found = try await api.search(keyword)
            try Task.checkCancellation()
            songs = found
        } catch {
            if !Task.isCancelled { message = error.localizedDescription }
        }
        if !Task.isCancelled { loading = false }
    }
}
