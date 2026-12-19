import SwiftUI

// MARK: - 阶段2·内容可信共用视图：核验徽章 / 考点选择 / 批量重分类预览确认

struct VerifyBadge: View {
    let status: VerifyStatus

    var body: some View {
        HStack(spacing: 4) {
            Image(systemName: icon)
                .font(.system(size: 10, weight: .semibold))
            Text(status.rawValue)
                .font(.caption2.weight(.semibold))
        }
        .foregroundStyle(color)
        .padding(.horizontal, 8)
        .padding(.vertical, 4)
        .background(Capsule().fill(color.opacity(0.14)))
    }

    private var icon: String {
        switch status {
        case .pending: return "hourglass"
        case .confirmed: return "checkmark.seal.fill"
        case .corrected: return "pencil.circle.fill"
        }
    }

    private var color: Color {
        switch status {
        case .pending: return .orange
        case .confirmed: return .green
        case .corrected: return .blue
        }
    }
}

/// 主考点选择（Form 内 Picker）：待归类 + 该科全部考点（路径显示）
struct PrimaryNodePicker: View {
    @EnvironmentObject private var database: AppDatabase
    let subject: Subject
    @Binding var primaryNodeId: String
    @State private var nodes: [KnowledgeNode] = []

    var body: some View {
        Picker("主考点", selection: $primaryNodeId) {
            Text("待归类").tag("")
            ForEach(nodes) { node in
                Text(KnowledgeTree.pathText(database: database, nodeId: node.id))
                    .tag(node.id)
            }
        }
        .onAppear {
            nodes = KnowledgeTree.examNodes(database: database, subject: subject)
        }
        .onChange(of: subject) { _, newSubject in
            nodes = KnowledgeTree.examNodes(database: database, subject: newSubject)
            if !primaryNodeId.isEmpty && !nodes.contains(where: { $0.id == primaryNodeId }) {
                primaryNodeId = ""
            }
        }
    }
}

/// 次考点多选（最多 3 个）
struct SecondaryNodePickerView: View {
    @EnvironmentObject private var database: AppDatabase
    @Environment(\.dismiss) private var dismiss
    let subject: Subject
    @Binding var secondaryNodeIds: [String]
    @State private var nodes: [KnowledgeNode] = []
    @State private var searchText = ""

    var body: some View {
        NavigationStack {
            List {
                Section {
                    Text("已选 \(secondaryNodeIds.count)/3 个次考点")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
                ForEach(filteredNodes) { node in
                    Button {
                        toggle(node.id)
                    } label: {
                        HStack {
                            VStack(alignment: .leading, spacing: 2) {
                                Text(node.name)
                                    .foregroundStyle(.primary)
                                Text(KnowledgeTree.pathText(database: database, nodeId: node.id))
                                    .font(.caption2)
                                    .foregroundStyle(.secondary)
                            }
                            Spacer()
                            if secondaryNodeIds.contains(node.id) {
                                Image(systemName: "checkmark.circle.fill")
                                    .foregroundStyle(.green)
                            }
                        }
                    }
                    .buttonStyle(.plain)
                }
            }
            .navigationTitle("选择次考点")
            .navigationBarTitleDisplayMode(.inline)
            .searchable(text: $searchText, prompt: "搜索考点")
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    Button("完成") { dismiss() }
                }
            }
            .onAppear {
                nodes = KnowledgeTree.examNodes(database: database, subject: subject)
            }
        }
    }

    private var filteredNodes: [KnowledgeNode] {
        let query = searchText.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !query.isEmpty else { return nodes }
        return nodes.filter { $0.name.contains(query) || $0.keywords.contains(query) }
    }

    private func toggle(_ id: String) {
        if let index = secondaryNodeIds.firstIndex(of: id) {
            secondaryNodeIds.remove(at: index)
        } else if secondaryNodeIds.count < 3 {
            secondaryNodeIds.append(id)
        }
    }
}

/// 批量重分类：先预览清单，用户确认后才落库（不静默批量改）
struct ReclassifyPreviewView: View {
    @EnvironmentObject private var database: AppDatabase
    @Environment(\.dismiss) private var dismiss
    @State private var proposals: [ReclassifyProposal] = []
    @State private var selectedIds: Set<String> = []
    @State private var appliedMessage = ""

    var body: some View {
        NavigationStack {
            List {
                if proposals.isEmpty {
                    Section {
                        Text("没有能自动匹配的待归类题目。匹配不上的不会乱挂，可在题目详情里手动校正主考点。")
                            .font(.subheadline)
                            .foregroundStyle(.secondary)
                    }
                } else {
                    Section {
                        Text("下面是本地按关键词匹配出的归类建议，勾选后点「确认应用」才生效，不会自动改。")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                    ForEach(proposals) { proposal in
                        Button {
                            toggle(proposal.id)
                        } label: {
                            HStack(alignment: .top, spacing: 10) {
                                Image(systemName: selectedIds.contains(proposal.id)
                                      ? "checkmark.circle.fill" : "circle")
                                    .foregroundStyle(selectedIds.contains(proposal.id) ? .green : .secondary)
                                VStack(alignment: .leading, spacing: 3) {
                                    Text(proposal.questionSummary.isEmpty ? "（无题干）" : proposal.questionSummary)
                                        .font(.subheadline)
                                        .foregroundStyle(.primary)
                                        .lineLimit(2)
                                        .multilineTextAlignment(.leading)
                                    Text("\(proposal.subjectRaw) · \(proposal.entityKind == "mistake" ? "错题" : "题库") → 主考点：\(proposal.primaryNodeName)")
                                        .font(.caption)
                                        .foregroundStyle(.secondary)
                                    Text(KnowledgeTree.pathText(database: database, nodeId: proposal.primaryNodeId))
                                        .font(.caption2)
                                        .foregroundStyle(.secondary)
                                }
                                Spacer()
                            }
                        }
                        .buttonStyle(.plain)
                    }
                }
                if !appliedMessage.isEmpty {
                    Section {
                        Text(appliedMessage)
                            .font(.subheadline)
                            .foregroundStyle(.green)
                    }
                }
            }
            .navigationTitle("待归类重分类预览")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("关闭") { dismiss() }
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button("确认应用（\(selectedIds.count)）") {
                        applySelected()
                    }
                    .disabled(selectedIds.isEmpty)
                }
            }
            .onAppear {
                proposals = KnowledgeTree.reclassifyPreview(database: database)
                selectedIds = Set(proposals.map { $0.id })
            }
        }
    }

    private func toggle(_ id: String) {
        if selectedIds.contains(id) {
            selectedIds.remove(id)
        } else {
            selectedIds.insert(id)
        }
    }

    private func applySelected() {
        let chosen = proposals.filter { selectedIds.contains($0.id) }
        let applied = KnowledgeTree.applyReclassify(database: database, proposals: chosen)
        appliedMessage = "已应用 \(applied) 条归类。"
        proposals = KnowledgeTree.reclassifyPreview(database: database)
        selectedIds = Set(proposals.map { $0.id })
    }
}

// MARK: - 核验确认动作

enum ContentTrustActions {
    static func confirmMistake(database: AppDatabase, mistakeId: String) {
        _ = try? database.agentWrite { db in
            // S08：用户确认未验证变式题后放行进正式复习（从未复习的今天入队）
            try db.execute(sql: """
                UPDATE mistakes SET verifyStatus = '已确认',
                variantState = CASE WHEN variantState = '未验证' THEN '已验证' ELSE variantState END,
                nextReviewDate = CASE WHEN variantState = '未验证' AND reviewCount = 0
                                      THEN ? ELSE nextReviewDate END,
                updatedAt = ? WHERE id = ?
                """,
                           arguments: [Calendar.current.startOfDay(for: Date()), Date(), mistakeId])
        }
        database.bumpDataVersion()
    }

    static func confirmBankQuestion(database: AppDatabase, questionId: String) {
        _ = try? database.agentWrite { db in
            try db.execute(sql: "UPDATE question_bank SET verifyStatus = '已确认', updatedAt = ? WHERE id = ?",
                           arguments: [Date(), questionId])
        }
        database.bumpDataVersion()
    }

    static func confirmKnowledge(database: AppDatabase, entryId: String) {
        _ = try? database.agentWrite { db in
            try db.execute(sql: "UPDATE knowledge_base SET verifyStatus = '已确认', updatedAt = ? WHERE id = ?",
                           arguments: [Date(), entryId])
        }
        database.bumpDataVersion()
    }
}
