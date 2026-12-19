import SwiftUI
import UIKit
import Foundation
import PhotosUI
import PDFKit

struct ExamSplitView: View {
    @EnvironmentObject private var database: AppDatabase
    @Environment(\.dismiss) private var dismiss
    @Environment(\.colorScheme) private var colorScheme

    @State private var pages: [UIImage] = []
    @State private var pageIndex: Int = 0
    @State private var items: [SplitItem] = []
    @State private var defaultSubject: Subject = .math

    @State private var showingScanner = false
    @State private var showingFilePicker = false
    @State private var showingManualCrop = false
    @State private var photoPickerItems: [PhotosPickerItem] = []
    @State private var zoomImage: UIImage?

    @State private var alertPayload: AlertPayload?

    @State private var isSplitting = false
    @State private var splitProgressText = ""
    @State private var splitTask: Task<Void, Never>?
    @State private var splitGeneration = UUID()

    @State private var isSaving = false
    @State private var saveProgressText = ""
    @State private var saveCompleted = false
    @State private var savedMessage = ""

    private var accentColor: Color {
        AppTheme.accent(colorScheme)
    }

    private var currentPageImage: UIImage? {
        guard pages.indices.contains(pageIndex) else { return nil }
        return pages[pageIndex]
    }

    private var currentPageItems: [SplitItem] {
        items
            .filter { $0.pageIndex == pageIndex }
            .sorted { splitItemSort($0, $1) }
    }

    private var selectedCount: Int {
        items.filter { $0.selected }.count
    }

    private var primaryButtonTitle: String {
        if isSaving { return "正在保存…" }
        if saveCompleted { return "完成" }
        return "存入错题本（已选 \(selectedCount) 题）"
    }

    private var isPrimaryButtonDisabled: Bool {
        if isSaving { return true }
        if saveCompleted { return false }
        return selectedCount == 0
    }

    private var zoomSheetBinding: Binding<Bool> {
        Binding(
            get: { zoomImage != nil },
            set: { newValue in
                if !newValue { zoomImage = nil }
            }
        )
    }

    var body: some View {
        NavigationStack {
            ZStack {
                AuroraBackground()

                ScrollView {
                    VStack(alignment: .leading, spacing: 16) {
                        sourceSection

                        if let page = currentPageImage {
                            aiSection(page: page)
                            previewSection(page: page)
                            questionListSection
                        } else {
                            emptyStateSection
                        }
                    }
                    .padding(.horizontal, 16)
                    .padding(.top, 10)
                    .padding(.bottom, isSaving ? 150 : 118)
                }
                .scrollIndicators(.hidden)
                .scrollDismissesKeyboard(.interactively)
            }
            .navigationTitle("试卷切题")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("关闭") {
                        cancelAISplit()
                        dismiss()
                    }
                }
            }
            .tint(accentColor)
            .safeAreaInset(edge: .bottom) {
                bottomBar
            }
            .sheet(isPresented: $showingScanner) {
                DocumentScannerView(
                    onFinish: { images in
                        showingScanner = false
                        addPages(images)
                    },
                    onCancel: {
                        showingScanner = false
                    }
                )
            }
            .sheet(isPresented: $showingFilePicker) {
                DocumentPickerView(
                    onPick: { urls in
                        showingFilePicker = false
                        Task {
                            await importFiles(urls)
                        }
                    },
                    onCancel: {
                        showingFilePicker = false
                    }
                )
            }
            .sheet(isPresented: $showingManualCrop) {
                if let pageImage = currentPageImage {
                    ImageCropView(
                        image: pageImage,
                        onCrop: { croppedImage in
                            addManualItem(croppedImage: croppedImage)
                            showingManualCrop = false
                        },
                        onCancel: {
                            showingManualCrop = false
                        }
                    )
                } else {
                    NavigationStack {
                        VStack(spacing: 12) {
                            Image(systemName: "doc.text.magnifyingglass")
                                .font(.largeTitle)
                                .foregroundStyle(.secondary)
                            Text("请先添加试卷页")
                                .font(.headline)
                            Text("添加试卷页后，可手动框选题目并补入当前页。")
                                .font(.subheadline)
                                .foregroundStyle(.secondary)
                                .multilineTextAlignment(.center)
                        }
                        .padding()
                        .navigationTitle("手动补题")
                        .toolbar {
                            ToolbarItem(placement: .cancellationAction) {
                                Button("关闭") {
                                    showingManualCrop = false
                                }
                            }
                        }
                    }
                }
            }
            .sheet(isPresented: zoomSheetBinding) {
                if let image = zoomImage {
                    NavigationStack {
                        ZStack {
                            Color.black.ignoresSafeArea()
                            ZoomImageView(image: image)
                        }
                        .toolbar {
                            ToolbarItem(placement: .cancellationAction) {
                                Button("关闭") {
                                    zoomImage = nil
                                }
                            }
                        }
                    }
                }
            }
            .alert(item: $alertPayload) { payload in
                Alert(
                    title: Text(payload.title),
                    message: Text(payload.message),
                    dismissButton: .default(Text("好"))
                )
            }
            .onChange(of: photoPickerItems) { _, newItems in
                guard !newItems.isEmpty else { return }
                Task {
                    await importPhotos(newItems)
                }
            }
        }
    }

    private var sourceSection: some View {
        GlassCard(radius: 20, padding: 16, level: .hero) {
            VStack(alignment: .leading, spacing: 14) {
                HStack(spacing: 10) {
                    Label("1  选择试卷页", systemImage: "doc.on.doc")
                        .font(.headline)
                    Spacer()
                    if !pages.isEmpty {
                        Text("\(pages.count) 页")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                }

                HStack(spacing: 10) {
                    Button {
                        showingScanner = true
                    } label: {
                        entryButtonLabel(title: "扫描试卷", icon: "doc.viewfinder")
                    }
                    .buttonStyle(PressableButtonStyle())

                    PhotosPicker(
                        selection: $photoPickerItems,
                        maxSelectionCount: 10,
                        matching: .images
                    ) {
                        entryButtonLabel(title: "相册选择", icon: "photo.on.rectangle")
                    }
                    .buttonStyle(PressableButtonStyle())

                    Button {
                        showingFilePicker = true
                    } label: {
                        entryButtonLabel(title: "从文件选择", icon: "folder")
                    }
                    .buttonStyle(PressableButtonStyle())
                }

                HStack {
                    Text("默认科目")
                        .font(.subheadline)
                        .foregroundStyle(.secondary)
                    Spacer()
                    Picker("默认科目", selection: defaultSubjectRawBinding) {
                        ForEach(Subject.allCases, id: \.rawValue) { subject in
                            Text(subject.rawValue).tag(subject.rawValue)
                        }
                    }
                    .pickerStyle(.menu)
                }

                if pages.isEmpty {
                    Text("还没有试卷页。可以先扫描、从相册选择，或从文件导入图片 / PDF。")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                } else {
                    thumbnailStrip

                    HStack(spacing: 10) {
                        Text("当前第 \(pageIndex + 1) 页")
                            .font(.caption)
                            .foregroundStyle(.secondary)

                        Spacer()

                        Button(role: .destructive) {
                            deleteCurrentPage()
                        } label: {
                            Label("删除当前页", systemImage: "trash")
                                .font(.caption)
                        }
                    }
                }
            }
        }
    }

    private func entryButtonLabel(title: String, icon: String) -> some View {
        VStack(spacing: 7) {
            Image(systemName: icon)
                .font(.title3)
            Text(title)
                .font(.caption)
                .lineLimit(1)
                .minimumScaleFactor(0.8)
        }
        .frame(maxWidth: .infinity)
        .padding(.vertical, 11)
        .background(
            RoundedRectangle(cornerRadius: 13, style: .continuous)
                .fill(Color.primary.opacity(0.06))
        )
        .overlay(
            RoundedRectangle(cornerRadius: 13, style: .continuous)
                .stroke(Color.primary.opacity(0.08), lineWidth: 1)
        )
    }

    private var thumbnailStrip: some View {
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: 10) {
                ForEach(pages.indices, id: \.self) { index in
                    Button {
                        pageIndex = index
                    } label: {
                        Image(uiImage: pages[index])
                            .resizable()
                            .scaledToFill()
                            .frame(width: 66, height: 86)
                            .clipShape(RoundedRectangle(cornerRadius: 10, style: .continuous))
                            .overlay(
                                RoundedRectangle(cornerRadius: 10, style: .continuous)
                                    .stroke(
                                        index == pageIndex ? accentColor : Color.primary.opacity(0.12),
                                        lineWidth: index == pageIndex ? 2 : 1
                                    )
                            )
                            .overlay(alignment: .bottomTrailing) {
                                Text("\(index + 1)")
                                    .font(.caption2.bold())
                                    .padding(.horizontal, 6)
                                    .padding(.vertical, 3)
                                    .background(
                                        Capsule()
                                            .fill(.ultraThinMaterial)
                                    )
                                    .padding(4)
                            }
                    }
                    .buttonStyle(.plain)
                }
            }
            .padding(.vertical, 2)
        }
        .frame(height: 92)
    }

    private var emptyStateSection: some View {
        GlassCard(radius: 18, padding: 16, level: .regular) {
            VStack(alignment: .leading, spacing: 13) {
                Label("三步完成试卷切题", systemImage: "sparkles")
                    .font(.headline)

                stepRow("1", "选择、扫描或从文件导入试卷页")
                stepRow("2", "点击 AI 切题，或手动框选补题")
                stepRow("3", "核对题目后批量存入错题本")

                Text("当前还没有试卷页，请从上方入口添加。")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .padding(.top, 2)
            }
        }
    }

    private func stepRow(_ index: String, _ text: String) -> some View {
        HStack(alignment: .top, spacing: 10) {
            Text(index)
                .font(.caption.bold())
                .frame(width: 22, height: 22)
                .background(
                    Circle()
                        .fill(accentColor.opacity(0.16))
                )
            Text(text)
                .font(.subheadline)
                .foregroundStyle(.secondary)
        }
    }

    private func aiSection(page: UIImage) -> some View {
        GlassCard(
            radius: 18,
            padding: 16,
            level: .regular,
            glow: isSplitting ? accentColor.opacity(0.36) : nil
        ) {
            VStack(alignment: .leading, spacing: 12) {
                HStack(spacing: 10) {
                    Label("2  AI 切题", systemImage: "wand.and.stars")
                        .font(.headline)
                    Spacer()
                    if isSplitting {
                        Button("取消") {
                            cancelAISplit()
                        }
                        .font(.caption)
                        .foregroundStyle(.secondary)
                    }
                }

                HStack(spacing: 10) {
                    Button {
                        startAISplit()
                    } label: {
                        Label(
                            isSplitting ? "正在识别" : "AI 切题当前页",
                            systemImage: "sparkles"
                        )
                        .font(.subheadline.bold())
                        .frame(maxWidth: .infinity)
                        .padding(.vertical, 11)
                        .background(
                            RoundedRectangle(cornerRadius: 13, style: .continuous)
                                .fill(accentColor.opacity(isSplitting ? 0.18 : 0.16))
                        )
                        .overlay(
                            RoundedRectangle(cornerRadius: 13, style: .continuous)
                                .stroke(accentColor.opacity(0.35), lineWidth: 1)
                        )
                    }
                    .buttonStyle(PressableButtonStyle())
                    .disabled(isSplitting)

                    Button {
                        showingManualCrop = true
                    } label: {
                        Label("手动补题", systemImage: "crop")
                            .font(.subheadline.bold())
                            .frame(maxWidth: .infinity)
                            .padding(.vertical, 11)
                            .background(
                                RoundedRectangle(cornerRadius: 13, style: .continuous)
                                    .fill(Color.primary.opacity(0.06))
                            )
                            .overlay(
                                RoundedRectangle(cornerRadius: 13, style: .continuous)
                                    .stroke(Color.primary.opacity(0.10), lineWidth: 1)
                            )
                    }
                    .buttonStyle(PressableButtonStyle())
                }

                if !splitProgressText.isEmpty {
                    HStack(spacing: 8) {
                        if isSplitting {
                            ProgressView()
                                .controlSize(.small)
                        }
                        Text(splitProgressText)
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                }

                Text("会识别当前页的选择题、填空题、解答题；选择题题干包含选项。识别后可逐题修正。")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
        }
    }

    private func previewSection(page: UIImage) -> some View {
        GlassCard(radius: 18, padding: 12, level: .regular) {
            VStack(alignment: .leading, spacing: 10) {
                HStack {
                    Text("整页预览")
                        .font(.headline)
                    Spacer()
                    Text("点击框切换选中")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }

                GeometryReader { proxy in
                    let container = proxy.size
                    let displayedRect = aspectFitRect(imageSize: page.size, in: container)

                    ZStack(alignment: .topLeading) {
                        Image(uiImage: page)
                            .resizable()
                            .scaledToFit()
                            .frame(width: container.width, height: container.height)

                        ForEach(currentPageItems) { item in
                            let frame = displayRect(for: item.rect, displayedRect: displayedRect)

                            Button {
                                toggleSelection(item.id)
                            } label: {
                                RoundedRectangle(cornerRadius: 5, style: .continuous)
                                    .fill(
                                        item.selected
                                        ? accentColor.opacity(0.22)
                                        : Color.gray.opacity(0.16)
                                    )
                                    .overlay(
                                        RoundedRectangle(cornerRadius: 5, style: .continuous)
                                            .stroke(
                                                item.selected ? accentColor : Color.gray.opacity(0.75),
                                                lineWidth: 1.5
                                            )
                                    )
                                    .overlay(alignment: .topLeading) {
                                        Text(item.number)
                                            .font(.caption2.bold())
                                            .foregroundStyle(.white)
                                            .padding(.horizontal, 5)
                                            .padding(.vertical, 2)
                                            .background(
                                                Capsule()
                                                    .fill(item.selected ? accentColor : Color.gray)
                                            )
                                            .padding(2)
                                    }
                            }
                            .buttonStyle(.plain)
                            .frame(width: frame.width, height: frame.height)
                            .position(x: frame.midX, y: frame.midY)
                        }
                    }
                }
                .aspectRatio(page.size.width / max(page.size.height, 1), contentMode: .fit)
                .frame(maxWidth: .infinity)
            }
        }
    }

    private var questionListSection: some View {
        GlassCard(radius: 20, padding: 16, level: .hero) {
            VStack(alignment: .leading, spacing: 12) {
                HStack {
                    Label("3  校对题目", systemImage: "list.bullet.rectangle")
                        .font(.headline)
                    Spacer()
                    Text("当前页 \(currentPageItems.count) 题")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }

                if currentPageItems.isEmpty {
                    Text("当前页暂无切题结果。可以点击 AI 切题，或使用手动补题框选题目。")
                        .font(.subheadline)
                        .foregroundStyle(.secondary)
                        .padding(.vertical, 4)
                } else {
                    ForEach(currentPageItems) { item in
                        splitItemCard(for: item.id)
                    }
                }
            }
        }
    }

    @ViewBuilder
    private func splitItemCard(for id: UUID) -> some View {
        if let item = items.first(where: { $0.id == id }) {
            GlassCard(
                radius: 16,
                padding: 12,
                level: .regular,
                glow: item.selected ? accentColor.opacity(0.30) : nil
            ) {
                splitItemCardContent(item: item)
            }
        }
    }

    private func splitItemCardContent(item: SplitItem) -> some View {
        let thumb = previewImage(for: item)
        let selectedBinding = itemBinding(for: item.id, keyPath: \.selected, fallback: false)
        let textBinding = itemBinding(for: item.id, keyPath: \.text, fallback: "")
        let knowledgeBinding = itemBinding(for: item.id, keyPath: \.knowledgePoint, fallback: "")
        let subjectBinding = subjectRawBinding(for: item.id)
        let errorReasonBinding = errorReasonRawBinding(for: item.id)

        return VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 9) {
                Button {
                    selectedBinding.wrappedValue.toggle()
                } label: {
                    Image(systemName: item.selected ? "checkmark.square.fill" : "square")
                        .font(.title3)
                        .foregroundStyle(item.selected ? accentColor : Color.secondary)
                }
                .buttonStyle(.plain)

                Text(item.number)
                    .font(.headline)

                Text(item.subject.rawValue)
                    .font(.caption2.bold())
                    .padding(.horizontal, 8)
                    .padding(.vertical, 4)
                    .background(
                        Capsule()
                            .fill(accentColor.opacity(0.14))
                    )

                Spacer()

                if !item.selected {
                    Text("未选")
                        .font(.caption2)
                        .foregroundStyle(.secondary)
                }
            }

            HStack(alignment: .top, spacing: 12) {
                Button {
                    if let thumb {
                        zoomImage = thumb
                    }
                } label: {
                    Group {
                        if let thumb {
                            Image(uiImage: thumb)
                                .resizable()
                                .scaledToFill()
                        } else {
                            ZStack {
                                Color.primary.opacity(0.06)
                                Image(systemName: "photo")
                                    .foregroundStyle(.secondary)
                            }
                        }
                    }
                    .frame(width: 96, height: 74)
                    .clipShape(RoundedRectangle(cornerRadius: 10, style: .continuous))
                    .overlay(
                        RoundedRectangle(cornerRadius: 10, style: .continuous)
                            .stroke(Color.primary.opacity(0.12), lineWidth: 1)
                    )
                }
                .buttonStyle(.plain)

                VStack(alignment: .leading, spacing: 8) {
                    ZStack(alignment: .topLeading) {
                        if item.text.isEmpty {
                            Text("题干")
                                .font(.body)
                                .foregroundStyle(.tertiary)
                                .padding(.horizontal, 8)
                                .padding(.vertical, 8)
                        }

                        TextEditor(text: textBinding)
                            .scrollContentBackground(.hidden)
                            .background(Color.clear)
                            .frame(height: 70)
                    }
                    .background(
                        RoundedRectangle(cornerRadius: 8, style: .continuous)
                            .fill(Color.primary.opacity(0.04))
                    )

                    HStack(spacing: 8) {
                        Text("科目")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                        Picker("科目", selection: subjectBinding) {
                            ForEach(Subject.allCases, id: \.rawValue) { subject in
                                Text(subject.rawValue).tag(subject.rawValue)
                            }
                        }
                        .labelsHidden()
                        .pickerStyle(.menu)

                        Spacer(minLength: 4)

                        Text("错因")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                        Picker("错因", selection: errorReasonBinding) {
                            ForEach(ErrorReason.allCases, id: \.rawValue) { reason in
                                Text(reason.rawValue).tag(reason.rawValue)
                            }
                        }
                        .labelsHidden()
                        .pickerStyle(.menu)
                    }

                    TextField("知识点", text: knowledgeBinding)
                        .textFieldStyle(.roundedBorder)
                        .font(.subheadline)
                }
            }

            HStack(spacing: 14) {
                Button {
                    mergeItemWithNext(item.id)
                } label: {
                    Label("合并下一题", systemImage: "arrow.down.to.line")
                }

                Button {
                    splitItem(item.id)
                } label: {
                    Label("拆成两题", systemImage: "scissors")
                }

                Spacer()

                Button(role: .destructive) {
                    deleteItem(item.id)
                } label: {
                    Label("删除", systemImage: "trash")
                }
            }
            .font(.caption)
        }
    }

    @ViewBuilder
    private var bottomBar: some View {
        if !pages.isEmpty {
            VStack(spacing: 8) {
                if isSaving {
                    HStack(spacing: 8) {
                        ProgressView()
                            .controlSize(.small)
                        Text(saveProgressText)
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                } else if saveCompleted && !savedMessage.isEmpty {
                    Text(savedMessage)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .multilineTextAlignment(.center)
                }

                Button {
                    primaryBottomAction()
                } label: {
                    Text(primaryButtonTitle)
                        .font(.headline)
                        .foregroundStyle(.white)
                        .frame(maxWidth: .infinity)
                        .padding(.vertical, 14)
                        .background(
                            RoundedRectangle(cornerRadius: 16, style: .continuous)
                                .fill(
                                    isPrimaryButtonDisabled
                                    ? accentColor.opacity(0.32)
                                    : accentColor
                                )
                        )
                }
                .buttonStyle(PressableButtonStyle())
                .disabled(isPrimaryButtonDisabled)
            }
            .padding(.horizontal, 16)
            .padding(.top, 10)
            .padding(.bottom, 10)
            .background(.ultraThinMaterial)
            .overlay(alignment: .top) {
                Divider()
                    .opacity(0.25)
            }
        }
    }

    private func primaryBottomAction() {
        if saveCompleted {
            dismiss()
            return
        }
        saveSelectedItems()
    }

    private var defaultSubjectRawBinding: Binding<String> {
        Binding(
            get: { defaultSubject.rawValue },
            set: { rawValue in
                if let subject = Subject(rawValue: rawValue) {
                    defaultSubject = subject
                }
            }
        )
    }

    private func itemBinding<T>(
        for id: UUID,
        keyPath: WritableKeyPath<SplitItem, T>,
        fallback: T
    ) -> Binding<T> {
        Binding(
            get: {
                items.first(where: { $0.id == id })?[keyPath: keyPath] ?? fallback
            },
            set: { newValue in
                guard let index = items.firstIndex(where: { $0.id == id }) else { return }
                items[index][keyPath: keyPath] = newValue
            }
        )
    }

    private func subjectRawBinding(for id: UUID) -> Binding<String> {
        Binding(
            get: {
                items.first(where: { $0.id == id })?.subject.rawValue ?? defaultSubject.rawValue
            },
            set: { rawValue in
                guard
                    let index = items.firstIndex(where: { $0.id == id }),
                    let subject = Subject(rawValue: rawValue)
                else {
                    return
                }
                items[index].subject = subject
            }
        )
    }

    private func errorReasonRawBinding(for id: UUID) -> Binding<String> {
        Binding(
            get: {
                items.first(where: { $0.id == id })?.errorReason.rawValue
                ?? ErrorReason.other.rawValue
            },
            set: { rawValue in
                guard
                    let index = items.firstIndex(where: { $0.id == id }),
                    let reason = ErrorReason(rawValue: rawValue)
                else {
                    return
                }
                items[index].errorReason = reason
            }
        )
    }

    private func toggleSelection(_ id: UUID) {
        guard let index = items.firstIndex(where: { $0.id == id }) else { return }
        withAnimation(.easeInOut(duration: 0.15)) {
            items[index].selected.toggle()
        }
    }

    private func deleteItem(_ id: UUID) {
        withAnimation(.easeInOut(duration: 0.15)) {
            items.removeAll { $0.id == id }
        }
    }

    private func mergeItemWithNext(_ id: UUID) {
        let sortedItems = currentPageItems
        guard
            let position = sortedItems.firstIndex(where: { $0.id == id }),
            position + 1 < sortedItems.count
        else {
            showAlert("无法合并", "当前页没有下一题可合并。")
            return
        }

        let nextItem = sortedItems[position + 1]

        guard
            let currentIndex = items.firstIndex(where: { $0.id == id }),
            let nextIndex = items.firstIndex(where: { $0.id == nextItem.id })
        else {
            return
        }

        var current = items[currentIndex]
        let next = items[nextIndex]

        current.rect = clampedNormalizedRect(current.rect.union(next.rect))
        current.selected = current.selected || next.selected

        let texts = [current.text, next.text]
            .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
            .filter { !$0.isEmpty }
        current.text = texts.joined(separator: "\n")

        if current.knowledgePoint.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            current.knowledgePoint = next.knowledgePoint
        }

        if current.croppedImage == nil {
            current.croppedImage = next.croppedImage
        }

        items[currentIndex] = current
        items.remove(at: nextIndex)
    }

    private func splitItem(_ id: UUID) {
        guard let index = items.firstIndex(where: { $0.id == id }) else { return }

        var first = items[index]
        let originalNumber = first.number
        let originalText = first.text
        let originalCrop = first.croppedImage
        let splitOffset = originalText.count / 2

        let firstText = String(originalText.prefix(splitOffset))
        let secondText = String(originalText.dropFirst(splitOffset))

        let halfHeight = max(0.03, first.rect.height / 2)
        let topRect = clampedNormalizedRect(
            CGRect(
                x: first.rect.minX,
                y: first.rect.minY,
                width: first.rect.width,
                height: halfHeight
            )
        )
        let bottomRect = clampedNormalizedRect(
            CGRect(
                x: first.rect.minX,
                y: first.rect.minY + first.rect.height / 2,
                width: first.rect.width,
                height: halfHeight
            )
        )

        let firstCrop = originalCrop.flatMap {
            cropImage($0, normalizedRect: CGRect(x: 0, y: 0, width: 1, height: 0.5))
        }
        let secondCrop = originalCrop.flatMap {
            cropImage($0, normalizedRect: CGRect(x: 0, y: 0.5, width: 1, height: 0.5))
        }

        first.number = originalNumber + "-1"
        first.text = firstText
        first.rect = topRect
        first.croppedImage = originalCrop == nil ? nil : firstCrop

        let second = SplitItem(
            id: UUID(),
            number: originalNumber + "-2",
            text: secondText,
            rect: bottomRect,
            subject: first.subject,
            knowledgePoint: first.knowledgePoint,
            errorReason: first.errorReason,
            selected: first.selected,
            pageIndex: first.pageIndex,
            croppedImage: originalCrop == nil ? nil : secondCrop
        )

        items[index] = first
        items.insert(second, at: index + 1)
    }

    private func addManualItem(croppedImage: UIImage) {
        guard pages.indices.contains(pageIndex) else { return }

        let manualCount = items.filter {
            $0.pageIndex == pageIndex && $0.croppedImage != nil
        }.count

        let column = manualCount % 6
        let row = manualCount / 6
        let markerRect = clampedNormalizedRect(
            CGRect(
                x: 0.02 + CGFloat(column) * 0.09,
                y: 0.02 + CGFloat(row) * 0.07,
                width: 0.08,
                height: 0.08
            )
        )

        let newItem = SplitItem(
            id: UUID(),
            number: "手\(manualCount + 1)",
            text: "",
            rect: markerRect,
            subject: defaultSubject,
            knowledgePoint: "",
            errorReason: .other,
            selected: true,
            pageIndex: pageIndex,
            croppedImage: croppedImage
        )

        items.append(newItem)
        splitProgressText = "已手动补题 1 道"
    }

    private func addPages(_ images: [UIImage]) {
        guard !images.isEmpty else { return }

        let normalizedImages = images.map { normalizeImage($0) }
        let startIndex = pages.count
        pages.append(contentsOf: normalizedImages)
        pageIndex = min(startIndex, max(pages.count - 1, 0))
    }

    private func deleteCurrentPage() {
        guard pages.indices.contains(pageIndex) else { return }

        let removedIndex = pageIndex
        pages.remove(at: removedIndex)
        items.removeAll { $0.pageIndex == removedIndex }

        for index in items.indices {
            if items[index].pageIndex > removedIndex {
                items[index].pageIndex -= 1
            }
        }

        if pages.isEmpty {
            pageIndex = 0
        } else {
            pageIndex = min(removedIndex, pages.count - 1)
        }
    }

    private func importPhotos(_ pickedItems: [PhotosPickerItem]) async {
        guard !pickedItems.isEmpty else { return }

        var images: [UIImage] = []

        for pickedItem in pickedItems {
            if let data = try? await pickedItem.loadTransferable(type: Data.self),
               let image = UIImage(data: data) {
                images.append(image)
            }
        }

        if images.isEmpty {
            // S00：不可读文件落失败记录
            DiagnosticLog.record(database: database,
                                 taskId: DiagnosticLog.newTaskId(kind: "import"),
                                 stage: "切题导入失败：相册图片无法读取",
                                 errorType: "unreadableFile",
                                 message: "从相册选择的图片未能载入")
            showAlert("无法读取图片", "从相册选择的图片未能载入，请重试或从文件导入。")
        } else {
            addPages(images)
        }

        photoPickerItems = []
    }

    private func importFiles(_ urls: [URL]) async {
        guard !urls.isEmpty else { return }

        var images: [UIImage] = []

        for url in urls {
            let ext = url.pathExtension.lowercased()

            if ext == "pdf" {
                guard let document = PDFDocument(url: url) else { continue }
                let pageCount = min(document.pageCount, 10)

                for index in 0..<pageCount {
                    guard let page = document.page(at: index) else { continue }
                    images.append(renderPDFPage(page))
                }
            } else {
                if let data = try? Data(contentsOf: url),
                   let image = UIImage(data: data) {
                    images.append(image)
                }
            }
        }

        if images.isEmpty {
            // S00：不可读文件落失败记录
            DiagnosticLog.record(database: database,
                                 taskId: DiagnosticLog.newTaskId(kind: "import"),
                                 stage: "切题导入失败：文件无法读取",
                                 errorType: "unreadableFile",
                                 message: "未能从所选文件中读取到图片或 PDF 页面")
            showAlert("无法读取文件", "未能从所选文件中读取到图片或 PDF 页面。")
        } else {
            addPages(images)
        }
    }

    private func renderPDFPage(_ page: PDFPage) -> UIImage {
        let bounds = page.bounds(for: .mediaBox)
        let longestSide = max(bounds.width, bounds.height)
        let targetLongest: CGFloat = 1600
        let scale = longestSide > 0 ? min(2.0, targetLongest / longestSide) : 1
        let targetSize = CGSize(
            width: max(1, bounds.width * scale),
            height: max(1, bounds.height * scale)
        )
        return page.thumbnail(of: targetSize, for: .mediaBox)
    }

    private func normalizeImage(_ image: UIImage) -> UIImage {
        let size = image.size
        guard size.width > 0, size.height > 0 else { return image }

        let format = UIGraphicsImageRendererFormat.default()
        format.scale = image.scale
        format.opaque = false

        return UIGraphicsImageRenderer(size: size, format: format).image { _ in
            image.draw(in: CGRect(origin: .zero, size: size))
        }
    }

    private func compressedJPEGData(
        from image: UIImage,
        maxSide: CGFloat,
        quality: CGFloat
    ) -> Data? {
        let size = image.size
        let longestSide = max(size.width, size.height)
        guard longestSide > 0 else { return nil }

        let scale = min(1, maxSide / longestSide)
        let targetSize = CGSize(
            width: max(1, size.width * scale),
            height: max(1, size.height * scale)
        )

        let format = UIGraphicsImageRendererFormat.default()
        format.scale = 1
        format.opaque = true

        let resizedImage = UIGraphicsImageRenderer(size: targetSize, format: format).image { _ in
            image.draw(in: CGRect(origin: .zero, size: targetSize))
        }

        return resizedImage.jpegData(compressionQuality: quality)
    }

    private func startAISplit() {
        guard let page = currentPageImage else {
            showAlert("请先选择试卷页", "请先添加并选择一页试卷图片，再进行 AI 切题。")
            return
        }

        let config = AIConfig.load()
        guard config.isConfigured else {
            showAlert("AI 未配置", "请先在设置中完成 AI 配置后再进行试卷切题。")
            return
        }

        guard let imageData = compressedJPEGData(
            from: page,
            maxSide: 1600,
            quality: 0.8
        ) else {
            showAlert("图片处理失败", "当前页图片无法压缩，请重新选择该页试卷图片。")
            return
        }

        splitTask?.cancel()

        let generation = UUID()
        splitGeneration = generation
        isSplitting = true
        splitProgressText = "正在切题…已收到 0 字"

        let pageIndexSnapshot = pageIndex
        let defaultSubjectSnapshot = defaultSubject

        let systemPrompt = "你是试卷切题助手，只输出 JSON"
        let userPrompt = """
        请识别整页试卷的每一道题（选择题、填空题、解答题都算，选择题题干要包含选项）。只输出严格 JSON，不要输出 JSON 以外的任何内容。
        \(FourStagePrompt.recognition)
        【阶段2·分类】每题给出科目、题型、难度与知识点；知识点只写名称，考点归类由程序按课标树本地匹配，不确定的知识点留空，不要编造。
        \(FourStagePrompt.validation)

        JSON 结构：
        {"questions":[{"number":"1","text":"题干全文，公式用 LaTeX $...$，看不清处标 unknown","x":0.05,"y":0.10,"w":0.90,"h":0.18,"subject":"数学","questionType":"选择题","difficulty":3,"knowledgePoint":"知识点"}]}

        x/y/w/h 为相对整页宽高的归一化坐标，x,y 是左上角。subject 使用以下之一：语文、数学、英语、物理、化学、生物。questionType 只能是：\(QuestionTypeOptions.all.joined(separator: "、"))。difficulty 填 1-5。印刷题干与学生笔迹/教师批注分开，笔迹不混入题干。
        """

        let messages: [AIChatMessage] = [
            AIChatMessage(role: .system, text: systemPrompt),
            AIChatMessage(role: .user, text: userPrompt, imageData: imageData)
        ]

        let task = Task { @MainActor in
            do {
                var accumulatedText = ""

                let stream = AIService.streamChat(
                    config: config,
                    messages: messages,
                    purpose: "exam-split",
                    contextId: "exam-split",
                    useCache: true,
                    database: database
                )

                for try await event in stream {
                    try Task.checkCancellation()

                    switch event {
                    case .delta(let delta):
                        accumulatedText += delta
                        if splitGeneration == generation {
                            splitProgressText = "正在切题…已收到 \(accumulatedText.count) 字"
                        }
                    case .finished(_, _):
                        break
                    }
                }

                try Task.checkCancellation()

                let parsedItems = parseQuestions(
                    from: accumulatedText,
                    pageIndex: pageIndexSnapshot,
                    defaultSubject: defaultSubjectSnapshot
                )

                guard splitGeneration == generation else { return }

                if parsedItems.isEmpty {
                    splitProgressText = "未识别到有效题目"
                    showAlert(
                        "未识别到题目",
                        "AI 返回内容无法解析或没有题目。你可以重试，或点击“手动补题”手动框选题目。"
                    )
                } else {
                    items.removeAll {
                        $0.pageIndex == pageIndexSnapshot && $0.croppedImage == nil
                    }
                    items.append(contentsOf: parsedItems)
                    splitProgressText = "已识别 \(parsedItems.count) 题"
                }
            } catch is CancellationError {
                if splitGeneration == generation {
                    splitProgressText = "已取消切题"
                }
            } catch {
                if splitGeneration == generation {
                    splitProgressText = "切题失败"
                    showAlert(
                        "切题失败",
                        "AI 切题失败：\(chineseErrorMessage(error))。你可以重试，或手动框选补题。"
                    )
                }
            }

            if splitGeneration == generation {
                isSplitting = false
            }
        }

        splitTask = task
    }

    private func cancelAISplit() {
        guard isSplitting || splitTask != nil else { return }
        splitGeneration = UUID()
        splitTask?.cancel()
        splitTask = nil
        isSplitting = false
        splitProgressText = "已取消切题"
    }

    private func parseQuestions(
        from rawText: String,
        pageIndex: Int,
        defaultSubject: Subject
    ) -> [SplitItem] {
        // 统一走 AgentJSON 健壮解析（剥代码块/配平提取/尾逗号修复）
        guard let dictionary = AgentJSON.dictionary(from: rawText),
              let questions = dictionary["questions"] as? [[String: Any]] else {
            DiagnosticLog.record(database: database, taskId: "exam-split-\(pageIndex)",
                                 stage: "切题解析失败", errorType: "parseFailed",
                                 snippet: rawText)
            return []
        }

        var result: [SplitItem] = []

        for (index, question) in questions.enumerated() {
            let number: String

            if let numberString = question["number"] as? String,
               !numberString.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                number = numberString.trimmingCharacters(in: .whitespacesAndNewlines)
            } else if let numberValue = question["number"] as? NSNumber {
                number = numberValue.stringValue
            } else {
                number = "\(index + 1)"
            }

            let text = ((question["text"] as? String) ?? "")
                .trimmingCharacters(in: .whitespacesAndNewlines)
            let x = asCGFloat(question["x"], fallback: 0.05)
            let y = asCGFloat(question["y"], fallback: 0.10)
            let width = asCGFloat(question["w"], fallback: 0.90)
            let height = asCGFloat(question["h"], fallback: 0.18)

            let rect = makeNormalizedRect(
                x: x,
                y: y,
                width: width,
                height: height
            )

            let subject = subjectForAI(
                question["subject"] as? String,
                fallback: defaultSubject
            )

            let knowledgePoint = (question["knowledgePoint"] as? String) ?? ""
            let questionType = QuestionTypeOptions.normalized(question["questionType"] as? String)
            let difficultyValue = (question["difficulty"] as? NSNumber)?.intValue ?? 0

            result.append(
                SplitItem(
                    id: UUID(),
                    number: number,
                    text: text,
                    rect: rect,
                    subject: subject,
                    knowledgePoint: knowledgePoint,
                    errorReason: .other,
                    questionType: questionType,
                    difficulty: min(5, max(0, difficultyValue)),
                    selected: true,
                    pageIndex: pageIndex,
                    croppedImage: nil
                )
            )
        }

        result.sort { left, right in
            if abs(left.rect.minY - right.rect.minY) > 0.02 {
                return left.rect.minY < right.rect.minY
            }
            return left.rect.minX < right.rect.minX
        }

        return result
    }

    private func asCGFloat(_ value: Any?, fallback: CGFloat) -> CGFloat {
        if let number = value as? NSNumber {
            return CGFloat(number.doubleValue)
        }
        if let doubleValue = value as? Double {
            return CGFloat(doubleValue)
        }
        if let intValue = value as? Int {
            return CGFloat(intValue)
        }
        if let stringValue = value as? String,
           let doubleValue = Double(stringValue) {
            return CGFloat(doubleValue)
        }
        return fallback
    }

    private func subjectForAI(_ rawValue: String?, fallback: Subject) -> Subject {
        guard let rawValue else { return fallback }

        let trimmed = rawValue.trimmingCharacters(in: .whitespacesAndNewlines)

        if let exact = Subject(rawValue: trimmed) {
            return exact
        }

        for subject in Subject.allCases {
            if trimmed.contains(subject.rawValue) {
                return subject
            }
        }

        return fallback
    }

    private func makeNormalizedRect(
        x: CGFloat,
        y: CGFloat,
        width: CGFloat,
        height: CGFloat
    ) -> CGRect {
        var originX = min(max(x, 0), 1)
        var originY = min(max(y, 0), 1)
        var finalWidth = min(max(width, 0.03), 1)
        var finalHeight = min(max(height, 0.03), 1)

        if originX + finalWidth > 1 {
            originX = max(0, 1 - finalWidth)
        }

        if originY + finalHeight > 1 {
            originY = max(0, 1 - finalHeight)
        }

        return CGRect(
            x: originX,
            y: originY,
            width: finalWidth,
            height: finalHeight
        )
    }

    private func clampedNormalizedRect(_ rect: CGRect) -> CGRect {
        makeNormalizedRect(
            x: rect.minX,
            y: rect.minY,
            width: rect.width,
            height: rect.height
        )
    }

    private func splitItemSort(_ left: SplitItem, _ right: SplitItem) -> Bool {
        if abs(left.rect.minY - right.rect.minY) > 0.02 {
            return left.rect.minY < right.rect.minY
        }
        return left.rect.minX < right.rect.minX
    }

    private func aspectFitRect(imageSize: CGSize, in container: CGSize) -> CGRect {
        guard
            imageSize.width > 0,
            imageSize.height > 0,
            container.width > 0,
            container.height > 0
        else {
            return .zero
        }

        let scale = min(
            container.width / imageSize.width,
            container.height / imageSize.height
        )

        let displayedSize = CGSize(
            width: imageSize.width * scale,
            height: imageSize.height * scale
        )

        return CGRect(
            x: (container.width - displayedSize.width) / 2,
            y: (container.height - displayedSize.height) / 2,
            width: displayedSize.width,
            height: displayedSize.height
        )
    }

    private func displayRect(for normalizedRect: CGRect, displayedRect: CGRect) -> CGRect {
        let x = displayedRect.minX + normalizedRect.minX * displayedRect.width
        let y = displayedRect.minY + normalizedRect.minY * displayedRect.height
        let width = max(4, normalizedRect.width * displayedRect.width)
        let height = max(4, normalizedRect.height * displayedRect.height)

        return CGRect(x: x, y: y, width: width, height: height)
    }

    private func previewImage(for item: SplitItem) -> UIImage? {
        if let manualImage = item.croppedImage {
            return manualImage
        }

        guard pages.indices.contains(item.pageIndex) else { return nil }
        return cropImage(pages[item.pageIndex], normalizedRect: item.rect)
    }

    private func cropImage(_ image: UIImage, normalizedRect: CGRect) -> UIImage? {
        guard let cgImage = image.cgImage else { return nil }

        let pixelWidth = CGFloat(cgImage.width)
        let pixelHeight = CGFloat(cgImage.height)
        guard pixelWidth > 0, pixelHeight > 0 else { return nil }

        let rect = clampedNormalizedRect(normalizedRect)
        let cropRect = CGRect(
            x: rect.minX * pixelWidth,
            y: rect.minY * pixelHeight,
            width: rect.width * pixelWidth,
            height: rect.height * pixelHeight
        ).integral

        let imageBounds = CGRect(
            x: 0,
            y: 0,
            width: pixelWidth,
            height: pixelHeight
        )
        let finalRect = cropRect.intersection(imageBounds)

        guard finalRect.width >= 1, finalRect.height >= 1 else { return nil }
        guard let croppedCGImage = cgImage.cropping(to: finalRect) else { return nil }

        return UIImage(
            cgImage: croppedCGImage,
            scale: image.scale,
            orientation: .up
        )
    }

    private func encodedStringArray(_ values: [String]) -> String {
        guard
            let data = try? JSONSerialization.data(withJSONObject: values, options: []),
            let string = String(data: data, encoding: .utf8)
        else {
            return "[]"
        }
        return string
    }

    private func saveSelectedItems() {
        guard !isSaving else { return }

        let selectedSnapshot = items
            .filter { $0.selected }
            .sorted { left, right in
                if left.pageIndex != right.pageIndex {
                    return left.pageIndex < right.pageIndex
                }
                return splitItemSort(left, right)
            }

        guard !selectedSnapshot.isEmpty else {
            showAlert("未选择题目", "请先勾选需要存入错题本的题目。")
            return
        }

        isSaving = true
        saveCompleted = false
        savedMessage = ""
        saveProgressText = "正在准备保存…"

        let pagesSnapshot = pages
        let defaultSubjectSnapshot = defaultSubject

        Task { @MainActor in
            await performSave(
                selectedItems: selectedSnapshot,
                pageImages: pagesSnapshot,
                defaultSubject: defaultSubjectSnapshot
            )
        }
    }

    @MainActor
    private func performSave(
        selectedItems: [SplitItem],
        pageImages: [UIImage],
        defaultSubject: Subject
    ) async {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "zh_CN")
        formatter.dateFormat = "yyyy-MM-dd HH:mm:ss"
        let dateTitle = formatter.string(from: Date())

        let pageIndices = Array(
            Set(selectedItems.map { $0.pageIndex })
        ).sorted()

        var savedPageRefs: [Int: SavedPageRef] = [:]
        var successCount = 0
        var failureCount = 0
        var duplicateCount = 0
        var errors: [String] = []
        let saveStartedAt = Date()

        for (offset, pageIndexValue) in pageIndices.enumerated() {
            let pageItems = selectedItems.filter { $0.pageIndex == pageIndexValue }

            guard pageImages.indices.contains(pageIndexValue) else {
                failureCount += pageItems.count
                errors.append("第 \(pageIndexValue + 1) 页图片不存在")
                continue
            }

            let pageImage = pageImages[pageIndexValue]
            let ocrText = pageItems
                .map { $0.text.trimmingCharacters(in: .whitespacesAndNewlines) }
                .filter { !$0.isEmpty }
                .joined(separator: "\n\n")

            saveProgressText = "正在保存整页资料 \(offset + 1)/\(pageIndices.count)…"

            do {
                let pageImagePath = try ImageStore.save(image: pageImage)

                var material = Material()
                material.id = UUID().uuidString
                material.title = "试卷原页 \(dateTitle)"
                material.subjectRaw = defaultSubject.rawValue
                material.grade = ""
                material.chapter = ""
                material.sourceType = "试卷切题"
                material.tagsJSON = "[\"试卷切题\"]"
                material.urlString = ""
                material.createdAt = Date()
                material.updatedAt = Date()

                var materialPage = MaterialPage()
                materialPage.id = UUID().uuidString
                materialPage.materialId = material.id
                materialPage.pageIndex = 0
                materialPage.imagePath = pageImagePath
                materialPage.ocrText = ocrText
                materialPage.correctedText = ""
                materialPage.latexText = ""
                materialPage.createdAt = Date()
                materialPage.updatedAt = Date()

                try database.saveMaterial(material, pages: [materialPage])

                savedPageRefs[pageIndexValue] = SavedPageRef(
                    materialId: material.id,
                    pageId: materialPage.id
                )
            } catch {
                failureCount += pageItems.count
                errors.append("第 \(pageIndexValue + 1) 页资料保存失败")
            }

            await Task.yield()
        }

        for (offset, item) in selectedItems.enumerated() {
            guard let pageRef = savedPageRefs[item.pageIndex] else {
                continue
            }

            let cropImageResult: UIImage?

            if let manualImage = item.croppedImage {
                cropImageResult = manualImage
            } else if pageImages.indices.contains(item.pageIndex) {
                cropImageResult = cropImage(
                    pageImages[item.pageIndex],
                    normalizedRect: item.rect
                )
            } else {
                cropImageResult = nil
            }

            guard let croppedImage = cropImageResult else {
                failureCount += 1
                errors.append("题目 \(item.number) 裁剪失败")
                continue
            }

            // 内容哈希去重：同科同题干已在错题本则跳过，防重复入库
            if ContentFingerprint.duplicateMistakeExists(
                database: database, subjectRaw: item.subject.rawValue, questionText: item.text) {
                duplicateCount += 1
                continue
            }

            do {
                let mistakeImagePath = try ImageStore.save(image: croppedImage)

                let knowledgePoint = item.knowledgePoint
                    .trimmingCharacters(in: .whitespacesAndNewlines)
                let knowledgePoints = knowledgePoint.isEmpty ? [] : [knowledgePoint]
                let knowledgePointsJSON = encodedStringArray(knowledgePoints)

                var mistake = Mistake()
                mistake.id = UUID().uuidString
                mistake.subjectRaw = item.subject.rawValue
                mistake.grade = ""
                mistake.chapter = ""
                mistake.questionText = item.text
                mistake.correctAnswer = ""
                mistake.errorReasonRaw = item.errorReason.rawValue
                mistake.knowledgePointsJSON = knowledgePointsJSON
                mistake.knowledgePoints = knowledgePoints
                mistake.masteryRaw = "未掌握"
                mistake.reflection = "试卷切题导入"
                mistake.explanationText = ""
                mistake.tagsJSON = "[\"试卷切题\"]"
                mistake.imagePath = mistakeImagePath
                mistake.sourceMaterialId = pageRef.materialId
                mistake.sourcePageId = pageRef.pageId
                mistake.wrongCount = 1
                // 阶段2：切题 AI 内容默认待核验，考点本地匹配课标树（不烧额度）
                mistake.questionType = item.questionType
                mistake.difficulty = item.difficulty
                let localMatch = KnowledgeTree.localMatch(
                    database: database, subject: item.subject,
                    text: item.text, knowledgePoints: knowledgePoints)
                mistake.primaryNodeId = localMatch.primary
                mistake.secondaryNodeIds = localMatch.secondary
                mistake.classifyState = localMatch.primary.isEmpty ? "待归类" : "已归类"
                mistake.verifyStatus = VerifyStatus.pending.rawValue
                mistake.intervalDays = 1
                mistake.nextReviewDate = Calendar.current.date(
                    byAdding: .day,
                    value: 1,
                    to: Date()
                ) ?? Date().addingTimeInterval(86400)

                try database.saveMistake(mistake)
                successCount += 1
            } catch {
                failureCount += 1
                errors.append("题目 \(item.number) 保存失败")
            }

            saveProgressText = "正在保存题目 \(offset + 1)/\(selectedItems.count)…"
            await Task.yield()
        }

        database.bumpDataVersion()

        isSaving = false
        saveCompleted = true
        saveProgressText = ""

        var message = "存入 \(successCount) 题，整页图已存入资料库可回看。"
        if duplicateCount > 0 {
            message += " 跳过重复题 \(duplicateCount) 道（错题本里已有相同题干）。"
        }
        DiagnosticLog.record(database: database, stage: "切题批量保存",
                             startedAt: saveStartedAt,
                             message: "存入 \(successCount)，重复跳过 \(duplicateCount)，失败 \(failureCount)")
        if failureCount > 0 {
            message += " 失败 \(failureCount) 题。"
            if let firstError = errors.first {
                message += " \(firstError)。"
            }
        }

        savedMessage = message

        showAlert(
            failureCount == 0 ? "保存完成" : "保存完成（部分失败）",
            message
        )
    }

    private func showAlert(_ title: String, _ message: String) {
        alertPayload = AlertPayload(title: title, message: message)
    }

    private struct SplitItem: Identifiable {
        var id: UUID
        var number: String
        var text: String
        var rect: CGRect
        var subject: Subject
        var knowledgePoint: String
        var errorReason: ErrorReason
        var questionType: String = ""
        var difficulty: Int = 0
        var selected: Bool
        var pageIndex: Int
        var croppedImage: UIImage?
    }

    private struct AlertPayload: Identifiable {
        let id = UUID()
        let title: String
        let message: String
    }

    private struct SavedPageRef {
        let materialId: String
        let pageId: String
    }
}