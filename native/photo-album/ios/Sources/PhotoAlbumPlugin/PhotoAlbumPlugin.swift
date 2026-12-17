import Foundation
import Capacitor
import ImageIO
import Photos
import UIKit
import UniformTypeIdentifiers

/**
 * 自定义相册（按日期分组、多选、选完立即关）。
 *
 * 为什么不用 @capacitor/camera：
 *   · pickImages 是系统 PHPicker，界面不是我们要的；
 *   · chooseFromGallery 是 IONCAMR 自绘相册，关窗前要等整批导出。
 *
 * 这里自己用 UICollectionView + PHAsset 画相册：
 *   · lazy=true（推荐）：点「添加」先 dismiss，立即返回轻量 asset 元数据列表（0 磁盘/0 解码内存），
 *     上传流水线轮到哪张再调用 exportAsset 按需导出单张、传完调用 cleanupFile 立即删临时文件；
 *     一次选 150~1000+ 张也不会触发 iOS Jetsam 内存闪退。
 *   · lazy=false（兼容旧前端）：在后台串行 + autoreleasepool + ImageIO 流式转码导出。
 */
@objc(PhotoAlbumPlugin)
public class PhotoAlbumPlugin: CAPPlugin, CAPBridgedPlugin {

    public let identifier = "PhotoAlbumPlugin"
    public let jsName = "PhotoAlbum"
    public let pluginMethods: [CAPPluginMethod] = [
        CAPPluginMethod(name: "pick", returnType: CAPPluginReturnPromise),
        CAPPluginMethod(name: "exportAsset", returnType: CAPPluginReturnPromise),
        CAPPluginMethod(name: "cleanupFile", returnType: CAPPluginReturnPromise),
        CAPPluginMethod(name: "checkPermissions", returnType: CAPPluginReturnPromise),
        CAPPluginMethod(name: "requestPermissions", returnType: CAPPluginReturnPromise)
    ]

    private var call: CAPPluginCall?
    private var album: PhotoAlbumViewController?

    /// 串行导出队列：确保同一时刻最多只解码 1 张全尺寸大图，彻底避免并发解码叠加峰值内存。
    private let exportQueue = DispatchQueue(label: "com.example.clouddisk.photo-album.export", qos: .userInitiated)

    @objc override public func checkPermissions(_ call: CAPPluginCall) {
        call.resolve(["photos": permissionState()])
    }

    @objc override public func requestPermissions(_ call: CAPPluginCall) {
        PHPhotoLibrary.requestAuthorization(for: .readWrite) { _ in
            DispatchQueue.main.async { call.resolve(["photos": self.permissionState()]) }
        }
    }

    private func permissionState() -> String {
        switch PHPhotoLibrary.authorizationStatus(for: .readWrite) {
        case .authorized: return "granted"
        case .limited: return "limited"
        case .denied, .restricted: return "denied"
        case .notDetermined: return "prompt"
        @unknown default: return "prompt"
        }
    }

    @objc func pick(_ call: CAPPluginCall) {
        // Capacitor 可能在非主线程调用插件方法；UIViewController 的 present 必须在主线程，
        // 否则第二次打开相册（权限已是 authorized、不再走 requestAuthorization 回调）会崩。
        DispatchQueue.main.async { [weak self] in
            self?.handlePick(call)
        }
    }

    /**
     * @author xuyaodong&ant
     * @date 2026/11/30 17:48
     * @description: 按需导出单张相册资源到临时文件，配合串行队列与 autoreleasepool 控制内存峰值。
     */
    @objc func exportAsset(_ call: CAPPluginCall) {
        guard let assetId = call.getString("id"), !assetId.isEmpty else {
            call.reject("缺少资源 ID")
            return
        }
        let dir = Self.tempDirectory()
        exportQueue.async { [weak self] in
            guard let self else {
                DispatchQueue.main.async { call.reject("插件已释放") }
                return
            }
            var exported: [String: Any]?
            autoreleasepool {
                let fetched = PHAsset.fetchAssets(withLocalIdentifiers: [assetId], options: nil)
                guard let asset = fetched.firstObject else { return }
                exported = self.write(asset: asset, to: dir)
            }
            DispatchQueue.main.async {
                guard var item = exported else {
                    call.reject("导出照片失败")
                    return
                }
                if let path = item["path"] as? String,
                   let url = URL(string: path),
                   let web = self.bridge?.portablePath(fromLocalURL: url) {
                    item["webPath"] = web.absoluteString
                }
                call.resolve(item)
            }
        }
    }

    /**
     * @author xuyaodong&ant
     * @date 2026/11/30 17:48
     * @description: 删除已上传完成的单个临时文件，避免批量上传时临时目录撑爆设备存储。
     */
    @objc func cleanupFile(_ call: CAPPluginCall) {
        let rawPath = call.getString("path") ?? ""
        guard !rawPath.isEmpty else {
            call.resolve()
            return
        }
        let dirPath = Self.tempDirectory().standardizedFileURL.path
        let targetURL: URL
        if rawPath.hasPrefix("file://"), let u = URL(string: rawPath) {
            targetURL = u.standardizedFileURL
        } else {
            targetURL = URL(fileURLWithPath: rawPath).standardizedFileURL
        }
        // 安全限制：只允许删除插件自己临时目录下的文件
        if targetURL.path.hasPrefix(dirPath) {
            try? FileManager.default.removeItem(at: targetURL)
        }
        call.resolve()
    }

    private func handlePick(_ call: CAPPluginCall) {
        guard self.call == nil, self.album == nil else {
            call.reject("相册选择尚未结束")
            return
        }
        let rawLimit = call.getInt("limit") ?? 0
        let limit = rawLimit > 0 ? rawLimit : Int.max
        let lazy = call.getBool("lazy") ?? false
        self.call = call

        switch PHPhotoLibrary.authorizationStatus(for: .readWrite) {
        case .authorized, .limited:
            present(limit: limit, lazy: lazy, call: call)
        case .notDetermined:
            PHPhotoLibrary.requestAuthorization(for: .readWrite) { [weak self] result in
                DispatchQueue.main.async {
                    guard let self = self else {
                        call.reject("无法打开相册")
                        return
                    }
                    if result == .authorized || result == .limited {
                        self.present(limit: limit, lazy: lazy, call: call)
                    } else {
                        self.call = nil
                        call.reject("没有相册访问权限")
                    }
                }
            }
        default:
            self.call = nil
            call.reject("没有相册访问权限")
        }
    }

    private func present(limit: Int, lazy: Bool, call: CAPPluginCall) {
        // 已在主线程调用
        guard let bridge = self.bridge, let host = bridge.viewController else {
            self.call = nil
            call.reject("无法打开相册")
            return
        }
        // 上一次相册还在关闭动画里时，直接再 present 会抛异常闪退
        guard host.presentedViewController == nil else {
            self.call = nil
            call.reject("上一个相册仍在关闭")
            return
        }
        let album = PhotoAlbumViewController(limit: limit)
        album.onCancel = { [weak self] in
            self?.call = nil
            self?.album = nil
            call.reject("User cancelled photos app")
        }
        album.onDone = { [weak self] assets in
            if lazy {
                self?.resolveLazy(assets: assets, call: call)
            } else {
                self?.export(assets: assets, call: call)
            }
        }
        self.album = album
        host.present(album, animated: true, completion: nil)
    }

    /**
     * @author xuyaodong&ant
     * @date 2026/11/30 17:48
     * @description: 懒导出模式：立即返回选中资源的轻量元数据列表，避免一次性全量解码导致 OOM。
     */
    private func resolveLazy(assets: [PHAsset], call: CAPPluginCall) {
        self.album = nil
        guard !assets.isEmpty else {
            self.call = nil
            call.reject("没有选择照片")
            return
        }
        exportQueue.async {
            // 仅读取轻量元信息，不解码像素、不写磁盘；用 autoreleasepool 保证大量 asset 零堆积
            let isoFormatter = ISO8601DateFormatter()
            var items: [[String: Any]] = []
            items.reserveCapacity(assets.count)
            for asset in assets {
                autoreleasepool {
                    let isVideo = asset.mediaType == .video
                    let date = asset.creationDate ?? Date()
                    let prefix = isVideo ? "VID" : "IMG"
                    let ext = isVideo ? "mov" : "jpg"
                    let name = "\(prefix)_\(Self.stampFormatter.string(from: date))_\(UUID().uuidString.prefix(6)).\(ext)"
                    items.append([
                        "assetId": asset.localIdentifier,
                        "name": name,
                        "size": 0,
                        "type": isVideo ? "video/quicktime" : "image/jpeg",
                        "creationDate": isoFormatter.string(from: date),
                        "isVideo": isVideo
                    ])
                }
            }
            DispatchQueue.main.async {
                self.call = nil
                call.resolve(["files": items])
            }
        }
    }

    private func export(assets: [PHAsset], call: CAPPluginCall) {
        self.album = nil
        guard !assets.isEmpty else {
            self.call = nil
            call.reject("没有选择照片")
            return
        }
        let dir = Self.tempDirectory()

        exportQueue.async {
            var files: [[String: Any]] = []
            files.reserveCapacity(assets.count)
            for asset in assets {
                // 关键：每张包裹在 autoreleasepool 内，防止批量导出时 Obj-C 临时位图累积触发 Jetsam 闪退
                autoreleasepool {
                    if let file = self.write(asset: asset, to: dir) {
                        files.append(file)
                    }
                }
            }
            DispatchQueue.main.async {
                self.call = nil
                guard !files.isEmpty else {
                    call.reject("导出失败，请重试")
                    return
                }
                // 补上 webPath：JS 里 <img>/fetch 不能直接读 file://
                var output: [[String: Any]] = []
                for file in files {
                    var item = file
                    if let path = file["path"] as? String,
                       let url = URL(string: path),
                       let web = self.bridge?.portablePath(fromLocalURL: url) {
                        item["webPath"] = web.absoluteString
                    }
                    output.append(item)
                }
                call.resolve(["files": output])
            }
        }
    }

    /**
     * @author xuyaodong&ant
     * @date 2026/11/30 17:48
     * @description: 获取并确保插件临时导出目录存在。
     */
    private static func tempDirectory() -> URL {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("photo-album", isDirectory: true)
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        return dir
    }

    /// 把 PHAsset 的原文件写到临时目录。视频走 PHAssetResourceManager，不进 JS；
    /// 照片里 HEIC/HEIF 优先用 ImageIO 流式转码直接写盘（不经 UIImage，极低内存峰值），
    /// 其他格式直接导出原文件。
    private func write(asset: PHAsset, to dir: URL) -> [String: Any]? {
        let resources = PHAssetResource.assetResources(for: asset)
        let preferred: [PHAssetResourceType] = asset.mediaType == .video
            ? [.fullSizeVideo, .video]
            : [.fullSizePhoto, .photo]
        guard let resource = resources.first(where: { preferred.contains($0.type) }) ?? resources.first else {
            return nil
        }

        let originalName = resource.originalFilename
        let ext = (originalName as NSString).pathExtension.isEmpty
            ? (asset.mediaType == .video ? "mov" : "jpg")
            : (originalName as NSString).pathExtension
        let date = asset.creationDate ?? Date()
        let prefix = asset.mediaType == .video ? "VID" : "IMG"
        let base = "\(prefix)_\(Self.stampFormatter.string(from: date))_\(UUID().uuidString.prefix(6))"
        let iso = ISO8601DateFormatter().string(from: date)

        var photoItem: [String: Any]
        // HEIC/HEIF：服务端和电脑浏览器都解不了网格 HDR HEIC，改用 iOS 原生 ImageIO
        // 直接流式转码写 JPEG 文件（0.92 质量视觉无损，内存与体积大幅低于 1.0 UIImage 方案）。
        let lowerExt = ext.lowercased()
        if asset.mediaType == .image && (lowerExt == "heic" || lowerExt == "heif") {
            let dest = dir.appendingPathComponent("\(base).jpg")
            if let size = Self.transcodeHeicToJpegFile(asset: asset, dest: dest) {
                photoItem = [
                    "path": dest.absoluteString,
                    "name": "\(base).jpg",
                    "size": size,
                    "type": "image/jpeg",
                    "creationDate": iso,
                    "isVideo": false
                ]
            } else {
                return nil
            }
        } else {
            let dest = dir.appendingPathComponent("\(base).\(ext)")
            guard let size = write(resource: resource, to: dest) else {
                return nil
            }
            let mime = UTType(resource.uniformTypeIdentifier)?.preferredMIMEType
                ?? (asset.mediaType == .video ? "video/quicktime" : "image/jpeg")
            photoItem = [
                "path": dest.absoluteString,
                "name": "\(base).\(ext)",
                "size": size,
                "type": mime,
                "creationDate": iso,
                "isVideo": asset.mediaType == .video
            ]
        }

        // Live Photo 是一个 image PHAsset，视频存在同一资产的 pairedVideo resource 中。
        // 把照片和配对 MOV 导出为相同文件主名，服务端即可按一个资产配对，避免依赖拍摄时间猜测。
        if asset.mediaType == .image, asset.mediaSubtypes.contains(.photoLive),
           let paired = resources.first(where: {
               $0.type == .fullSizePairedVideo || $0.type == .pairedVideo
           }) {
            let pairedExt = (paired.originalFilename as NSString).pathExtension
            let videoExt = pairedExt.isEmpty ? "mov" : pairedExt
            let videoURL = dir.appendingPathComponent("\(base).\(videoExt)")
            if let videoSize = write(resource: paired, to: videoURL) {
                photoItem["livePhotoVideo"] = [
                    "path": videoURL.absoluteString,
                    "name": "\(base).\(videoExt)",
                    "size": videoSize,
                    "type": "video/quicktime",
                    "creationDate": iso,
                    "isVideo": true
                ]
            } else {
                // 静态照片仍可上传；导出配对视频失败时不丢照片，也不伪造配对关系。
                photoItem["livePhotoVideoError"] = true
            }
        }
        return photoItem
    }

    /** 将单个 PHAssetResource 写入插件临时目录并返回字节数。 */
    private func write(resource: PHAssetResource, to dest: URL) -> Int64? {
        let options = PHAssetResourceRequestOptions()
        options.isNetworkAccessAllowed = true
        let semaphore = DispatchSemaphore(value: 0)
        var writeError: Error?
        PHAssetResourceManager.default().writeData(for: resource, toFile: dest, options: options) { error in
            writeError = error
            semaphore.signal()
        }
        semaphore.wait()
        if writeError != nil {
            try? FileManager.default.removeItem(at: dest)
            return nil
        }
        let attrs = try? FileManager.default.attributesOfItem(atPath: dest.path)
        guard let size = (attrs?[.size] as? NSNumber)?.int64Value, size > 0 else {
            try? FileManager.default.removeItem(at: dest)
            return nil
        }
        return size
    }

    /**
     * @author xuyaodong&ant
     * @date 2026/11/30 17:48
     * @description: 使用 ImageIO 将 HEIC/HEIF 照片直接流式转码写入目标 JPEG 文件，避免全尺寸 UIImage 驻留内存。
     */
    private static func transcodeHeicToJpegFile(asset: PHAsset, dest: URL) -> Int64? {
        // 优先走 requestImageDataAndOrientation + CGImageSource -> CGImageDestination：
        // 直接保留原始 EXIF/方向并流式编码到磁盘，不分配未压缩 RGBA 位图，内存占用最低。
        let dataOptions = PHImageRequestOptions()
        dataOptions.deliveryMode = .highQualityFormat
        dataOptions.isNetworkAccessAllowed = true
        dataOptions.isSynchronous = true

        var rawData: Data?
        PHImageManager.default().requestImageDataAndOrientation(for: asset, options: dataOptions) { data, _, _, _ in
            rawData = data
        }

        if let data = rawData,
           let source = CGImageSourceCreateWithData(data as CFData, [kCGImageSourceShouldCache: false] as CFDictionary),
           let destination = CGImageDestinationCreateWithURL(dest as CFURL, UTType.jpeg.identifier as CFString, 1, nil) {
            let props: [CFString: Any] = [
                kCGImageDestinationLossyCompressionQuality: 0.92
            ]
            CGImageDestinationAddImageFromSource(destination, source, 0, props as CFDictionary)
            if CGImageDestinationFinalize(destination) {
                let attrs = try? FileManager.default.attributesOfItem(atPath: dest.path)
                if let size = (attrs?[.size] as? NSNumber)?.int64Value, size > 0 {
                    return size
                }
            }
            try? FileManager.default.removeItem(at: dest)
        }

        // 兜底：极少数特殊格式走 PHImageManager 解码成 CGImage 后直接写盘
        return autoreleasepool {
            let imgOptions = PHImageRequestOptions()
            imgOptions.deliveryMode = .highQualityFormat
            imgOptions.resizeMode = .none
            imgOptions.isNetworkAccessAllowed = true
            imgOptions.isSynchronous = true

            var cgImage: CGImage?
            PHImageManager.default().requestImage(for: asset,
                                                  targetSize: PHImageManagerMaximumSize,
                                                  contentMode: .aspectFit,
                                                  options: imgOptions) { img, _ in
                cgImage = img?.cgImage
            }
            guard let cgImage,
                  let destination = CGImageDestinationCreateWithURL(dest as CFURL, UTType.jpeg.identifier as CFString, 1, nil) else {
                return nil
            }
            let props: [CFString: Any] = [
                kCGImageDestinationLossyCompressionQuality: 0.92
            ]
            CGImageDestinationAddImage(destination, cgImage, props as CFDictionary)
            guard CGImageDestinationFinalize(destination) else {
                try? FileManager.default.removeItem(at: dest)
                return nil
            }
            let attrs = try? FileManager.default.attributesOfItem(atPath: dest.path)
            return (attrs?[.size] as? NSNumber)?.int64Value
        }
    }

    private static let stampFormatter: DateFormatter = {
        let f = DateFormatter()
        f.locale = Locale(identifier: "en_US_POSIX")
        f.dateFormat = "yyyyMMdd_HHmmss"
        return f
    }()
}
