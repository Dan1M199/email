import Photos
import PhotosUI
import SwiftUI
import UIKit
import UniformTypeIdentifiers
import VisionKit

// MARK: - Toolbar (the body's input accessory)

struct ComposeToolbar: View {
    let model: ComposeModel

    var body: some View {
        HStack(spacing: DS.Compose.toolbarGap) {
            circle(active: model.panel == .format, label: "Format") {
                model.togglePanel(.format)
            } content: { active in
                Text("Aa").textStyle(DS.Compose.aaStyle)
                    .foregroundStyle(active ? DS.Color.bg : DS.Color.ink)
            }
            circle(active: model.panel == .attach, label: "Attach") {
                model.togglePanel(.attach)
            } content: { active in
                PMIconView(.attach, size: DS.Compose.toolbarIcon)
                    .foregroundStyle(active ? DS.Color.bg : DS.Color.ink)
            }
            circle(active: false, label: "Camera") {
                model.picker = .camera
            } content: { _ in
                PMIconView(.camera, size: DS.Compose.toolbarIcon).foregroundStyle(DS.Color.ink)
            }
            circle(active: false, label: "Photos") {
                model.picker = .photos
            } content: { _ in
                PMIconView(.photos, size: DS.Compose.toolbarIcon).foregroundStyle(DS.Color.ink)
            }
            Button { model.openAI() } label: {
                HStack(spacing: DS.Space.s8) {
                    PMIconView(.aiwrite, size: DS.Compose.aiButtonIcon)
                    Text("Write with AI").textStyle(DS.Compose.aiButtonLabel).lineLimit(1)
                }
                .foregroundStyle(DS.Color.softInk)
                .frame(maxWidth: .infinity)
                .frame(height: DS.Compose.toolbarButton)
                .background(DS.Color.soft, in: Capsule())
            }
            .buttonStyle(PressableStyle())
            .accessibilityLabel("Write with AI")
        }
        .padding(.horizontal, DS.Compose.toolbarSide)
        .padding(.vertical, DS.Compose.toolbarPadV)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(DS.Color.bg)
    }

    private func circle(
        active: Bool, label: LocalizedStringKey, action: @escaping () -> Void,
        @ViewBuilder content: (Bool) -> some View
    ) -> some View {
        Button(action: action) {
            content(active)
                .frame(width: DS.Compose.toolbarButton, height: DS.Compose.toolbarButton)
                .background(active ? DS.Color.ink : DS.Color.card, in: Circle())
                .overlay(Circle().strokeBorder(active ? .clear : DS.Color.line, lineWidth: DS.Border.hairline))
        }
        .buttonStyle(PressableStyle())
        .accessibilityLabel(label)
        .accessibilityAddTraits(active ? .isSelected : [])
    }
}

// MARK: - Panel chrome

private struct PanelChrome<Content: View>: View {
    let title: LocalizedStringKey
    let model: ComposeModel
    @ViewBuilder let content: Content

    var body: some View {
        VStack(alignment: .leading, spacing: DS.Compose.panelGap) {
            HStack {
                Text(title).textStyle(DS.Compose.panelTitle).foregroundStyle(DS.Color.ink)
                    .accessibilityAddTraits(.isHeader)
                Spacer()
                Button { model.showPanel(nil) } label: {
                    Text("Done")
                        .textStyle(DS.Compose.panelDone)
                        .foregroundStyle(DS.Color.link)
                        .frame(minWidth: DS.Size.minHit, minHeight: DS.Size.minHit)
                        .contentShape(Rectangle())
                }
                .buttonStyle(PressableStyle())
                .accessibilityHint("Brings the keyboard back")
            }
            ScrollView {
                VStack(alignment: .leading, spacing: DS.Compose.panelGap) { content }
            }
            .scrollBounceBehavior(.basedOnSize)
        }
        .padding(DS.Compose.panelPadding)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
        .background(DS.Color.bg)
        .overlay(alignment: .top) { Rectangle().fill(DS.Color.line).frame(height: DS.Border.hairline) }
    }
}

// MARK: - State 3: Format

struct FormatPanel: View {
    let model: ComposeModel

    var body: some View {
        let format = model.format
        PanelChrome(title: "Format", model: model) {
            HStack(spacing: DS.Space.s8) {
                toggle("B", label: "Bold", on: format.bold, font: .bold) { model.editor.toggleTrait(.traitBold) }
                toggle("I", label: "Italic", on: format.italic, font: .italic) { model.editor.toggleTrait(.traitItalic) }
                toggle("U", label: "Underline", on: format.underline, font: .underline) { model.editor.toggleUnderline() }
                toggle("S", label: "Strikethrough", on: format.strike, font: .strike) { model.editor.toggleStrike() }
            }
            HStack(spacing: DS.Space.s8) {
                Menu {
                    ForEach(DS.Compose.EmailFont.allCases) { font in
                        Button { model.editor.setFont(font) } label: {
                            if font == format.font { Label(font.rawValue, systemImage: "checkmark") } else { Text(font.rawValue) }
                        }
                    }
                } label: {
                    HStack {
                        Text(format.font.rawValue).textStyle(DS.Compose.stepperText)
                        Spacer()
                        Image(systemName: "chevron.down").font(.system(size: DS.Icon.inlineChevron, weight: .heavy))
                    }
                    .foregroundStyle(DS.Color.ink)
                    .padding(.horizontal, DS.Space.s16)
                    .frame(height: DS.Compose.toggleHeight)
                    .background(DS.Color.card, in: .ds(DS.Compose.toggleRadius))
                    .overlay(RoundedRectangle(cornerRadius: DS.Compose.toggleRadius, style: .continuous).strokeBorder(DS.Color.line, lineWidth: DS.Border.hairline))
                }
                .accessibilityLabel("Font, \(format.font.rawValue)")
                stepper(format.size)
            }
            HStack(spacing: DS.Space.s12) {
                ForEach(Array(DS.Compose.EmailColor.palette.enumerated()), id: \.offset) { index, hex in
                    let selected = format.colorIndex == index
                    Button { model.editor.setColor(UIColor(hex: hex)) } label: {
                        Circle()
                            .fill(SwiftUI.Color(hex: hex))
                            .frame(width: DS.Compose.swatch, height: DS.Compose.swatch)
                            .padding(selected ? DS.Compose.swatchRing : 0)
                            .background { if selected { Circle().fill(DS.Color.bg) } }
                            .padding(selected ? DS.Compose.swatchRing : 0)
                            .background { if selected { Circle().fill(DS.Color.ink) } }
                            .frame(minWidth: DS.Size.minHit, minHeight: DS.Size.minHit)
                    }
                    .buttonStyle(PressableStyle())
                    .accessibilityLabel(DS.Compose.EmailColor.paletteNames[index])
                    .accessibilityAddTraits(selected ? .isSelected : [])
                }
            }
            HStack(spacing: DS.Space.s8) {
                listButton("list.bullet", label: "Bulleted list", on: format.list == "bullet") { model.editor.toggleList("bullet") }
                listButton("list.number", label: "Numbered list", on: format.list == "number") { model.editor.toggleList("number") }
                listButton("decrease.indent", label: "Outdent", on: false) { model.editor.indent(-1) }
                listButton("increase.indent", label: "Indent", on: false) { model.editor.indent(1) }
                listButton("text.quote", label: "Quote", on: format.quote) { model.editor.toggleQuote() }
            }
        }
    }

    private enum Face { case bold, italic, underline, strike }

    private func toggle(_ letter: String, label: LocalizedStringKey, on: Bool, font: Face, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Text(letter)
                .textStyle(DS.Compose.toggleText)
                .italic(font == .italic)
                .underline(font == .underline)
                .strikethrough(font == .strike)
                .foregroundStyle(on ? DS.Color.bg : DS.Color.ink)
                .frame(maxWidth: .infinity)
                .frame(height: DS.Compose.toggleHeight)
                .background(on ? DS.Color.ink : DS.Color.card, in: .ds(DS.Compose.toggleRadius))
                .overlay(RoundedRectangle(cornerRadius: DS.Compose.toggleRadius, style: .continuous).strokeBorder(on ? .clear : DS.Color.line, lineWidth: DS.Border.hairline))
        }
        .buttonStyle(PressableStyle())
        .accessibilityLabel(label)
        .accessibilityAddTraits(on ? .isSelected : [])
    }

    private func stepper(_ size: CGFloat) -> some View {
        let sizes = DS.Compose.emailSizes
        let index = sizes.firstIndex { $0 >= size - 0.5 } ?? sizes.count - 1
        return HStack(spacing: 0) {
            Button { model.editor.setSize(sizes[max(index - 1, 0)]) } label: {
                Image(systemName: "minus").frame(width: DS.Size.minHit, height: DS.Compose.toggleHeight)
            }
            .disabled(index == 0)
            .accessibilityLabel("Smaller text")
            Text("\(Int(size))").textStyle(DS.Compose.stepperText).monospacedDigit()
                .accessibilityLabel("Text size \(Int(size))")
            Button { model.editor.setSize(sizes[min(index + 1, sizes.count - 1)]) } label: {
                Image(systemName: "plus").frame(width: DS.Size.minHit, height: DS.Compose.toggleHeight)
            }
            .disabled(index == sizes.count - 1)
            .accessibilityLabel("Larger text")
        }
        .font(.system(size: DS.Icon.inlineChevron, weight: .heavy))
        .foregroundStyle(DS.Color.ink)
        .background(DS.Color.card, in: .ds(DS.Compose.toggleRadius))
        .overlay(RoundedRectangle(cornerRadius: DS.Compose.toggleRadius, style: .continuous).strokeBorder(DS.Color.line, lineWidth: DS.Border.hairline))
        .buttonStyle(PressableStyle())
    }

    private func listButton(_ symbol: String, label: LocalizedStringKey, on: Bool, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Image(systemName: symbol)
                .font(.system(size: DS.Compose.listIcon, weight: .semibold))
                .foregroundStyle(on ? DS.Color.bg : DS.Color.ink)
                .frame(maxWidth: .infinity)
                .frame(height: DS.Compose.listButton)
                .background(on ? DS.Color.ink : DS.Color.card, in: .ds(DS.Compose.toggleRadius))
                .overlay(RoundedRectangle(cornerRadius: DS.Compose.toggleRadius, style: .continuous).strokeBorder(on ? .clear : DS.Color.line, lineWidth: DS.Border.hairline))
        }
        .buttonStyle(PressableStyle())
        .accessibilityLabel(label)
        .accessibilityAddTraits(on ? .isSelected : [])
    }
}

// MARK: - State 4: Attach

struct AttachPanel: View {
    let model: ComposeModel

    var body: some View {
        PanelChrome(title: "Attach", model: model) {
            if model.recentPhotos.isAvailable && !model.recentPhotos.photos.isEmpty {
                HStack(spacing: DS.Space.s8) {
                    ForEach(Array(model.recentPhotos.photos.enumerated()), id: \.element.id) { index, photo in
                        let order = model.recentPhotos.order(of: photo)
                        Button { model.toggleRecentPhoto(photo) } label: {
                            PhotoTile(photo: photo)
                                .overlay {
                                    if order != nil {
                                        RoundedRectangle(cornerRadius: DS.Compose.photoRadius, style: .continuous)
                                            .strokeBorder(DS.Color.primary, lineWidth: DS.Compose.photoRing)
                                    }
                                }
                                .overlay(alignment: .topTrailing) {
                                    if let order {
                                        Text("\(order)")
                                            .textStyle(DS.TextStyle.micro)
                                            .foregroundStyle(DS.Color.onPrimary)
                                            .frame(width: DS.Compose.photoBadge, height: DS.Compose.photoBadge)
                                            .background(DS.Color.primary, in: Circle())
                                            .padding(DS.Space.s4)
                                    }
                                }
                        }
                        .buttonStyle(PressableStyle())
                        .frame(maxWidth: .infinity)
                        .accessibilityLabel("Recent photo \(index + 1)")
                        .accessibilityValue(order.map { "Selection \($0)" } ?? "")
                        .accessibilityAddTraits(order != nil ? .isSelected : [])
                    }
                    // Keep the same four columns even for a library with only one or two photos.
                    ForEach(model.recentPhotos.photos.count..<DS.Compose.photoCount, id: \.self) { _ in
                        Color.clear.aspectRatio(1, contentMode: .fit).accessibilityHidden(true)
                    }
                }
            }
            if model.recentPhotos.failed {
                Text("Couldn't attach the photo. Tap it to try again.")
                    .textStyle(DS.Compose.hint)
                    .foregroundStyle(DS.Color.swipeDelete)
            }
            Grid(horizontalSpacing: DS.Space.s8, verticalSpacing: DS.Space.s8) {
                GridRow {
                    button("All photos", icon: .photos) { model.picker = .photos }
                    button("Take photo", icon: .camera) { model.picker = .camera }
                }
                GridRow {
                    button("Scan document", icon: .scan) { model.picker = .scan }
                    button("Files", icon: .file) { model.picker = .files }
                }
            }
        }
    }

    private func button(_ title: LocalizedStringKey, icon: PMIcon, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            HStack(spacing: DS.Space.s8) {
                PMIconView(icon, size: DS.Compose.attachButtonIcon)
                Text(title).textStyle(DS.Compose.attachButtonLabel).lineLimit(2)
                Spacer(minLength: 0)
            }
            .foregroundStyle(DS.Color.ink)
            .padding(.horizontal, DS.Space.s12)
            .frame(maxWidth: .infinity)
            .frame(minHeight: DS.Compose.attachButtonHeight)
            .background(DS.Color.card, in: .ds(DS.Compose.attachButtonRadius))
            .overlay(RoundedRectangle(cornerRadius: DS.Compose.attachButtonRadius, style: .continuous).strokeBorder(DS.Color.line, lineWidth: DS.Border.hairline))
        }
        .buttonStyle(PressableStyle())
    }
}

/// Each visible tile owns its request, so an iCloud download can't stall the other photos.
private struct PhotoTile: View {
    let photo: RecentPhotos.Photo
    @Environment(\.displayScale) private var displayScale
    @State private var pixels: CGFloat = 0
    @State private var thumbnail: UIImage?

    var body: some View {
        DS.Color.sunken
            .aspectRatio(1, contentMode: .fit)
            .overlay {
                if let thumbnail {
                    Image(uiImage: thumbnail).resizable().scaledToFill().transition(.opacity)
                } else {
                    PMIconView(.photos, size: DS.Compose.toolbarIcon).foregroundStyle(DS.Color.muted)
                }
            }
            .clipShape(.ds(DS.Compose.photoRadius))
            .onGeometryChange(for: CGFloat.self) { ($0.size.width * displayScale).rounded(.up) } action: { pixels = $0 }
            .task(id: pixels) {
                guard pixels > 0 else { return }
                for await image in photo.thumbnails(pixels: pixels) {
                    guard !Task.isCancelled else { break }
                    withAnimation(DS.Motion.reduced) { thumbnail = image }
                }
            }
    }
}

/// The four newest photos, shown only with full photo access (limited or denied hides the row; All
/// photos still works through PHPicker without any permission).
@MainActor
@Observable
final class RecentPhotos {
    struct Photo: Identifiable {
        let asset: PHAsset
        var id: String { asset.localIdentifier }

        // PhotoKit can supply a quick local preview while fetching the exact size from iCloud.
        func thumbnails(pixels: CGFloat) -> AsyncStream<UIImage> {
            AsyncStream(bufferingPolicy: .bufferingNewest(1)) { continuation in
                let options = PHImageRequestOptions()
                options.deliveryMode = .opportunistic
                options.resizeMode = .exact
                options.isNetworkAccessAllowed = true
                let size = CGSize(width: pixels, height: pixels)
                let request = PHImageManager.default().requestImage(for: asset, targetSize: size, contentMode: .aspectFill, options: options) { image, info in
                    if let image { continuation.yield(image) }
                    if image == nil || info?[PHImageResultIsDegradedKey] as? Bool != true { continuation.finish() }
                }
                continuation.onTermination = { reason in
                    if case .cancelled = reason { PHImageManager.default().cancelImageRequest(request) }
                }
            }
        }
    }

    private(set) var photos: [Photo] = []
    private(set) var isAvailable = false
    private var picked: [String: ComposeAttachment.ID] = [:]
    private var pickOrder: [String] = []
    private var pending: [String: Task<Void, Never>] = [:]
    private(set) var failed = false
    var isLoading: Bool { !pending.isEmpty }
    private var loaded = false

    func load() async {
        guard !loaded else { return }
        var status = PHPhotoLibrary.authorizationStatus(for: .readWrite)
        if status == .notDetermined {
            status = await PHPhotoLibrary.requestAuthorization(for: .readWrite)
        }
        isAvailable = status == .authorized
        guard isAvailable else { return }
        loaded = true
        let options = PHFetchOptions()
        options.sortDescriptors = [NSSortDescriptor(key: "creationDate", ascending: false)]
        options.fetchLimit = DS.Compose.photoCount
        let assets = PHAsset.fetchAssets(with: .image, options: options)
        var list: [Photo] = []
        assets.enumerateObjects { asset, _, _ in list.append(Photo(asset: asset)) }
        photos = list
    }

    private func data(for photo: Photo) async -> (Data, String, String)? {
        let asset = photo.asset
        let resource = PHAssetResource.assetResources(for: asset).first
        let filename = resource?.originalFilename ?? "Photo.jpg"
        let options = PHImageRequestOptions()
        options.isNetworkAccessAllowed = true
        options.version = .current
        let (stream, continuation) = AsyncStream<(Data, String, String)>.makeStream()
        let request = PHImageManager.default().requestImageDataAndOrientation(for: asset, options: options) { data, uti, _, _ in
            defer { continuation.finish() }
            guard let data else { return }
            let type = uti.flatMap { UTType($0)?.preferredMIMEType } ?? "image/jpeg"
            continuation.yield((data, filename, type))
        }
        continuation.onTermination = { reason in
            if case .cancelled = reason { PHImageManager.default().cancelImageRequest(request) }
        }
        var iterator = stream.makeAsyncIterator()
        return await iterator.next()
    }

    func order(of photo: Photo) -> Int? {
        pickOrder.firstIndex(of: photo.id).map { $0 + 1 }
    }

    func attachmentID(for photo: Photo) -> ComposeAttachment.ID? { picked[photo.id] }

    /// Number the selection on touch, before an iCloud download or file write can finish.
    func toggle(_ photo: Photo, draftID: UUID, onReady: @escaping (ComposeAttachment) -> Void) {
        failed = false
        let key = photo.id
        if let task = pending.removeValue(forKey: key) {
            task.cancel()
            pickOrder.removeAll { $0 == key }
            return
        }
        pickOrder.append(key)
        pending[key] = Task {
            var file: ComposeAttachment?
            if let (data, name, type) = await data(for: photo), !Task.isCancelled {
                file = await Task.detached(priority: .userInitiated) {
                    ComposeDraftStore.add(data, filename: name, contentType: type, to: draftID)
                }.value
            }
            guard !Task.isCancelled else {
                if let file { try? FileManager.default.removeItem(at: ComposeDraftStore.fileURL(draftID, file)) }
                return
            }
            pending[key] = nil
            guard let file else {
                pickOrder.removeAll { $0 == key }
                failed = true
                return
            }
            picked[key] = file.id
            onReady(file)
        }
    }

    func cancelPending() {
        for task in pending.values { task.cancel() }
        pickOrder.removeAll { pending[$0] != nil }
        pending.removeAll()
    }

    func forget(attachmentID: ComposeAttachment.ID) {
        guard let key = picked.first(where: { $0.value == attachmentID })?.key else { return }
        picked[key] = nil
        pickOrder.removeAll { $0 == key }
    }
}

// MARK: - In the email: quoted text, attachments, size warning

struct ComposeBodyFooter: View {
    let model: ComposeModel
    @State private var sizing: ComposeAttachment?

    var body: some View {
        VStack(alignment: .leading, spacing: DS.Compose.attachmentGap) {
            if let quoted = model.draft.quoted, !quoted.isExpanded {
                Button { model.expandQuote() } label: {
                    Text(quoted.isForward ? "Show forwarded message" : "Show quoted text")
                        .textStyle(DS.Compose.quotedToggle)
                        .foregroundStyle(DS.Color.link)
                        .frame(minHeight: DS.Size.minHit, alignment: .leading)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
            }
            if !model.draft.attachments.isEmpty {
                Color.clear.frame(height: DS.Space.s4)
            }
            ForEach(model.draft.attachments) { attachment in
                AttachmentRow(attachment: attachment, draftID: model.draft.id) {
                    model.removeAttachment(attachment.id)
                }
                .onTapGesture { if attachment.isImage { sizing = attachment } }
                .accessibilityAction(named: "Change size") { if attachment.isImage { sizing = attachment } }
            }
            if model.overLimit, let kind = model.sender?.kind {
                Text("Over \(kind.name)'s \(DS.Compose.attachmentLimit(kind).byteLabel) limit. It may not send.")
                    .textStyle(DS.Compose.hint)
                    .foregroundStyle(DS.Color.swipeDelete)
            }
        }
        .padding(.top, DS.Space.s8)
        .frame(maxWidth: .infinity, alignment: .leading)
        .confirmationDialog("Image size", isPresented: Binding(get: { sizing != nil }, set: { if !$0 { sizing = nil } }), presenting: sizing) { attachment in
            ForEach(ComposeAttachment.ImageSize.allCases) { size in
                Button(size == attachment.imageSize ? "\(size.title) ✓" : size.title) {
                    model.setImageSize(size, for: attachment.id)
                }
            }
        }
    }
}

private struct AttachmentRow: View {
    let attachment: ComposeAttachment
    let draftID: UUID
    let onRemove: () -> Void
    @State private var thumbnail: UIImage?
    @Environment(\.displayScale) private var displayScale

    var body: some View {
        HStack(spacing: DS.Space.inner) {
            tile
            VStack(alignment: .leading, spacing: 0) {
                Text(attachment.filename)
                    .font(DS.Compose.fileName)
                    .foregroundStyle(DS.Compose.EmailColor.ink)
                    .lineLimit(1)
                    .truncationMode(.middle)
                Text(sizeLine)
                    .font(DS.Compose.fileMeta)
                    .foregroundStyle(DS.Compose.EmailColor.meta)
                    .lineLimit(1)
            }
            Spacer(minLength: 0)
            Button(action: onRemove) {
                Image(systemName: "xmark")
                    .font(.system(size: DS.Compose.attachmentRemove, weight: .bold))
                    .foregroundStyle(DS.Compose.EmailColor.meta)
                    .frame(width: DS.Size.minHit, height: DS.Size.minHit)
            }
            .buttonStyle(.plain)
            .accessibilityLabel("Remove \(attachment.filename)")
        }
        .padding(.vertical, DS.Compose.attachmentPadV)
        .padding(.leading, DS.Compose.attachmentPadH)
        .background(DS.Compose.EmailColor.attachmentFill, in: .ds(DS.Compose.attachmentRadius))
        .accessibilityElement(children: .contain)
        .task(id: attachment.id) {
            guard attachment.isImage else { return }
            let url = ComposeDraftStore.fileURL(draftID, attachment)
            let pixels = DS.Compose.attachmentThumb * displayScale
            let image = await Task.detached(priority: .utility) {
                UIImage(contentsOfFile: url.path)?.preparingThumbnail(of: CGSize(width: pixels, height: pixels))
            }.value
            guard !Task.isCancelled else { return }
            withAnimation(DS.Motion.reduced) { thumbnail = image }
        }
    }

    private var sizeLine: String {
        guard attachment.isImage else { return attachment.byteCount.byteLabel }
        guard let send = attachment.sendBytes else { return attachment.byteCount.byteLabel }
        return send == attachment.byteCount || attachment.imageSize == .actual && attachment.contentType == "image/jpeg"
            ? attachment.byteCount.byteLabel
            : "\(attachment.byteCount.byteLabel) · will send at \(send.byteLabel)"
    }

    @ViewBuilder private var tile: some View {
        if attachment.isImage {
            Group {
                if let thumbnail { Image(uiImage: thumbnail).resizable().scaledToFill() } else { DS.Compose.EmailColor.fileFill }
            }
            .frame(width: DS.Compose.attachmentThumb, height: DS.Compose.attachmentThumb)
            .clipShape(.ds(DS.Compose.attachmentThumbRadius))
        } else {
            Text(attachment.typeLabel)
                .font(DS.Compose.fileType)
                .foregroundStyle(attachment.isPDF ? DS.Compose.EmailColor.pdfInk : DS.Compose.EmailColor.fileInk)
                .frame(width: DS.Compose.attachmentThumb, height: DS.Compose.attachmentThumb)
                .background(attachment.isPDF ? DS.Compose.EmailColor.pdfFill : DS.Compose.EmailColor.fileFill,
                            in: .ds(DS.Compose.attachmentThumbRadius))
        }
    }
}

// MARK: - State 5: Write with AI

struct AIPromptCard: View {
    @Bindable var model: ComposeModel
    var focus: FocusState<ComposeModel.Field?>.Binding

    var body: some View {
        VStack(alignment: .leading, spacing: DS.Compose.aiCardGap) {
            HStack(spacing: DS.Space.s8) {
                PMIconView(.aiwrite, size: DS.Compose.aiButtonIcon)
                Text("Write with AI").textStyle(DS.Compose.aiCardTitle)
                Spacer()
                Button { model.closeAI() } label: {
                    Image(systemName: "xmark")
                        .font(.system(size: DS.Icon.label, weight: .bold))
                        .frame(width: DS.Size.minHit, height: DS.Size.minHit)
                }
                .padding(.vertical, -DS.Space.s12)
                .padding(.trailing, -DS.Space.s12)
                .accessibilityLabel("Close Write with AI")
            }
            .foregroundStyle(DS.Color.ink)
            TextField(text: $model.aiPrompt, axis: .vertical) {
                Text("Say what you want to write").foregroundStyle(DS.Color.muted)
            }
                .textStyle(DS.Compose.aiPrompt)
                .foregroundStyle(DS.Color.ink)
                .lineLimit(1...DS.Compose.aiPromptMaxLines)
                .fixedSize(horizontal: false, vertical: true)
                .focused(focus, equals: .aiPrompt)
                .submitLabel(.go)
            ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: DS.Space.chipGap) {
                    ForEach(ComposeModel.Tone.allCases) { tone in
                        let on = model.aiTone == tone
                        Button { model.aiTone = tone } label: {
                            Text(tone.title)
                                .textStyle(DS.Compose.chipLabel)
                                .foregroundStyle(on ? DS.Color.bg : DS.Color.ink)
                                .padding(.horizontal, DS.Space.s12)
                                .frame(minHeight: DS.Compose.toneChip)
                                .background(on ? DS.Color.ink : DS.Color.card, in: Capsule())
                                .overlay(Capsule().strokeBorder(on ? .clear : DS.Color.line, lineWidth: DS.Border.hairline))
                                .frame(minHeight: DS.Size.minHit)
                                .contentShape(Rectangle())
                        }
                        .buttonStyle(PressableStyle())
                        .accessibilityAddTraits(on ? .isSelected : [])
                    }
                }
            }
            if let error = model.aiError {
                Text(error)
                    .textStyle(DS.Compose.aiError)
                    .foregroundStyle(DS.Color.swipeDelete)
            }
            HStack {
                Text(model.aiContextNote)
                    .textStyle(DS.Compose.contextNote)
                    .foregroundStyle(DS.Color.muted)
                Spacer(minLength: DS.Space.s8)
                Button { model.writeIt() } label: {
                    HStack(spacing: DS.Space.s8) {
                        PMIconView(.sparkle, size: DS.Compose.writeItIcon)
                        Text("Write it").textStyle(DS.Compose.sendLabel)
                    }
                    .foregroundStyle(DS.Color.onPrimary)
                    .padding(.horizontal, DS.Space.s16)
                    .frame(height: DS.Compose.writeItHeight)
                    .background(DS.Color.primary, in: Capsule())
                }
                .buttonStyle(PressableStyle())
                .disabled(model.aiPrompt.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
            }
        }
        .padding(DS.Compose.aiCardPadding)
        .background(DS.Color.card, in: .ds(DS.Compose.aiCardRadius))
        .overlay(RoundedRectangle(cornerRadius: DS.Compose.aiCardRadius, style: .continuous).strokeBorder(DS.Color.primary, lineWidth: DS.Border.emphasis))
    }
}

// MARK: - State 6: refine bar

struct AIDraftBar: View {
    let model: ComposeModel

    var body: some View {
        VStack(spacing: DS.Space.s12) {
            ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: DS.Space.s8) {
                    ForEach(ComposeModel.Refine.allCases) { refine in
                        chip(refine.title) { model.writeIt(refine: refine) }
                    }
                    chip("Edit prompt") { model.editPrompt() }
                }
            }
            .scrollClipDisabled()
            HStack(spacing: DS.Space.s8) {
                Button { model.tryAgain() } label: {
                    Text("Try again")
                        .textStyle(DS.Compose.aiBarLabel)
                        .foregroundStyle(DS.Color.ink)
                        .padding(.horizontal, DS.Space.s16)
                        .frame(height: DS.Compose.aiBarButton)
                        .overlay(Capsule().strokeBorder(DS.Color.line, lineWidth: DS.Border.hairline))
                        .background(DS.Color.card, in: Capsule())
                }
                .buttonStyle(PressableStyle())
                Button { model.useAIDraft() } label: {
                    Text("Use this draft")
                        .textStyle(DS.Compose.aiBarLabel)
                        .foregroundStyle(DS.Color.onPrimary)
                        .frame(maxWidth: .infinity)
                        .frame(height: DS.Compose.aiBarButton)
                        .background(DS.Color.primary, in: Capsule())
                }
                .buttonStyle(PressableStyle())
            }
        }
        .disabled(model.ai == .streaming)
        .opacity(model.ai == .streaming ? 0.5 : 1)
    }

    private func chip(_ title: String, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Text(title)
                .textStyle(DS.Compose.chipLabel)
                .foregroundStyle(DS.Color.softInk)
                .padding(.horizontal, DS.Space.s16)
                .frame(minHeight: DS.Compose.refineChip)
                .background(DS.Color.soft, in: Capsule())
                .frame(minHeight: DS.Size.minHit)
                .contentShape(Rectangle())
        }
        .buttonStyle(PressableStyle())
    }
}

// MARK: - Pickers

struct ComposePickerSheet: View {
    let request: ComposeModel.PickerRequest
    let model: ComposeModel
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        switch request {
        case .photos: PhotoPicker(model: model, dismiss: { dismiss() })
        case .camera:
            if UIImagePickerController.isSourceTypeAvailable(.camera) {
                CameraPicker(model: model, dismiss: { dismiss() })
            } else {
                unavailable("The camera isn't available on this device.")
            }
        case .scan:
            if VNDocumentCameraViewController.isSupported {
                DocumentScanner(model: model, dismiss: { dismiss() })
            } else {
                unavailable("Document scanning isn't available on this device.")
            }
        case .files: FilePicker(model: model, dismiss: { dismiss() })
        }
    }

    private func unavailable(_ text: String) -> some View {
        EmptyStateCard(icon: .pm(.camera), title: "Not available", message: text, actionTitle: "Close") { dismiss() }
            .padding(DS.Space.screenH)
            .presentationDetents([.medium])
    }
}

private struct PhotoPicker: UIViewControllerRepresentable {
    let model: ComposeModel
    let dismiss: () -> Void

    func makeUIViewController(context: Context) -> PHPickerViewController {
        var configuration = PHPickerConfiguration()
        configuration.filter = .any(of: [.images, .videos])
        configuration.selectionLimit = 0
        configuration.selection = .ordered
        let picker = PHPickerViewController(configuration: configuration)
        picker.delegate = context.coordinator
        return picker
    }

    func updateUIViewController(_ controller: PHPickerViewController, context: Context) {}
    func makeCoordinator() -> Coordinator { Coordinator(parent: self) }

    final class Coordinator: NSObject, PHPickerViewControllerDelegate {
        let parent: PhotoPicker
        init(parent: PhotoPicker) { self.parent = parent }

        func picker(_ picker: PHPickerViewController, didFinishPicking results: [PHPickerResult]) {
            parent.dismiss()
            for result in results {
                let provider = result.itemProvider
                guard let type = provider.registeredContentTypes.first(where: { $0.conforms(to: .image) || $0.conforms(to: .movie) }) else { continue }
                let name = (provider.suggestedName ?? "Photo") + "." + (type.preferredFilenameExtension ?? "jpg")
                _ = provider.loadDataRepresentation(for: type) { data, _ in
                    guard let data else { return }
                    Task { @MainActor in
                        self.parent.model.attach(data, filename: name, contentType: type.preferredMIMEType ?? "image/jpeg")
                    }
                }
            }
        }
    }
}

private struct CameraPicker: UIViewControllerRepresentable {
    let model: ComposeModel
    let dismiss: () -> Void

    func makeUIViewController(context: Context) -> UIImagePickerController {
        let picker = UIImagePickerController()
        picker.sourceType = .camera
        picker.delegate = context.coordinator
        return picker
    }

    func updateUIViewController(_ controller: UIImagePickerController, context: Context) {}
    func makeCoordinator() -> Coordinator { Coordinator(parent: self) }

    final class Coordinator: NSObject, UIImagePickerControllerDelegate, UINavigationControllerDelegate {
        let parent: CameraPicker
        init(parent: CameraPicker) { self.parent = parent }

        func imagePickerController(_ picker: UIImagePickerController, didFinishPickingMediaWithInfo info: [UIImagePickerController.InfoKey: Any]) {
            if let image = info[.originalImage] as? UIImage, let data = image.jpegData(compressionQuality: 0.9) {
                let name = "Photo \(Date.now.formatted(.dateTime.year().month(.twoDigits).day(.twoDigits).hour().minute())).jpg"
                parent.model.attach(data, filename: name.replacingOccurrences(of: ":", with: "."), contentType: "image/jpeg")
            }
            parent.dismiss()
        }

        func imagePickerControllerDidCancel(_ picker: UIImagePickerController) { parent.dismiss() }
    }
}

private struct DocumentScanner: UIViewControllerRepresentable {
    let model: ComposeModel
    let dismiss: () -> Void

    func makeUIViewController(context: Context) -> VNDocumentCameraViewController {
        let scanner = VNDocumentCameraViewController()
        scanner.delegate = context.coordinator
        return scanner
    }

    func updateUIViewController(_ controller: VNDocumentCameraViewController, context: Context) {}
    func makeCoordinator() -> Coordinator { Coordinator(parent: self) }

    final class Coordinator: NSObject, VNDocumentCameraViewControllerDelegate {
        let parent: DocumentScanner
        init(parent: DocumentScanner) { self.parent = parent }

        /// All pages become one PDF named "Scan <date>.pdf". The sheet closes at once; the PDF is built
        /// off the main thread and attached when it's ready.
        func documentCameraViewController(_ controller: VNDocumentCameraViewController, didFinishWith scan: VNDocumentCameraScan) {
            let pages = (0..<scan.pageCount).map { scan.imageOfPage(at: $0) }
            let name = "Scan \(Date.now.formatted(date: .abbreviated, time: .omitted)).pdf"
            let model = parent.model
            parent.dismiss()
            Task {
                let data = await ScanPDF.make(pages)
                model.attach(data, filename: name, contentType: "application/pdf")
            }
        }

        func documentCameraViewControllerDidCancel(_ controller: VNDocumentCameraViewController) { parent.dismiss() }
        func documentCameraViewController(_ controller: VNDocumentCameraViewController, didFailWithError error: Error) { parent.dismiss() }
    }
}

/// Scanned pages as a mail-sized PDF. Camera pages are ~12 MP raw bitmaps; drawn as they are, a
/// three-page scan is tens of MB. Each page is scaled to about 200 dpi on US Letter and stored as JPEG,
/// which keeps text crisp at a fraction of the size.
nonisolated enum ScanPDF {
    /// The long edge of a page in pixels (11 in × 200 dpi).
    static let maxEdge: CGFloat = 2_200
    static let jpegQuality: CGFloat = 0.75

    @concurrent static func make(_ pages: [UIImage]) async -> Data {
        let data = NSMutableData()
        UIGraphicsBeginPDFContextToData(data, .zero, nil)
        for page in pages {
            let scale = min(1, maxEdge / max(page.size.width, page.size.height))
            let size = CGSize(width: (page.size.width * scale).rounded(), height: (page.size.height * scale).rounded())
            let format = UIGraphicsImageRendererFormat()
            format.scale = 1
            format.opaque = true
            let scaled = UIGraphicsImageRenderer(size: size, format: format).image { _ in
                page.draw(in: CGRect(origin: .zero, size: size))
            }
            // The page keeps its point size; only the pixels inside it shrink.
            let bounds = CGRect(origin: .zero, size: page.size)
            UIGraphicsBeginPDFPageWithInfo(bounds, nil)
            let image = scaled.jpegData(compressionQuality: jpegQuality).flatMap(UIImage.init(data:)) ?? scaled
            image.draw(in: bounds)
        }
        UIGraphicsEndPDFContext()
        return data as Data
    }
}

private struct FilePicker: UIViewControllerRepresentable {
    let model: ComposeModel
    let dismiss: () -> Void

    func makeUIViewController(context: Context) -> UIDocumentPickerViewController {
        let picker = UIDocumentPickerViewController(forOpeningContentTypes: [.item], asCopy: true)
        picker.allowsMultipleSelection = true
        picker.delegate = context.coordinator
        return picker
    }

    func updateUIViewController(_ controller: UIDocumentPickerViewController, context: Context) {}
    func makeCoordinator() -> Coordinator { Coordinator(parent: self) }

    final class Coordinator: NSObject, UIDocumentPickerDelegate {
        let parent: FilePicker
        init(parent: FilePicker) { self.parent = parent }

        func documentPicker(_ controller: UIDocumentPickerViewController, didPickDocumentsAt urls: [URL]) {
            for url in urls {
                guard let data = try? Data(contentsOf: url) else { continue }
                let type = UTType(filenameExtension: url.pathExtension)?.preferredMIMEType ?? "application/octet-stream"
                parent.model.attach(data, filename: url.lastPathComponent, contentType: type)
            }
            parent.dismiss()
        }

        func documentPickerWasCancelled(_ controller: UIDocumentPickerViewController) { parent.dismiss() }
    }
}
