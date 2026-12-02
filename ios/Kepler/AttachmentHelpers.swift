import Foundation
import SwiftUI
import UIKit
import UniformTypeIdentifiers

enum AttachmentPreparationError: LocalizedError {
    case fileTooLarge(Int)
    case unreadableFile(String)

    var errorDescription: String? {
        switch self {
        case .fileTooLarge(let maxMB):
            return "File is larger than the \(maxMB) MB upload limit."
        case .unreadableFile(let detail):
            return "Could not read file: \(detail)"
        }
    }
}

enum AttachmentPreparer {
    static let maxUploadBytes = 25 * 1024 * 1024
    static let maxImageDimension: CGFloat = 2048
    static let thumbnailDimension: CGFloat = 180

    static func prepareImage(_ image: UIImage, suggestedName: String = "photo.jpg") -> PendingAttachment? {
        let resized = downscale(image, maxDimension: maxImageDimension)
        guard let jpegData = resized.jpegData(compressionQuality: 0.85) else {
            return nil
        }
        let thumbData = downscale(resized, maxDimension: thumbnailDimension)
            .jpegData(compressionQuality: 0.7)
        let finalName = normalizeExtension(suggestedName, fallbackExtension: "jpg")
        return PendingAttachment(
            id: UUID().uuidString,
            filename: finalName,
            mimeType: "image/jpeg",
            data: jpegData,
            kind: "image",
            thumbnailData: thumbData
        )
    }

    static func prepareImageData(_ rawData: Data, suggestedName: String, contentType: UTType? = nil) -> PendingAttachment? {
        guard let image = UIImage(data: rawData) else {
            return nil
        }
        let maxEdge = max(image.size.width * image.scale, image.size.height * image.scale)
        let isPNG = contentType == .png || suggestedName.lowercased().hasSuffix(".png")
        let thumbData = downscale(image, maxDimension: thumbnailDimension)
            .jpegData(compressionQuality: 0.7)

        // Preserve crisp lossless PNG for standard screenshots under 2.5 MB
        if isPNG && rawData.count <= 2_500_000 && maxEdge <= maxImageDimension {
            let finalName = normalizeExtension(suggestedName, fallbackExtension: "png")
            return PendingAttachment(
                id: UUID().uuidString,
                filename: finalName,
                mimeType: "image/png",
                data: rawData,
                kind: "image",
                thumbnailData: thumbData
            )
        }

        return prepareImage(image, suggestedName: suggestedName)
    }

    static func prepareFile(at url: URL) throws -> PendingAttachment {
        let accessed = url.startAccessingSecurityScopedResource()
        defer {
            if accessed {
                url.stopAccessingSecurityScopedResource()
            }
        }

        let data: Data
        do {
            data = try Data(contentsOf: url)
        } catch {
            throw AttachmentPreparationError.unreadableFile(error.localizedDescription)
        }

        guard data.count <= maxUploadBytes else {
            throw AttachmentPreparationError.fileTooLarge(maxUploadBytes / (1024 * 1024))
        }

        let filename = url.lastPathComponent.isEmpty ? "file" : url.lastPathComponent
        let utType = UTType(filenameExtension: url.pathExtension)
        let mimeType = utType?.preferredMIMEType ?? fallbackMimeType(for: url.pathExtension)

        if let utType, utType.conforms(to: .image),
           let prepared = prepareImageData(data, suggestedName: filename, contentType: utType)
        {
            return prepared
        }

        let kind = classifyKind(mimeType: mimeType, ext: url.pathExtension.lowercased())
        return PendingAttachment(
            id: UUID().uuidString,
            filename: filename,
            mimeType: mimeType,
            data: data,
            kind: kind,
            thumbnailData: nil
        )
    }

    private static func downscale(_ image: UIImage, maxDimension: CGFloat) -> UIImage {
        let pixelW = image.size.width * image.scale
        let pixelH = image.size.height * image.scale
        let longest = max(pixelW, pixelH)
        guard longest > maxDimension, longest > 0 else {
            return image
        }
        let ratio = maxDimension / longest
        let targetSize = CGSize(
            width: max(1, (pixelW * ratio).rounded()),
            height: max(1, (pixelH * ratio).rounded())
        )
        let format = UIGraphicsImageRendererFormat()
        format.scale = 1.0
        let renderer = UIGraphicsImageRenderer(size: targetSize, format: format)
        return renderer.image { _ in
            image.draw(in: CGRect(origin: .zero, size: targetSize))
        }
    }

    private static func normalizeExtension(_ name: String, fallbackExtension: String) -> String {
        let base = URL(fileURLWithPath: name).deletingPathExtension().lastPathComponent
        let cleanBase = base.isEmpty ? "photo" : base
        return "\(cleanBase).\(fallbackExtension)"
    }

    private static func classifyKind(mimeType: String, ext: String) -> String {
        if mimeType.hasPrefix("image/") || ["png", "jpg", "jpeg", "heic", "webp", "gif"].contains(ext) {
            return "image"
        }
        if mimeType == "application/pdf" || ext == "pdf" {
            return "pdf"
        }
        if mimeType.hasPrefix("audio/") || ["m4a", "mp3", "wav", "aac"].contains(ext) {
            return "audio"
        }
        if mimeType.hasPrefix("video/") || ["mp4", "mov", "m4v"].contains(ext) {
            return "video"
        }
        return "file"
    }

    private static func fallbackMimeType(for ext: String) -> String {
        switch ext.lowercased() {
        case "pdf": return "application/pdf"
        case "txt", "log": return "text/plain"
        case "md", "markdown": return "text/markdown"
        case "csv": return "text/csv"
        case "json": return "application/json"
        case "png": return "image/png"
        case "jpg", "jpeg": return "image/jpeg"
        case "heic": return "image/heic"
        default: return "application/octet-stream"
        }
    }
}

struct CameraPickerView: UIViewControllerRepresentable {
    let onCapture: (UIImage) -> Void
    @Environment(\.dismiss) private var dismiss

    func makeCoordinator() -> Coordinator {
        Coordinator(onCapture: onCapture, dismiss: dismiss)
    }

    func makeUIViewController(context: Context) -> UIImagePickerController {
        let picker = UIImagePickerController()
        picker.sourceType = .camera
        picker.delegate = context.coordinator
        return picker
    }

    func updateUIViewController(_ uiViewController: UIImagePickerController, context: Context) {}

    final class Coordinator: NSObject, UINavigationControllerDelegate, UIImagePickerControllerDelegate {
        let onCapture: (UIImage) -> Void
        let dismiss: DismissAction

        init(onCapture: @escaping (UIImage) -> Void, dismiss: DismissAction) {
            self.onCapture = onCapture
            self.dismiss = dismiss
        }

        func imagePickerController(
            _ picker: UIImagePickerController,
            didFinishPickingMediaWithInfo info: [UIImagePickerController.InfoKey: Any]
        ) {
            if let image = info[.originalImage] as? UIImage {
                onCapture(image)
            }
            dismiss()
        }

        func imagePickerControllerDidCancel(_ picker: UIImagePickerController) {
            dismiss()
        }
    }
}

final class AttachmentImageCache: @unchecked Sendable {
    static let shared = AttachmentImageCache()

    private let cache: NSCache<NSString, UIImage> = {
        let c = NSCache<NSString, UIImage>()
        c.countLimit = 40
        c.totalCostLimit = 60 * 1024 * 1024
        return c
    }()

    func image(forKey key: String) -> UIImage? {
        cache.object(forKey: key as NSString)
    }

    func store(_ image: UIImage, forKey key: String, byteCost: Int = 0) {
        let cost = byteCost > 0 ? byteCost : Int(image.size.width * image.size.height * image.scale * image.scale * 4)
        cache.setObject(image, forKey: key as NSString, cost: max(1, cost))
    }
}

struct AttachmentPreviewItem: Identifiable {
    let id: String
    let filename: String
    let image: UIImage
}

struct UploadedImageThumbnailView: View {
    @Environment(AppState.self) private var appState
    let attachment: UploadedAttachment
    let isUserBubble: Bool
    let onTapImage: (UIImage) -> Void

    @State private var loadedImage: UIImage?
    @State private var failedToLoad = false

    var body: some View {
        Group {
            if let img = loadedImage {
                Button {
                    onTapImage(img)
                } label: {
                    ZStack(alignment: .bottomLeading) {
                        Image(uiImage: img)
                            .resizable()
                            .scaledToFill()
                            .frame(width: 184, height: 132)
                            .clipped()
                        HStack(spacing: 4) {
                            Text(attachment.filename)
                                .font(.system(size: 10, weight: .semibold))
                                .lineLimit(1)
                            if !attachment.formattedSize.isEmpty {
                                Text(attachment.formattedSize)
                                    .font(.system(size: 10))
                                    .opacity(0.85)
                            }
                        }
                        .foregroundStyle(.white)
                        .padding(.horizontal, 8)
                        .padding(.vertical, 4)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .background(
                            LinearGradient(
                                colors: [Color.black.opacity(0.68), Color.black.opacity(0.0)],
                                startPoint: .bottom,
                                endPoint: .top
                            )
                        )
                    }
                    .frame(width: 184, height: 132)
                    .clipShape(RoundedRectangle(cornerRadius: 10))
                    .overlay(
                        RoundedRectangle(cornerRadius: 10)
                            .stroke(Color.white.opacity(isUserBubble ? 0.25 : 0.12), lineWidth: 1)
                    )
                }
                .buttonStyle(.plain)
                .accessibilityLabel("View \(attachment.filename)")
            } else if failedToLoad {
                HStack(spacing: 6) {
                    Image(systemName: attachment.iconName)
                        .font(.caption)
                    Text(attachment.filename)
                        .font(.caption.weight(.medium))
                        .lineLimit(1)
                    if !attachment.formattedSize.isEmpty {
                        Text(attachment.formattedSize)
                            .font(.caption2)
                            .opacity(0.8)
                    }
                }
                .foregroundStyle(isUserBubble ? KeplerTheme.tealOnAction : KeplerTheme.mainInk)
                .padding(.horizontal, 9)
                .padding(.vertical, 5)
                .background(
                    isUserBubble ? Color.white.opacity(0.18) : KeplerTheme.elevatedSurface,
                    in: RoundedRectangle(cornerRadius: 8)
                )
            } else {
                ZStack {
                    RoundedRectangle(cornerRadius: 10)
                        .fill(isUserBubble ? Color.white.opacity(0.16) : KeplerTheme.elevatedSurface)
                        .frame(width: 184, height: 132)
                    ProgressView()
                        .tint(isUserBubble ? KeplerTheme.tealOnAction : KeplerTheme.tealAction)
                }
            }
        }
        .task(id: attachment.storedName) {
            if let cached = AttachmentImageCache.shared.image(forKey: attachment.storedName) {
                loadedImage = cached
                return
            }
            do {
                let client = try appState.makeClient()
                let data = try await client.fetchUploadData(storedName: attachment.storedName)
                if let img = UIImage(data: data) {
                    AttachmentImageCache.shared.store(img, forKey: attachment.storedName, byteCost: data.count)
                    loadedImage = img
                } else {
                    failedToLoad = true
                }
            } catch {
                failedToLoad = true
            }
        }
    }
}

struct AttachmentLightboxView: View {
    let item: AttachmentPreviewItem
    @Environment(\.dismiss) private var dismiss
    @State private var scale: CGFloat = 1.0
    @State private var lastScale: CGFloat = 1.0

    var body: some View {
        NavigationStack {
            ZStack {
                Color.black.ignoresSafeArea()
                Image(uiImage: item.image)
                    .resizable()
                    .scaledToFit()
                    .scaleEffect(scale)
                    .gesture(
                        MagnifyGesture()
                            .onChanged { value in
                                scale = min(max(1.0, lastScale * value.magnification), 5.0)
                            }
                            .onEnded { _ in
                                lastScale = scale
                            }
                    )
                    .onTapGesture(count: 2) {
                        withAnimation(.easeInOut(duration: 0.2)) {
                            scale = scale > 1.2 ? 1.0 : 2.5
                            lastScale = scale
                        }
                    }
            }
            .navigationTitle(item.filename)
            .navigationBarTitleDisplayMode(.inline)
            .toolbarColorScheme(.dark, for: .navigationBar)
            .toolbarBackground(.visible, for: .navigationBar)
            .toolbar {
                ToolbarItem(placement: .topBarTrailing) {
                    Button("Done") { dismiss() }
                        .fontWeight(.semibold)
                }
            }
        }
    }
}
