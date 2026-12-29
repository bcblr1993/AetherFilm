import FilmDomain
import SwiftUI
import UniformTypeIdentifiers

struct RootView: View {
    @Bindable var store: AppStore

    @State private var showingImporter = false
    @State private var showingSMBConnection = false
    @State private var showingWebDAVConnection = false
    @State private var showingMediaServerConnection = false
    @State private var showingDirectStream = false
    @State private var showingNewPlaylist = false
    @State private var newPlaylistName = ""
    @State private var playlistToRename: MediaPlaylist?
    @State private var renamePlaylistName = ""
    @State private var inspectedItem: MediaItem?
    @State private var showingBackupImporter = false
    @State private var backupExportDocument: LibraryBackupDocument?
    @State private var showingBackupExporter = false
    @State private var searchQuery = ""
    @AppStorage("browseLayout") private var browseLayout: MediaBrowseLayout = .list
    @State private var connectionToRemove: SMBConnection?
    @State private var connectionToEdit: SMBConnection?
    @State private var webdavToRemove: WebDAVConnection?
    @State private var webdavToEdit: WebDAVConnection?
    @State private var mediaServerToRemove: MediaServerConnection?
    #if os(iOS)
    @Environment(\.horizontalSizeClass) private var horizontalSizeClass
    #endif

    var body: some View {
        navigation
            #if os(macOS)
            .background(NativeAccessibilityContext(label: store.playingItem == nil ? "AetherFilm 媒体库" : "视频播放器", scope: .windowContent)
                .frame(width: 0, height: 0))
            #endif
            #if DEBUG && os(macOS)
            .background(UITestWindowSizing())
            #endif
            .fileImporter(isPresented: $showingImporter, allowedContentTypes: Self.videoTypes,
                          allowsMultipleSelection: true) { result in
                switch result {
                case let .success(urls):
                    Task { await store.importFiles(urls) }
                case let .failure(error):
                    if (error as NSError).code != NSUserCancelledError {
                        store.errorMessage = "无法打开所选文件，请重新选择。"
                    }
                }
            }
            .sheet(isPresented: $showingSMBConnection) {
                SMBConnectionSheet(onDiscoverShares: { draft in
                    try await store.discoverSMBShares(draft)
                }, onConnect: { draft in
                    try await store.addSMB(draft)
                })
            }
            .sheet(item: $connectionToEdit) { existing in
                SMBConnectionSheet(existing: existing, onDiscoverShares: { draft in
                    try await store.discoverSMBShares(draft)
                }, onConnect: { draft in
                    try await store.updateSMB(existing.id, draft: draft)
                })
            }
            .sheet(isPresented: $showingWebDAVConnection) {
                WebDAVConnectionSheet { draft in
                    try await store.addWebDAV(draft)
                }
            }
            .sheet(item: $webdavToEdit) { existing in
                WebDAVConnectionSheet(existing: existing) { draft in
                    try await store.updateWebDAV(existing.id, draft: draft)
                }
            }
            .sheet(isPresented: $showingDirectStream) {
                DirectStreamSheet { title, urlString in
                    try await store.addDirectStream(title: title, urlString: urlString)
                }
            }
            .sheet(isPresented: $showingMediaServerConnection) {
                MediaServerConnectionSheet { draft in
                    try await store.addMediaServer(draft)
                }
            }
            .sheet(item: $inspectedItem) { item in
                MediaDetailSheet(
                    item: item,
                    store: store,
                    onPlay: { Task { await store.play(item) } },
                    onDismiss: { inspectedItem = nil }
                )
            }
            .fileExporter(
                isPresented: $showingBackupExporter,
                document: backupExportDocument,
                contentType: .json,
                defaultFilename: "AetherFilm-Library-Backup"
            ) { result in
                if case .failure(let error) = result, (error as NSError).code != NSUserCancelledError {
                    store.errorMessage = "导出媒体库备份失败：\(error.localizedDescription)"
                }
                backupExportDocument = nil
            }
            .fileImporter(isPresented: $showingBackupImporter, allowedContentTypes: [.json], allowsMultipleSelection: false) { result in
                if case .success(let urls) = result, let url = urls.first {
                    Task {
                        let scoped = url.startAccessingSecurityScopedResource()
                        defer { if scoped { url.stopAccessingSecurityScopedResource() } }
                        do {
                            let data = try Data(contentsOf: url)
                            try await store.importLibraryBackup(from: data)
                        } catch {
                            store.errorMessage = "导入媒体库备份失败：\(error.localizedDescription)"
                        }
                    }
                }
            }
            .alert("新建播放列表", isPresented: $showingNewPlaylist) {
                TextField("播放列表名称", text: $newPlaylistName)
                Button("取消", role: .cancel) { newPlaylistName = "" }
                Button("创建") {
                    let name = newPlaylistName
                    newPlaylistName = ""
                    Task { await store.createPlaylist(name: name) }
                }
            }
            .alert("重命名播放列表", isPresented: renamingPlaylist, presenting: playlistToRename) { playlist in
                TextField("播放列表名称", text: $renamePlaylistName)
                Button("取消", role: .cancel) {
                    playlistToRename = nil
                    renamePlaylistName = ""
                }
                Button("保存") {
                    let name = renamePlaylistName
                    playlistToRename = nil
                    renamePlaylistName = ""
                    Task { await store.renamePlaylist(playlist.id, name: name) }
                }
            }
            #if os(iOS)
            .fullScreenCover(item: $store.playingItem) { item in
                PlayerScreen(item: item, store: store)
            }
            #endif
            .confirmationDialog("移除这个 SMB 片源？", isPresented: removingConnection,
                                titleVisibility: .visible, presenting: connectionToRemove) { source in
                Button("移除片源", role: .destructive) {
                    Task { await store.removeConnection(source) }
                    connectionToRemove = nil
                }
            } message: { _ in
                Text("会移除连接和保存的登录信息。NAS 上的视频会保留。")
            }
            .confirmationDialog("移除这个 WebDAV 片源？", isPresented: removingWebDAV,
                                titleVisibility: .visible, presenting: webdavToRemove) { source in
                Button("移除片源", role: .destructive) {
                    Task { await store.removeWebDAVConnection(source) }
                    webdavToRemove = nil
                }
            } message: { _ in
                Text("会移除连接和保存的登录信息。服务器上的视频会保留。")
            }
            .confirmationDialog("移除这个媒体服务器？", isPresented: removingMediaServer,
                                titleVisibility: .visible, presenting: mediaServerToRemove) { source in
                Button("移除服务器", role: .destructive) {
                    Task { await store.removeMediaServer(source) }
                    mediaServerToRemove = nil
                }
            } message: { _ in
                Text("会移除服务器连接与保存的访问令牌，不会影响服务器上的影片。")
            }
    }

    @ViewBuilder
    private var navigation: some View {
        #if os(macOS)
        if let item = store.playingItem {
            PlayerScreen(item: item, store: store)
        } else {
            splitNavigation
        }
        #else
        if horizontalSizeClass == .regular {
            splitNavigation
        } else {
            NavigationStack {
                browserContent
                    .navigationTitle(navigationTitle)
                    .navigationBarTitleDisplayMode(.large)
                    .toolbar {
                        ToolbarItem(placement: .topBarLeading) { sourceMenu }
                        ToolbarItemGroup(placement: .topBarTrailing) {
                            Button {
                                browseLayout = browseLayout.toggled
                            } label: {
                                Image(systemName: browseLayout.toggleSymbol)
                            }
                            .accessibilityLabel(browseLayout.toggleLabel)
                            .accessibilityIdentifier("browser.layoutToggle")

                            addMenu
                        }
                    }
            }
        }
        #endif
    }

    private var splitNavigation: some View {
        NavigationSplitView {
            sidebar
                .navigationTitle("AetherFilm")
                .navigationSplitViewColumnWidth(min: 180, ideal: 220, max: 280)
                #if os(macOS)
                .background(NativeAccessibilityContext(label: "片源导航", scope: .splitColumn)
                    .frame(width: 0, height: 0))
                .accessibilityElement(children: .contain)
                .accessibilityLabel("片源导航")
                #endif
        } detail: {
            browserContent
                #if os(macOS)
                .background(NativeAccessibilityContext(label: "文件浏览", scope: .splitColumn)
                    .frame(width: 0, height: 0))
                #endif
                .navigationTitle(navigationTitle)
                .toolbar {
                    ToolbarItemGroup(placement: .primaryAction) {
                        Button(browseLayout.toggleLabel, systemImage: browseLayout.toggleSymbol) {
                            browseLayout = browseLayout.toggled
                        }
                        .help(browseLayout.toggleLabel)
                        .accessibilityLabel(browseLayout.toggleLabel)
                        .accessibilityIdentifier("browser.layoutToggle")

                        Button("导入视频", systemImage: "plus") {
                            showingImporter = true
                        }
                        .help("导入本地视频")
                        .disabled(store.isImporting)
                        .accessibilityLabel("导入视频")
                        .accessibilityIdentifier("library.import")
                        .keyboardShortcut("o", modifiers: .command)

                        Menu("连接 NAS", systemImage: "externaldrive.badge.plus") {
                            Button("连接 SMB", systemImage: "externaldrive.badge.plus") {
                                showingSMBConnection = true
                            }
                            .accessibilityIdentifier("library.connectSMB")
                            .keyboardShortcut("k", modifiers: .command)

                            Button("连接 WebDAV", systemImage: "globe.badge.chevron.backward") {
                                showingWebDAVConnection = true
                            }
                            .accessibilityIdentifier("library.connectWebDAV")

                            Button("连接 Jellyfin / Emby", systemImage: "server.rack") {
                                showingMediaServerConnection = true
                            }
                            .accessibilityIdentifier("library.connectMediaServer")

                            Button("添加网络地址", systemImage: "link.badge.plus") {
                                showingDirectStream = true
                            }
                            .accessibilityIdentifier("library.addDirectStream")
                        }
                        .help("连接 NAS 或添加网络地址")
                        .accessibilityLabel("连接 NAS")
                        .accessibilityIdentifier("library.addMenu")
                    }
                }
        }
    }

    private var sidebar: some View {
        List(selection: sidebarSelection) {
            Section {
                Label("本地文件", systemImage: "folder")
                    .tag(AppSection.local)
                    .accessibilityIdentifier("sidebar.local")
                Label("电影", systemImage: "film")
                    .badge(store.organizedLibrary.movies.count)
                    .tag(AppSection.movies)
                    .accessibilityIdentifier("sidebar.movies")
                Label("剧集", systemImage: "tv")
                    .badge(store.organizedLibrary.shows.count)
                    .tag(AppSection.tvShows)
                    .accessibilityIdentifier("sidebar.tvShows")
                Label("继续观看", systemImage: "play.circle")
                    .badge(store.continueItems.count)
                    .tag(AppSection.continueWatching)
                    .accessibilityIdentifier("sidebar.continue")
                Label("我的收藏", systemImage: "star")
                    .badge(store.favoriteItems.count)
                    .tag(AppSection.favorites)
                    .accessibilityIdentifier("sidebar.favorites")
                Label("离线下载", systemImage: "arrow.down.circle")
                    .badge(store.downloadedItems.count)
                    .tag(AppSection.downloads)
                    .accessibilityIdentifier("sidebar.downloads")
            } header: {
                Text("观看")
                    #if os(macOS)
                    .background(NativeAccessibilityContext(label: "观看", scope: .sectionHeader)
                        .frame(width: 0, height: 0))
                    #endif
                    .accessibilityAddTraits(.isHeader)
                    .accessibilityElement(children: .combine)
                    .accessibilityLabel("观看")
            }
            Section {
                ForEach(store.connections) { source in
                    Label(source.name, systemImage: "externaldrive.connected.to.line.below")
                        .tag(AppSection.smb(source.id))
                        .accessibilityIdentifier("sidebar.smb." + source.id.uuidString)
                        .contextMenu {
                            Button("编辑连接", systemImage: "pencil") { connectionToEdit = source }
                            Button("移除片源", role: .destructive) { connectionToRemove = source }
                        }
                }
                ForEach(store.webdavConnections) { source in
                    Label(source.name, systemImage: "globe")
                        .tag(AppSection.webdav(source.id))
                        .accessibilityIdentifier("sidebar.webdav." + source.id.uuidString)
                        .contextMenu {
                            Button("编辑连接", systemImage: "pencil") { webdavToEdit = source }
                            Button("移除片源", role: .destructive) { webdavToRemove = source }
                        }
                }
                ForEach(store.mediaServerConnections) { source in
                    Label(source.name, systemImage: "server.rack")
                        .tag(AppSection.mediaServer(source.id))
                        .accessibilityIdentifier("sidebar.mediaserver." + source.id.uuidString)
                        .contextMenu {
                            Button("移除服务器", role: .destructive) { mediaServerToRemove = source }
                        }
                }
                Button {
                    showingSMBConnection = true
                } label: {
                    Label("连接 SMB", systemImage: "plus.circle")
                }
                .accessibilityIdentifier("sidebar.connectSMB")
                Button {
                    showingWebDAVConnection = true
                } label: {
                    Label("连接 WebDAV", systemImage: "globe.badge.chevron.backward")
                }
                .accessibilityIdentifier("sidebar.connectWebDAV")
                Button {
                    showingMediaServerConnection = true
                } label: {
                    Label("连接 Jellyfin / Emby", systemImage: "server.rack")
                }
                .accessibilityIdentifier("sidebar.connectMediaServer")
                Button {
                    showingDirectStream = true
                } label: {
                    Label("添加网络地址", systemImage: "link.badge.plus")
                }
                .accessibilityIdentifier("sidebar.addDirectStream")
            } header: {
                Text("NAS")
                    #if os(macOS)
                    .background(NativeAccessibilityContext(label: "NAS", scope: .sectionHeader)
                        .frame(width: 0, height: 0))
                    #endif
                    .accessibilityAddTraits(.isHeader)
                    .accessibilityElement(children: .combine)
                    .accessibilityLabel("NAS")
            }
            Section {
                ForEach(store.playlists) { playlist in
                    Label(playlist.name, systemImage: "music.note.list")
                        .badge(playlist.itemIDs.count)
                        .tag(AppSection.playlist(playlist.id))
                        .accessibilityIdentifier("sidebar.playlist." + playlist.id.uuidString)
                        .contextMenu {
                            Button("重命名播放列表", systemImage: "pencil") {
                                renamePlaylistName = playlist.name
                                playlistToRename = playlist
                            }
                            .accessibilityIdentifier("sidebar.renamePlaylist")
                            Button("删除播放列表", role: .destructive) {
                                Task { await store.deletePlaylist(playlist.id) }
                            }
                        }
                }
                Button {
                    showingNewPlaylist = true
                } label: {
                    Label("新建播放列表", systemImage: "text.badge.plus")
                }
                .accessibilityIdentifier("sidebar.createPlaylist")
            } header: {
                Text("播放列表")
                    #if os(macOS)
                    .background(NativeAccessibilityContext(label: "播放列表", scope: .sectionHeader)
                        .frame(width: 0, height: 0))
                    #endif
                    .accessibilityAddTraits(.isHeader)
                    .accessibilityElement(children: .combine)
                    .accessibilityLabel("播放列表")
            }
        }
        .listStyle(.sidebar)
    }

    private var browserContent: some View {
        VStack(spacing: 0) {
            browserHeader
            Divider()

            if store.isImporting && store.displayItems.isEmpty {
                Spacer()
                ProgressView("正在导入视频…")
                    .accessibilityIdentifier("library.importing")
                Spacer()
            } else if store.isLoading && store.displayItems.isEmpty {
                Spacer()
                ProgressView("正在读取目录…")
                    .accessibilityIdentifier("browser.loading")
                Spacer()
            } else if let message = store.errorMessage, store.displayItems.isEmpty {
                StatePlaceholder(title: "暂时无法打开", symbol: "exclamationmark.triangle",
                                 description: message, actionTitle: "重试", action: retry,
                                 identifier: "browser.error")
            } else if store.displayItems.isEmpty {
                emptyContent
            } else if filteredItems.isEmpty {
                StatePlaceholder(title: "没有匹配的文件", symbol: "magnifyingglass",
                                 description: "试试其他关键词。", identifier: "browser.noResults")
            } else {
                fileList
            }
        }
        .searchable(text: $searchQuery, prompt: "筛选当前列表")
        .onChange(of: store.section) { _, _ in searchQuery = "" }
        #if os(macOS)
        .onDrop(of: [.fileURL], isTargeted: nil, perform: handleDrop)
        #endif
    }

    private var browserHeader: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(alignment: .center, spacing: 10) {
                Image(systemName: sourceSymbol)
                    .font(.title3)
                    .foregroundStyle(.tint)
                    .accessibilityHidden(true)
                VStack(alignment: .leading, spacing: 3) {
                    HStack(alignment: .firstTextBaseline, spacing: 6) {
                        Text(headerTitle)
                            .font(.headline)
                        if store.activeRemoteSource != nil, store.currentDirectoryIsFavorite {
                            Image(systemName: "star.fill")
                                .font(.caption)
                                .foregroundStyle(.yellow)
                                .accessibilityHidden(true)
                        }
                    }
                    Text(headerDetail)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .lineLimit(2)
                }
                Spacer(minLength: 4)
                sortAndFilterMenu
                if store.isLoading {
                    ProgressView()
                        .controlSize(.small)
                        .accessibilityLabel("正在刷新目录")
                } else if store.activeRemoteSource != nil || store.selectedMediaServer != nil {
                    if store.selectedMediaServer != nil, !store.mediaServerTrail.isEmpty {
                        Button {
                            Task { await store.popMediaServerFolder() }
                        } label: {
                            Image(systemName: "chevron.left")
                        }
                        .buttonStyle(.glass)
                        .help("返回上一级")
                        .accessibilityLabel("返回上一级")
                        .accessibilityIdentifier("browser.up")
                    }
                    Button(action: retry) {
                        Image(systemName: "arrow.clockwise")
                    }
                    .buttonStyle(.glass)
                    .help("刷新目录")
                    .accessibilityLabel("刷新目录")
                    .accessibilityIdentifier("browser.refresh")
                }
                if let source = store.selectedConnection {
                    Menu {
                        Button(store.currentDirectoryIsFavorite ? "移除常用目录" : "设为常用目录",
                               systemImage: store.currentDirectoryIsFavorite ? "star.slash" : "star") {
                            Task { await store.toggleFavoriteDirectory() }
                        }
                        .disabled(store.isLoading || store.errorMessage != nil)
                        .accessibilityIdentifier("browser.favoriteToggle")
                        if !store.favoriteDirectories.isEmpty {
                            Section("常用目录") {
                                ForEach(store.favoriteDirectories, id: \.self) { path in
                                    Button(path.isEmpty ? source.share : path, systemImage: "folder") {
                                        Task { await store.browse(path: path) }
                                    }
                                    .disabled(store.isLoading)
                                }
                            }
                        }
                        Button("共享根目录", systemImage: "externaldrive") {
                            Task { await store.browse(path: source.rootPath) }
                        }
                        .disabled(store.isLoading)
                        .accessibilityIdentifier("browser.root")
                        Divider()
                        Button("编辑连接", systemImage: "pencil") {
                            connectionToEdit = source
                        }
                        Button("移除片源", systemImage: "minus.circle", role: .destructive) {
                            connectionToRemove = source
                        }
                    } label: {
                        Image(systemName: "ellipsis")
                    }
                    .help("片源选项")
                    .accessibilityLabel("片源选项")
                    .accessibilityIdentifier("browser.sourceOptions")
                } else if let dav = store.selectedWebDAVConnection {
                    Menu {
                        Button(store.currentDirectoryIsFavorite ? "移除常用目录" : "设为常用目录",
                               systemImage: store.currentDirectoryIsFavorite ? "star.slash" : "star") {
                            Task { await store.toggleFavoriteDirectory() }
                        }
                        .disabled(store.isLoading || store.errorMessage != nil)
                        .accessibilityIdentifier("browser.favoriteToggle")
                        if !store.favoriteDirectories.isEmpty {
                            Section("常用目录") {
                                ForEach(store.favoriteDirectories, id: \.self) { path in
                                    Button(path.isEmpty ? dav.name : path, systemImage: "folder") {
                                        Task { await store.browse(path: path) }
                                    }
                                    .disabled(store.isLoading)
                                }
                            }
                        }
                        Button("共享根目录", systemImage: "globe") {
                            Task { await store.browse(path: dav.rootPath) }
                        }
                        .disabled(store.isLoading)
                        .accessibilityIdentifier("browser.root")
                        Divider()
                        Button("编辑连接", systemImage: "pencil") {
                            webdavToEdit = dav
                        }
                        Button("移除片源", systemImage: "minus.circle", role: .destructive) {
                            webdavToRemove = dav
                        }
                    } label: {
                        Image(systemName: "ellipsis")
                    }
                    .help("片源选项")
                    .accessibilityLabel("片源选项")
                    .accessibilityIdentifier("browser.sourceOptions")
                }
            }

            if store.activeRemoteSource != nil || store.watchFilter != .all {
                NASBreadcrumbBar(
                    isRemoteSource: store.activeRemoteSource != nil,
                    canGoUp: canGoUp,
                    isLoading: store.isLoading,
                    currentPath: store.currentPath,
                    segments: store.nasBreadcrumbSegments,
                    favoriteDirectories: store.favoriteDirectories,
                    favoriteLabel: { store.favoriteDirectoryLabel(for: $0) },
                    watchFilter: store.watchFilter,
                    onGoUp: {
                        let parent = store.currentPath.split(separator: "/").dropLast().joined(separator: "/")
                        Task { await store.browse(path: parent) }
                    },
                    onBrowse: { path in
                        Task { await store.browse(path: path) }
                    },
                    onClearFilter: {
                        store.watchFilter = .all
                    }
                )
            }

            if store.isImporting && !store.displayItems.isEmpty {
                ProgressView("正在导入视频…")
                    .font(.subheadline)
                    .accessibilityIdentifier("library.importing")
            }

            if let message = store.errorMessage, !store.displayItems.isEmpty {
                Label(message, systemImage: "exclamationmark.triangle")
                    .font(.footnote)
                    .foregroundStyle(.red)
                    .fixedSize(horizontal: false, vertical: true)
                    .accessibilityIdentifier("browser.inlineError")
            }
        }
        .padding(.horizontal, 20)
        .padding(.vertical, 16)
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    private var sortAndFilterMenu: some View {
        Menu {
            Section("排序方式") {
                ForEach(MediaSortOrder.allCases, id: \.self) { order in
                    Button {
                        Task { await store.setSortOrder(order) }
                    } label: {
                        HStack {
                            Text(order.label)
                            if store.snapshot.sortOrder == order {
                                Image(systemName: store.snapshot.sortAscending ? "chevron.up" : "chevron.down")
                            }
                        }
                    }
                }
            }
            Section("观看状态筛选") {
                ForEach(MediaWatchFilter.allCases, id: \.self) { filter in
                    Button {
                        store.watchFilter = filter
                    } label: {
                        HStack {
                            Text(filter.label)
                            if store.watchFilter == filter {
                                Image(systemName: "checkmark")
                            }
                        }
                    }
                }
            }
            if !videos.isEmpty {
                Section("批量操作") {
                    Button("全部标为已看", systemImage: "checkmark.circle") {
                        Task { await store.markAllWatched(videos) }
                    }
                    Button("清除全部观看记录", systemImage: "arrow.counterclockwise") {
                        Task { await store.clearAllProgress(videos) }
                    }
                }
            }
            Section("媒体库备份") {
                Button("导出媒体库备份…", systemImage: "square.and.arrow.up") {
                    do {
                        let data = try store.exportLibraryBackup()
                        backupExportDocument = LibraryBackupDocument(data: data)
                        showingBackupExporter = true
                    } catch {
                        store.errorMessage = error.localizedDescription
                    }
                }
                .accessibilityIdentifier("library.exportBackup")
                Button("导入媒体库备份…", systemImage: "square.and.arrow.down") {
                    showingBackupImporter = true
                }
                .accessibilityIdentifier("library.importBackup")
            }
        } label: {
            Image(systemName: store.watchFilter == .all ? "arrow.up.arrow.down.circle" : "line.3.horizontal.decrease.circle.fill")
        }
        .help("排序与筛选")
        .accessibilityLabel("排序与筛选")
        .accessibilityIdentifier("browser.sortFilter")
    }

    private var fileList: some View {
        ScrollViewReader { proxy in
            Group {
                if store.section == .tvShows, searchQuery.isEmpty, store.watchFilter == .all {
                    TVShowsBrowserView(
                        shows: store.organizedLibrary.shows,
                        store: store,
                        onPlay: { item in Task { await store.play(item) } },
                        onInspect: { item in inspectedItem = item }
                    )
                } else if browseLayout == .grid {
                    gridBrowser
                } else {
                    listBrowser
                }
            }
            .onAppear { restoreBrowserPosition(using: proxy) }
            .onChange(of: store.isLoading) { _, loading in
                if !loading { restoreBrowserPosition(using: proxy) }
            }
        }
    }

    private var listBrowser: some View {
        List {
            if showsContinueShelf {
                Section {
                    ContinueWatchingShelfView(
                        items: store.continueItems,
                        progressForItem: { store.progress(for: $0) },
                        onPlay: { item in Task { await store.play(item) } },
                        onSeeAll: { select(.continueWatching) }
                    )
                    .listRowInsets(EdgeInsets(top: 6, leading: 12, bottom: 6, trailing: 12))
                    .listRowBackground(Color.clear)
                    .listRowSeparator(.hidden)
                }
            }
            if !folders.isEmpty {
                Section {
                    ForEach(folders) { item in mediaButton(item, asCard: false) }
                } header: {
                    Text("文件夹")
                        #if os(macOS)
                        .background(NativeAccessibilityContext(label: "文件夹", scope: .sectionHeader)
                            .frame(width: 0, height: 0))
                        #endif
                        .accessibilityAddTraits(.isHeader)
                        .accessibilityElement(children: .combine)
                        .accessibilityLabel("文件夹")
                }
            }
            if !videos.isEmpty {
                Section {
                    ForEach(videos) { item in mediaButton(item, asCard: false) }
                } header: {
                    Text(store.section == .continueWatching ? "接着看" : "视频")
                        #if os(macOS)
                        .background(NativeAccessibilityContext(label: store.section == .continueWatching ? "接着看" : "视频", scope: .sectionHeader)
                            .frame(width: 0, height: 0))
                        #endif
                        .accessibilityAddTraits(.isHeader)
                        .accessibilityElement(children: .combine)
                        .accessibilityLabel(store.section == .continueWatching ? "接着看" : "视频")
                }
            }
        }
        .accessibilityIdentifier("browser.list")
        .accessibilityLabel("文件列表")
    }

    private var gridBrowser: some View {
        let columns = [GridItem(.adaptive(minimum: 175, maximum: 230), spacing: 12, alignment: .top)]
        return ScrollView {
            LazyVStack(alignment: .leading, spacing: 16) {
                if showsContinueShelf {
                    ContinueWatchingShelfView(
                        items: store.continueItems,
                        progressForItem: { store.progress(for: $0) },
                        onPlay: { item in Task { await store.play(item) } },
                        onSeeAll: { select(.continueWatching) }
                    )
                }
                if !folders.isEmpty {
                    VStack(alignment: .leading, spacing: 10) {
                        Text("文件夹")
                            .font(.headline)
                            .foregroundStyle(.secondary)
                            .accessibilityAddTraits(.isHeader)
                        LazyVGrid(columns: columns, spacing: 12) {
                            ForEach(folders) { item in mediaButton(item, asCard: true) }
                        }
                    }
                }
                if !videos.isEmpty {
                    VStack(alignment: .leading, spacing: 10) {
                        Text(store.section == .continueWatching ? "接着看" : "视频")
                            .font(.headline)
                            .foregroundStyle(.secondary)
                            .accessibilityAddTraits(.isHeader)
                        LazyVGrid(columns: columns, spacing: 12) {
                            ForEach(videos) { item in mediaButton(item, asCard: true) }
                        }
                    }
                }
            }
            .padding(.horizontal, 16)
            .padding(.vertical, 14)
        }
        .accessibilityIdentifier("browser.list")
        .accessibilityLabel("文件列表")
    }

    private var showsContinueShelf: Bool {
        store.section == .local && !store.continueItems.isEmpty && searchQuery.isEmpty && store.watchFilter == .all
    }

    private func restoreBrowserPosition(using proxy: ScrollViewProxy) {
        guard searchQuery.isEmpty, let id = store.lastBrowsedItemID,
              filteredItems.contains(where: { $0.id == id }) else { return }
        proxy.scrollTo(id, anchor: .center)
    }

    private func mediaButton(_ item: MediaItem, asCard: Bool) -> some View {
        Button {
            Task { await store.play(item) }
        } label: {
            if asCard {
                MediaCardView(item: item, progress: store.progress(for: item), isFavorite: store.isFavorite(item))
            } else {
                MediaRowView(item: item, progress: store.progress(for: item), isFavorite: store.isFavorite(item))
            }
        }
        .buttonStyle(.plain)
        .id(item.id)
        .disabled(store.isLoading)
        .accessibilityHint(item.isDirectory ? "打开文件夹" : "播放视频")
        .contextMenu {
            if item.isDirectory {
                Button("打开文件夹", systemImage: "folder") {
                    Task { await store.play(item) }
                }
            } else {
                Button("影片详情", systemImage: "info.circle") {
                    inspectedItem = item
                }
                Button("从头播放", systemImage: "play.fill") {
                    Task {
                        await store.clearProgress(item)
                        await store.play(item)
                    }
                }
                Button(store.isFavorite(item) ? "取消收藏" : "加入收藏",
                       systemImage: store.isFavorite(item) ? "star.slash" : "star") {
                    Task { await store.toggleFavorite(item) }
                }
                if item.sourceID != nil {
                    if store.activeDownloadProgress[item.id] != nil {
                        Button("取消离线下载", systemImage: "xmark.circle") {
                            store.cancelOfflineDownload(item)
                        }
                    } else if store.isDownloadedOffline(item) {
                        Button("删除离线副本", systemImage: "trash", role: .destructive) {
                            Task { await store.deleteOfflineDownload(item) }
                        }
                    } else {
                        Button("离线下载", systemImage: "arrow.down.circle") {
                            Task { await store.downloadForOffline(item) }
                        }
                    }
                }
                if !store.playlists.isEmpty {
                    Menu("加入播放列表", systemImage: "music.note.list") {
                        ForEach(store.playlists) { playlist in
                            Button(playlist.name) {
                                Task { await store.addItem(item, toPlaylist: playlist.id) }
                            }
                        }
                    }
                }
                if let activePlaylist = store.selectedPlaylist {
                    Button("从当前播放列表移除", systemImage: "minus.circle") {
                        Task { await store.removeItem(item, fromPlaylist: activePlaylist.id) }
                    }
                }
                Button("标记为已看", systemImage: "checkmark.circle") {
                    Task { await store.markWatched(item) }
                }
                if store.progress(for: item) != nil {
                    Button("清除观看记录", systemImage: "arrow.counterclockwise") {
                        Task { await store.clearProgress(item) }
                    }
                }
                if item.sourceID == nil {
                    Divider()
                    Button("从本地列表移除", systemImage: "minus.circle", role: .destructive) {
                        Task { await store.removeLocalItem(item) }
                    }
                }
            }
        }
    }

    @ViewBuilder
    private var emptyContent: some View {
        if store.watchFilter != .all {
            StatePlaceholder(title: "没有符合筛选条件的视频", symbol: "line.3.horizontal.decrease.circle",
                             description: "当前筛选为「\(store.watchFilter.label)」，可切换回全部视频。",
                             actionTitle: "显示全部", action: { store.watchFilter = .all },
                             identifier: "browser.filterEmpty")
        } else {
            switch store.section {
            case .local:
                StatePlaceholder(
                    title: "从一部视频开始",
                    symbol: "play.rectangle",
                    description: "导入本地视频，或连接 NAS 上的 SMB / WebDAV 共享。",
                    actionTitle: "导入视频",
                    action: { showingImporter = true },
                    secondaryActionTitle: "连接 NAS",
                    secondaryAction: { showingSMBConnection = true },
                    secondaryIdentifier: "library.empty.connectNAS",
                    identifier: "library.empty"
                )
            case .movies:
                StatePlaceholder(title: "还没有电影", symbol: "film",
                                 description: "导入电影文件或连接 NAS 后，非剧集影片会自动归类到这里。",
                                 actionTitle: "打开本地文件", action: {
                                     Task { await store.select(.local) }
                                 }, identifier: "movies.empty")
            case .tvShows:
                StatePlaceholder(title: "还没有剧集", symbol: "tv",
                                 description: "包含季集编号（如 S01E01）的视频会自动按剧集与季度分组显示。",
                                 actionTitle: "打开本地文件", action: {
                                     Task { await store.select(.local) }
                                 }, identifier: "tvShows.empty")
            case .downloads:
                StatePlaceholder(title: "还没有离线下载", symbol: "arrow.down.circle",
                                 description: "在 NAS 或媒体服务器视频上选择“离线下载”，即可断网观看。",
                                 actionTitle: "打开本地文件", action: {
                                     Task { await store.select(.local) }
                                 }, identifier: "downloads.empty")
            case .continueWatching:
                StatePlaceholder(title: "还没有观看记录", symbol: "play.circle",
                                 description: "播放过的视频会出现在这里，随时接着看。",
                                 actionTitle: "打开本地文件", action: {
                                     Task { await store.select(.local) }
                                 }, identifier: "continue.empty")
            case .favorites:
                StatePlaceholder(title: "还没有收藏视频", symbol: "star",
                                 description: "在视频上右键或长按选择“加入收藏”，即可在这里快速打开。",
                                 actionTitle: "打开本地文件", action: {
                                     Task { await store.select(.local) }
                                 }, identifier: "favorites.empty")
            case .playlist:
                StatePlaceholder(title: "播放列表为空", symbol: "music.note.list",
                                 description: "在任意视频上右键或长按选择“加入播放列表”。",
                                 actionTitle: "打开本地文件", action: {
                                     Task { await store.select(.local) }
                                 }, identifier: "playlist.empty")
            case .smb, .webdav, .mediaServer:
                StatePlaceholder(title: "这个目录没有视频", symbol: "folder",
                                 description: "请选择其他目录，或刷新查看新加入的文件。",
                                 actionTitle: "刷新", action: retry, identifier: "browser.empty")
            }
        }
    }

    private var sourceMenu: some View {
        Menu {
            Button("本地文件", systemImage: "folder") { select(.local) }
                .accessibilityIdentifier("source.local")
            Button("电影", systemImage: "film") { select(.movies) }
                .accessibilityIdentifier("source.movies")
            Button("剧集", systemImage: "tv") { select(.tvShows) }
                .accessibilityIdentifier("source.tvShows")
            Button("继续观看", systemImage: "play.circle") { select(.continueWatching) }
                .accessibilityIdentifier("source.continue")
            Button("我的收藏", systemImage: "star") { select(.favorites) }
                .accessibilityIdentifier("source.favorites")
            Button("离线下载", systemImage: "arrow.down.circle") { select(.downloads) }
                .accessibilityIdentifier("source.downloads")
            if !store.playlists.isEmpty {
                Divider()
                ForEach(store.playlists) { playlist in
                    Button(playlist.name, systemImage: "music.note.list") { select(.playlist(playlist.id)) }
                }
            }
            if !store.connections.isEmpty || !store.webdavConnections.isEmpty || !store.mediaServerConnections.isEmpty {
                Divider()
                ForEach(store.connections) { source in
                    Button(source.name, systemImage: "externaldrive") { select(.smb(source.id)) }
                        .accessibilityIdentifier("source.smb." + source.id.uuidString)
                }
                ForEach(store.webdavConnections) { source in
                    Button(source.name, systemImage: "globe") { select(.webdav(source.id)) }
                        .accessibilityIdentifier("source.webdav." + source.id.uuidString)
                }
                ForEach(store.mediaServerConnections) { source in
                    Button(source.name, systemImage: "server.rack") { select(.mediaServer(source.id)) }
                        .accessibilityIdentifier("source.mediaserver." + source.id.uuidString)
                }
            }
            Divider()
            Button("连接 SMB", systemImage: "plus.circle") { showingSMBConnection = true }
                .accessibilityIdentifier("source.connectSMB")
            Button("连接 WebDAV", systemImage: "globe.badge.chevron.backward") { showingWebDAVConnection = true }
                .accessibilityIdentifier("source.connectWebDAV")
            Button("连接 Jellyfin / Emby", systemImage: "server.rack") { showingMediaServerConnection = true }
                .accessibilityIdentifier("source.connectMediaServer")
        } label: {
            Image(systemName: "sidebar.left")
        }
        .accessibilityLabel("选择片源")
        .accessibilityIdentifier("source.menu")
    }

    private var addMenu: some View {
        Menu {
            Button("导入视频", systemImage: "doc.badge.plus") { showingImporter = true }
                .disabled(store.isImporting)
                .accessibilityIdentifier("library.import")
            Button("添加网络地址", systemImage: "link.badge.plus") { showingDirectStream = true }
                .accessibilityIdentifier("library.addDirectStream")
            Button("连接 SMB", systemImage: "externaldrive.badge.plus") { showingSMBConnection = true }
                .accessibilityIdentifier("library.connectSMB")
            Button("连接 WebDAV", systemImage: "globe.badge.chevron.backward") { showingWebDAVConnection = true }
                .accessibilityIdentifier("library.connectWebDAV")
            Button("连接 Jellyfin / Emby", systemImage: "server.rack") { showingMediaServerConnection = true }
                .accessibilityIdentifier("library.connectMediaServer")
            Button("新建播放列表", systemImage: "text.badge.plus") { showingNewPlaylist = true }
                .accessibilityIdentifier("library.createPlaylist")
        } label: {
            Image(systemName: "plus")
        }
        .accessibilityLabel("添加视频或片源")
        .accessibilityIdentifier("library.addMenu")
    }

    private var sidebarSelection: Binding<AppSection?> {
        Binding(get: { store.section }, set: { if let section = $0 { select(section) } })
    }

    private var removingConnection: Binding<Bool> {
        Binding(get: { connectionToRemove != nil }, set: { if !$0 { connectionToRemove = nil } })
    }

    private var removingWebDAV: Binding<Bool> {
        Binding(get: { webdavToRemove != nil }, set: { if !$0 { webdavToRemove = nil } })
    }

    private var removingMediaServer: Binding<Bool> {
        Binding(get: { mediaServerToRemove != nil }, set: { if !$0 { mediaServerToRemove = nil } })
    }

    private var renamingPlaylist: Binding<Bool> {
        Binding(get: { playlistToRename != nil }, set: { if !$0 { playlistToRename = nil; renamePlaylistName = "" } })
    }

    private var navigationTitle: String {
        switch store.section {
        case .local: "本地文件"
        case .movies: "电影"
        case .tvShows: "剧集"
        case .continueWatching: "继续观看"
        case .favorites: "我的收藏"
        case .downloads: "离线下载"
        case .playlist: store.selectedPlaylist?.name ?? "播放列表"
        case .smb: store.selectedConnection?.name ?? "SMB"
        case .webdav: store.selectedWebDAVConnection?.name ?? "WebDAV"
        case .mediaServer: store.selectedMediaServer?.name ?? "媒体服务器"
        }
    }

    private var headerTitle: String {
        if store.selectedConnection != nil {
            return store.currentPath.split(separator: "/").last.map(String.init)
                ?? store.selectedConnection?.share ?? "共享目录"
        }
        if store.selectedWebDAVConnection != nil {
            return store.currentPath.split(separator: "/").last.map(String.init)
                ?? store.selectedWebDAVConnection?.name ?? "WebDAV 目录"
        }
        if let server = store.selectedMediaServer {
            return store.mediaServerTrail.last?.name ?? server.name
        }
        switch store.section {
        case .movies:
            return "电影库"
        case .tvShows:
            return "剧集库"
        case .downloads:
            return "离线缓存视频"
        case .continueWatching:
            return "上次看到这里"
        case .favorites:
            return "收藏的影片与剧集"
        case .playlist:
            return store.selectedPlaylist?.name ?? "播放列表"
        default:
            return "自己的视频，随时打开"
        }
    }

    private var headerDetail: String {
        if let source = store.selectedConnection {
            let path = store.currentPath.isEmpty ? source.share : source.share + "/" + store.currentPath
            return "SMB · \(path) · \(store.displayItems.count) 个项目"
        }
        if let dav = store.selectedWebDAVConnection {
            let path = store.currentPath.isEmpty ? "/" : "/" + store.currentPath
            return "WebDAV · \(dav.host)\(path) · \(store.displayItems.count) 个项目"
        }
        if let server = store.selectedMediaServer {
            let trail = store.mediaServerTrail.map(\.name).joined(separator: " / ")
            let suffix = trail.isEmpty ? "媒体库首页" : trail
            return "\(server.kind.label) · \(suffix) · \(store.displayItems.count) 个项目"
        }
        switch store.section {
        case .movies:
            return "\(store.organizedLibrary.movies.count) 部电影"
        case .tvShows:
            return "\(store.organizedLibrary.shows.count) 部剧集 · 智能按季与集数整理"
        case .downloads:
            return "\(store.downloadedItems.count) 部已缓存视频 · 支持断网本地播放"
        case .continueWatching:
            return "\(store.continueItems.count) 部视频 · 观看进度保存在这台设备"
        case .favorites:
            return "\(store.favoriteItems.count) 部收藏视频"
        case .playlist:
            return "\(store.displayItems.count) 部视频 · 自定义播放列表"
        default:
            return "\(store.localItems.count) 部视频 · 支持本地文件、SMB / WebDAV 与 Jellyfin / Emby"
        }
    }

    private var sourceSymbol: String {
        switch store.section {
        case .local: "folder"
        case .movies: "film"
        case .tvShows: "tv"
        case .continueWatching: "play.circle"
        case .favorites: "star"
        case .downloads: "arrow.down.circle"
        case .playlist: "music.note.list"
        case .smb: "externaldrive.connected.to.line.below"
        case .webdav: "globe"
        case .mediaServer: "server.rack"
        }
    }

    private var canGoUp: Bool {
        guard let source = store.activeRemoteSource else { return false }
        return store.currentPath.split(separator: "/").count > source.rootPath.split(separator: "/").count
    }

    private var filteredItems: [MediaItem] {
        store.displayItems.filter {
            ($0.isDirectory || $0.isVideo)
                && (searchQuery.isEmpty
                    || $0.name.localizedStandardContains(searchQuery)
                    || $0.metadata.cleanTitle.localizedStandardContains(searchQuery))
        }
    }

    private var folders: [MediaItem] { filteredItems.filter(\.isDirectory) }
    private var videos: [MediaItem] { filteredItems.filter { !$0.isDirectory } }

    private func select(_ section: AppSection) {
        Task { await store.select(section) }
    }

    private func retry() {
        Task {
            if store.activeRemoteSource != nil { await store.browse(path: store.currentPath) }
            else if store.selectedMediaServer != nil {
                let current = store.mediaServerTrail.last
                await store.browseMediaServer(parentID: current?.id, folderTitle: current?.name)
            }
            else { await store.select(store.section) }
        }
    }

    #if os(macOS)
    private func handleDrop(_ providers: [NSItemProvider]) -> Bool {
        let files = providers.filter { $0.hasItemConformingToTypeIdentifier(UTType.fileURL.identifier) }
        guard !files.isEmpty else { return false }
        Task { @MainActor in
            var urls: [URL] = []
            for provider in files {
                let data: Data? = await withCheckedContinuation { continuation in
                    _ = provider.loadDataRepresentation(forTypeIdentifier: UTType.fileURL.identifier) { data, _ in
                        continuation.resume(returning: data)
                    }
                }
                if let data, let url = URL(dataRepresentation: data, relativeTo: nil) {
                    urls.append(url)
                }
            }
            guard !urls.isEmpty else {
                store.errorMessage = "无法读取拖入的文件，请使用“导入视频”重新选择。"
                return
            }
            await store.importFiles(urls)
        }
        return true
    }
    #endif

    private static var videoTypes: [UTType] {
        var types: [UTType] = [
            .movie,
            .video,
            .mpeg4Movie,
            .quickTimeMovie,
            .avi,
            .mpeg2TransportStream,
            UTType(importedAs: "org.matroska.mkv", conformingTo: .movie)
        ]
        if let webm = UTType(filenameExtension: "webm", conformingTo: .movie) {
            types.append(webm)
        }
        return types
    }
}
