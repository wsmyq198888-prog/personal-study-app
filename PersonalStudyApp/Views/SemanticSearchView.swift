// PersonalStudyApp/Views/SemanticSearchView.swift
import SwiftUI

@MainActor
struct SemanticSearchView: View {
    @EnvironmentObject private var database: AppDatabase
    @Environment(\.dismiss) private var dismiss
    @Environment(\.colorScheme) private var colorScheme
    @ObservedObject private var indexer = EmbeddingIndexer.shared

    enum SearchMode: String, CaseIterable, Identifiable {
        case onDevice
        case cloud
        case keyword

        var id: String { rawValue }

        var title: String {
            switch self {
            case .onDevice: return "端侧语义"
            case .cloud: return "云端扩展"
            case .keyword: return "关键词"
            }
        }
    }

    // 默认端侧语义（离线）：无 Key 也能用；云端扩展为可选增强
    @State private var mode: SearchMode = .onDevice
    @State private var query: String = ""
    @State private var results: [SemanticResult] = []
    @State private var expandedTerms: [String] = []
    @State private var backendNote: String = ""
    @State private var isSearching: Bool = false
    @State private var hasSearched: Bool = false
    @State private var showSettings: Bool = false
    @State private var showNotConfiguredAlert: Bool = false
    @State private var showErrorAlert: Bool = false
    @State private var errorMessage: String = ""
    @State private var searchTask: Task<Void, Never>?

    var body: some View {
        NavigationStack {
            ZStack {
                AuroraBackground()

                VStack(spacing: 12) {
                    header
                    content
                }
                .padding(.horizontal, 16)
                .padding(.top, 10)
            }
            .navigationTitle("全局检索")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .topBarTrailing) {
                    Button("完成") { dismiss() }
                }
            }
            .sheet(isPresented: $showSettings) {
                SettingsView()
                    .environmentObject(database)
            }
            .alert("先配置 AI 接口", isPresented: $showNotConfiguredAlert) {
                Button("去设置配置") { showSettings = true }
                Button("改用端侧语义（离线）") {
                    mode = .onDevice
                    performSearch(using: .onDevice)
                }
                Button("取消", role: .cancel) { }
            } message: {
                Text("云端扩展需要 B.AI 接口并会产生少量费用。端侧语义完全在本机运行，不需要密钥、不联网。")
            }
            .alert("出错了", isPresented: $showErrorAlert) {
                Button("知道了", role: .cancel) { }
            } message: {
                Text(errorMessage)
            }
            .onAppear {
                // 打开检索页时对账增量索引（只算新增/改动分块，后台低优先级）
                indexer.schedule(database: database, delaySeconds: 0)
            }
            .onChange(of: database.dataVersion) { _, _ in
                indexer.schedule(database: database)
            }
            .onDisappear {
                searchTask?.cancel()
                searchTask = nil
            }
        }
    }

    // MARK: - Header

    private var header: some View {
        VStack(spacing: 10) {
            Picker("检索模式", selection: $mode) {
                ForEach(SearchMode.allCases) { item in
                    Text(item.title).tag(item)
                }
            }
            .pickerStyle(.segmented)
            .onChange(of: mode) { _, _ in
                expandedTerms = []
                backendNote = ""
            }

            GlassCard(radius: 14, padding: 10, level: .thin) {
                HStack(spacing: 8) {
                    Image(systemName: "magnifyingglass")
                        .foregroundStyle(.secondary)

                    TextField("搜索资料与错题", text: $query)
                        .textFieldStyle(.plain)
                        .autocorrectionDisabled()
                        .textInputAutocapitalization(.never)
                        .submitLabel(.search)
                        .onSubmit { startSearch() }

                    if !query.isEmpty {
                        Button {
                            query = ""
                        } label: {
                            Image(systemName: "xmark.circle.fill")
                                .foregroundStyle(.secondary)
                        }
                        .buttonStyle(.plain)
                    }

                    Button {
                        startSearch()
                    } label: {
                        Image(systemName: "arrow.right.circle.fill")
                            .font(.title3)
                            .foregroundStyle(AppTheme.accent(colorScheme))
                    }
                    .buttonStyle(.plain)
                    .disabled(query.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                }
            }

            Text(modeExplanation)
                .font(.caption2)
                .foregroundStyle(.secondary)
                .multilineTextAlignment(.leading)
                .fixedSize(horizontal: false, vertical: true)
                .frame(maxWidth: .infinity, alignment: .leading)

            indexStatus

            if isSearching {
                HStack(spacing: 8) {
                    ProgressView()
                    Text(mode == .cloud ? "正在扩展查询并检索…" : "正在本机检索…")
                        .font(.footnote)
                        .foregroundStyle(.secondary)
                    Spacer(minLength: 0)
                    Button("取消") { cancelSearch() }
                        .font(.footnote)
                }
                .padding(.horizontal, 4)
            } else if !expandedTerms.isEmpty {
                ScrollView(.horizontal, showsIndicators: false) {
                    HStack(spacing: 6) {
                        Text("扩展词")
                            .font(.caption2)
                            .foregroundStyle(.secondary)
                        ForEach(expandedTerms, id: \.self) { term in
                            Text(term)
                                .font(.caption2)
                                .padding(.horizontal, 8)
                                .padding(.vertical, 4)
                                .background(
                                    Capsule().fill(AppTheme.accent(colorScheme).opacity(0.14))
                                )
                                .foregroundStyle(AppTheme.accent(colorScheme))
                        }
                    }
                    .padding(.vertical, 2)
                }
            }

            if !backendNote.isEmpty && !isSearching {
                Text(backendNote)
                    .font(.caption2)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
                    .frame(maxWidth: .infinity, alignment: .leading)
            }
        }
    }

    private var modeExplanation: String {
        switch mode {
        case .onDevice:
            return "端侧语义（离线）：系统中文模型在本机理解「意思相近」，与全文关键词融合排序；不联网、不需要密钥。中文效果因资料而异，不保证每次都比关键词准。"
        case .cloud:
            return "云端扩展：轻量模型先扩展同义词与相关知识点（需 B.AI 密钥、少量费用，相同查询走缓存），再与端侧语义+全文融合排序。"
        case .keyword:
            return "关键词：只做本地全文匹配（FTS5），不理解意思相近，适合找确切词句和公式名。"
        }
    }

    @ViewBuilder
    private var indexStatus: some View {
        if indexer.isIndexing {
            VStack(alignment: .leading, spacing: 4) {
                HStack(spacing: 8) {
                    ProgressView()
                        .controlSize(.small)
                    Text(indexer.progressTotal > 0
                         ? "建立语义索引 \(indexer.progressDone)/\(indexer.progressTotal)（本机进行，可先用关键词结果）"
                         : indexer.statusText)
                        .font(.caption2)
                        .foregroundStyle(.secondary)
                    Spacer(minLength: 0)
                    Button("取消") { indexer.cancel() }
                        .font(.caption2)
                }
                if indexer.progressTotal > 0 {
                    ProgressView(value: Double(indexer.progressDone),
                                 total: Double(max(1, indexer.progressTotal)))
                        .progressViewStyle(.linear)
                }
            }
            .padding(.horizontal, 4)
        } else {
            HStack(spacing: 8) {
                Image(systemName: "internaldrive")
                    .font(.caption2)
                    .foregroundStyle(.secondary)
                Text(indexer.statusText)
                    .font(.caption2)
                    .foregroundStyle(.secondary)
                    .lineLimit(2)
                Spacer(minLength: 0)
                Button("重建索引") { indexer.startNow(database: database) }
                    .font(.caption2)
            }
            .padding(.horizontal, 4)
        }
    }

    // MARK: - Content

    @ViewBuilder
    private var content: some View {
        ScrollView {
            LazyVStack(spacing: 10) {
                if results.isEmpty {
                    if hasSearched && !isSearching {
                        EmptyStateView(
                            icon: "magnifyingglass",
                            title: "没有找到相关内容",
                            message: "换个说法再试，或切换到其他模式。"
                        )
                        .padding(.top, 40)
                    } else if !isSearching {
                        placeholder
                    }
                } else {
                    ForEach(results) { result in
                        NavigationLink {
                            destination(for: result)
                        } label: {
                            resultRow(result)
                        }
                        .buttonStyle(.plain)
                    }
                }
            }
            .padding(.vertical, 8)
        }
        .dismissKeyboardOnBlankTap()
        .scrollDismissesKeyboard(.interactively)
    }

    private var placeholder: some View {
        VStack(spacing: 8) {
            Image(systemName: "magnifyingglass")
                .font(.system(size: 34))
                .foregroundStyle(.secondary)
            Text("输入关键词或一句话开始检索")
                .font(.subheadline)
                .foregroundStyle(.secondary)
            Text(mode == .onDevice
                 ? "例如搜「为什么导数能求单调性」，意思相近的资料页和错题也会被找出来。"
                 : mode == .cloud
                 ? "云端扩展会先补同义词与相关知识点，再融合排序。"
                 : "关键词模式在本地全文匹配，不依赖 AI 接口。")
                .font(.caption2)
                .foregroundStyle(.secondary)
                .multilineTextAlignment(.center)
                .padding(.horizontal, 24)
        }
        .padding(.top, 60)
    }

    private func resultRow(_ result: SemanticResult) -> some View {
        GlassCard(radius: 16, padding: 12, level: .regular) {
            VStack(alignment: .leading, spacing: 6) {
                HStack(spacing: 6) {
                    SubjectBadge(subject: result.subject)

                    Text(sourceLabel(result))
                        .font(.caption2)
                        .foregroundStyle(.secondary)
                        .lineLimit(1)

                    Spacer(minLength: 4)

                    Text("相关度 \(percentText(result.score))")
                        .font(.caption2.weight(.semibold))
                        .padding(.horizontal, 7)
                        .padding(.vertical, 3)
                        .background(
                            Capsule().fill(AppTheme.accent(colorScheme).opacity(0.16))
                        )
                        .foregroundStyle(AppTheme.accent(colorScheme))
                }

                Text(result.title)
                    .font(.subheadline.weight(.semibold))
                    .foregroundStyle(.primary)
                    .lineLimit(2)
                    .multilineTextAlignment(.leading)

                if !result.snippet.isEmpty {
                    Text(result.snippet)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .lineLimit(2)
                        .multilineTextAlignment(.leading)
                }

                HStack(spacing: 6) {
                    if !result.relevanceNote.isEmpty {
                        Text(result.relevanceNote)
                            .font(.caption2.weight(.medium))
                            .foregroundStyle(AppTheme.accent(colorScheme))
                    }
                    if !result.matchedTerms.isEmpty {
                        Text("命中：" + result.matchedTerms.joined(separator: " · "))
                            .font(.caption2)
                            .foregroundStyle(.secondary)
                            .lineLimit(1)
                    }
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
        }
    }

    @ViewBuilder
    private func destination(for result: SemanticResult) -> some View {
        if let material = result.material {
            MaterialDetailView(materialId: material.id, initialMaterial: material)
        } else if let mistake = result.mistake {
            MistakeDetailView(mistakeId: mistake.id, initialMistake: mistake)
        } else {
            EmptyStateView(icon: "questionmark.folder", title: "内容不可用", message: "该条目缺少可展示的数据。")
        }
    }

    private func sourceLabel(_ result: SemanticResult) -> String {
        switch result.kind {
        case .materialPage:
            if let material = result.material, let page = result.page {
                return "资料《\(material.title)》第\(page.pageIndex + 1)页"
            }
            return "资料"
        case .mistake:
            return "错题"
        }
    }

    private func percentText(_ score: Double) -> String {
        let value = Int((max(0, min(1, score)) * 100).rounded())
        return "\(value)%"
    }

    // MARK: - Actions

    private func startSearch() {
        performSearch(using: mode)
    }

    private func performSearch(using searchMode: SearchMode) {
        let trimmed = query.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return }

        searchTask?.cancel()
        searchTask = nil
        isSearching = false
        backendNote = ""

        switch searchMode {
        case .keyword:
            expandedTerms = []
            results = SemanticSearchService.keywordSearch(query: trimmed, database: database)
            hasSearched = true
            isSearching = false

        case .onDevice:
            expandedTerms = []
            results = []
            hasSearched = false
            isSearching = true
            // 检索前顺手对账索引（后台，不阻塞本次结果）
            indexer.schedule(database: database, delaySeconds: 0)

            searchTask = Task { @MainActor in
                let outcome = await SemanticSearchService.hybridSearch(
                    query: trimmed, terms: [trimmed], database: database)
                guard !Task.isCancelled else { return }
                results = outcome.results
                backendNote = outcome.backendNote
                hasSearched = true
                isSearching = false
            }

        case .cloud:
            let config = AIConfig.load()
            guard config.isConfigured else {
                showNotConfiguredAlert = true
                return
            }

            expandedTerms = []
            results = []
            hasSearched = false
            isSearching = true

            searchTask = Task { @MainActor in
                do {
                    let terms = try await SemanticSearchService.expandQuery(
                        trimmed,
                        config: config,
                        database: database
                    )
                    guard !Task.isCancelled else { return }
                    expandedTerms = terms

                    let outcome = await SemanticSearchService.hybridSearch(
                        query: trimmed, terms: terms, database: database)
                    guard !Task.isCancelled else { return }
                    results = outcome.results
                    backendNote = "云端扩展词已参与排序。" + outcome.backendNote
                    hasSearched = true
                    isSearching = false
                } catch {
                    guard !Task.isCancelled else { return }
                    isSearching = false
                    hasSearched = true
                    errorMessage = error.localizedDescription
                    showErrorAlert = true
                }
            }
        }
    }

    private func cancelSearch() {
        searchTask?.cancel()
        searchTask = nil
        isSearching = false
        hasSearched = true
    }
}
