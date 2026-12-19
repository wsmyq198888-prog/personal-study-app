import SwiftUI

// MARK: - 诊断页（S00：失败记录 / 一键导出诊断报告 / 清空）

struct DiagnosticLogView: View {
    @EnvironmentObject private var database: AppDatabase
    @State private var entries: [DiagnosticEntry] = []
    @State private var showShare = false
    @State private var showClearConfirm = false
    @State private var failuresOnly = false

    private var failures: [DiagnosticEntry] {
        entries.filter { DiagnosticLog.isFailure($0) }
    }

    private var visibleEntries: [DiagnosticEntry] {
        failuresOnly ? failures : entries
    }

    var body: some View {
        List {
            headerSection
            if !failuresOnly {
                failureSection
            }
            allSection
        }
        .navigationTitle("诊断")
        .navigationBarTitleDisplayMode(.inline)
        .onAppear { reload() }
        .sheet(isPresented: $showShare) {
            ShareSheet(items: [DiagnosticLog.exportText(database: database)])
        }
        .confirmationDialog("清空全部诊断日志？", isPresented: $showClearConfirm, titleVisibility: .visible) {
            Button("清空", role: .destructive) {
                DiagnosticLog.clear(database: database)
                reload()
            }
            Button("取消", role: .cancel) {}
        } message: {
            Text("只删日志，不影响学习数据。")
        }
    }

    @ViewBuilder
    private var headerSection: some View {
        Section {
            Text("记录导入、识别、整理、建库、错题分析、AI 请求等关键步骤的任务编号、阶段、耗时、模型和失败原因，返回内容只留截断片段。不记录密钥和完整图片，也不会自动上传。出问题时一键导出诊断报告发给开发者就能定位。")
                .font(.footnote)
                .foregroundStyle(.secondary)
            HStack {
                Button {
                    showShare = true
                } label: {
                    Label("一键导出诊断报告", systemImage: "square.and.arrow.up")
                }
                .disabled(entries.isEmpty)
                Spacer()
                Button(role: .destructive) {
                    showClearConfirm = true
                } label: {
                    Label("清空", systemImage: "trash")
                }
                .disabled(entries.isEmpty)
            }
            Toggle("只看失败记录", isOn: $failuresOnly)
        }
    }

    @ViewBuilder
    private var failureSection: some View {
        Section("失败记录（\(failures.count)）") {
            if failures.isEmpty {
                Text("暂无失败记录。断网、文件读不出、AI 返回格式不对等失败都会记在这里，强制退出 App 后也还在。")
                    .font(.footnote)
                    .foregroundStyle(.secondary)
            } else {
                ForEach(failures) { entry in
                    entryRow(entry)
                }
            }
        }
    }

    @ViewBuilder
    private var allSection: some View {
        if entries.isEmpty {
            Section {
                Text("还没有日志。导入一份资料或分析一道错题后，这里会留下记录。")
                    .foregroundStyle(.secondary)
            }
        } else {
            Section(failuresOnly ? "失败记录明细" : "最近 \(visibleEntries.count) 条") {
                ForEach(visibleEntries) { entry in
                    entryRow(entry)
                }
            }
        }
    }

    @ViewBuilder
    private func entryRow(_ entry: DiagnosticEntry) -> some View {
        VStack(alignment: .leading, spacing: 3) {
            HStack(spacing: 6) {
                if DiagnosticLog.isFailure(entry) {
                    Image(systemName: "exclamationmark.triangle.fill")
                        .font(.caption)
                        .foregroundStyle(.red)
                }
                Text(entry.stage)
                    .font(.subheadline.weight(.semibold))
                if !entry.errorType.isEmpty {
                    Text(entry.errorType)
                        .font(.caption2.weight(.semibold))
                        .padding(.horizontal, 6)
                        .padding(.vertical, 2)
                        .background(Capsule().fill(Color.orange.opacity(0.2)))
                        .foregroundStyle(.orange)
                }
                Spacer()
                Text(timeText(entry.createdAt))
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
            if !entry.message.isEmpty {
                Text(entry.message)
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
            HStack(spacing: 10) {
                if entry.durationMs > 0 {
                    Text("耗时 \(entry.durationMs)ms")
                }
                if !entry.model.isEmpty {
                    Text(entry.model)
                }
                if !entry.taskId.isEmpty {
                    Text("任务 \(entry.taskId)")
                        .lineLimit(1)
                        .textSelection(.enabled)
                }
            }
            .font(.caption2)
            .foregroundStyle(.tertiary)
            if !entry.snippet.isEmpty {
                Text(entry.snippet)
                    .font(.caption2.monospaced())
                    .foregroundStyle(.secondary)
                    .lineLimit(3)
            }
        }
        .padding(.vertical, 2)
    }

    private func reload() {
        entries = DiagnosticLog.fetchAll(database: database)
    }

    private func timeText(_ date: Date) -> String {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "zh_CN")
        formatter.dateFormat = "M月d日 HH:mm:ss"
        return formatter.string(from: date)
    }
}

// MARK: - 重签防丢指引

struct ReSignGuideView: View {
    var body: some View {
        List {
            Section("最重要的一条") {
                Label("重签时直接覆盖安装，千万不要先删 App。删掉 App，本地资料、错题和复习记录会一起没了。", systemImage: "exclamationmark.triangle.fill")
                    .foregroundStyle(.orange)
                    .fixedSize(horizontal: false, vertical: true)
            }
            Section("重签前（5 分钟）") {
                step(1, "回到设置页，点「导出备份」，把备份文件存到 iCloud 云盘或发到微信文件传输助手存好。")
                step(2, "确认备份文件大小不是 0，能正常打开看到内容再继续。")
                step(3, "记住：AI 密钥只存手机钥匙串，不在备份里。覆盖安装一般保留，万一要重新填，提前把密钥存好。")
            }
            Section("重签时") {
                step(1, "用全能签等工具对新安装包签名后，直接覆盖安装，不要卸载旧版。")
                step(2, "覆盖安装完成先打开 App，检查资料、错题、复习记录都在，再放心使用。")
                step(3, "如果提示签名过期打不开，也不要删 App，先重签覆盖安装。")
            }
            Section("万一数据不见了") {
                step(1, "打开设置页点「导入备份」，选重签前导出的备份文件。")
                step(2, "导入会覆盖当前数据，导入前先确认选的是最新那份备份。")
                step(3, "导入后检查资料页数和错题数对不对，再重新填 AI 密钥（如需要）。")
            }
            Section {
                Text("建议每周导出一次备份，导入新教辅或大批错题后也顺手备份一次。设置页和今天页会在太久没备份时提醒你。")
                    .font(.footnote)
                    .foregroundStyle(.secondary)
            }
        }
        .navigationTitle("重签防丢指引")
        .navigationBarTitleDisplayMode(.inline)
    }

    private func step(_ index: Int, _ text: String) -> some View {
        HStack(alignment: .top, spacing: 10) {
            Text("\(index)")
                .font(.caption.weight(.bold))
                .frame(width: 22, height: 22)
                .background(Circle().fill(Color.accentColor.opacity(0.18)))
                .foregroundStyle(Color.accentColor)
            Text(text)
                .fixedSize(horizontal: false, vertical: true)
        }
        .padding(.vertical, 2)
    }
}

// MARK: - 公式测试用例（设置内，一眼看全 5 类）

struct FormulaTestView: View {
    private struct CaseGroup: Identifiable {
        var id: String { title }
        var title: String
        var note: String
        var formulas: [String]
    }

    private let groups: [CaseGroup] = [
        CaseGroup(title: "1. 多层分式", note: "嵌套分式应完整显示，不空白、不错位。",
                  formulas: ["$\\frac{\\frac{a}{b}+\\frac{c}{d}}{\\frac{e}{f}}$",
                             "$\\frac{x^2-1}{x+1}=x-1$"]),
        CaseGroup(title: "2. 矩阵（降级预期）", note: "SwiftMath 对矩阵环境支持有限，这里应回退显示原文加提示，而不是空白。",
                  formulas: ["$\\begin{pmatrix}1&2\\\\3&4\\end{pmatrix}$"]),
        CaseGroup(title: "3. 化学方程式", note: "箭头、条件、可逆号、离子上下标应可读。",
                  formulas: ["$2H_2+O_2\\xrightarrow{点燃}2H_2O$",
                             "$SO_4^{2-}$ 与 $NH_3+H_2O\\rightleftharpoons NH_3\\cdot H_2O$"]),
        CaseGroup(title: "4. 上下标嵌套", note: "多层上下标不应重叠丢失。",
                  formulas: ["$x_{i_{j}}^{2}$", "$a^{b^{c}}$", "$\\sum_{i=1}^{n} i = \\frac{n(n+1)}{2}$"]),
        CaseGroup(title: "5. 根式 / 积分 / 极限 / 向量", note: "常用理科符号应正常渲染，中文混排不乱。",
                  formulas: ["$\\sqrt{\\sqrt{x}+1}$",
                             "$\\int_0^1 x^2 dx = \\frac{1}{3}$",
                             "$\\lim_{x\\to 0}\\frac{\\sin x}{x}=1$",
                             "向量 $\\vec{v}$ 与集合 $A\\cap B$、希腊字母 $\\alpha+\\beta=\\pi$"])
    ]

    var body: some View {
        List {
            Section {
                Text("逐条看：能正常显示公式最好；显示不了的应回退为可读原文并带「公式降级显示」提示，绝不应该是空白。发现空白或乱码，截图并导出诊断日志反馈。")
                    .font(.footnote)
                    .foregroundStyle(.secondary)
            }
            ForEach(groups) { group in
                Section(group.title) {
                    Text(group.note)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                    ForEach(Array(group.formulas.enumerated()), id: \.offset) { _, formula in
                        VStack(alignment: .leading, spacing: 6) {
                            LatexTextView(text: formula, fontSize: 17)
                            Text(formula)
                                .font(.caption2.monospaced())
                                .foregroundStyle(.tertiary)
                        }
                        .padding(.vertical, 2)
                    }
                }
            }
        }
        .navigationTitle("公式测试")
        .navigationBarTitleDisplayMode(.inline)
    }
}
