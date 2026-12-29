import AVFoundation
import AVKit
import Photos
import UIKit

/// Đọc thư viện ảnh thật (PHAsset) và mở ảnh/video cho Dart.
enum MediaService {
    typealias MediaMap = [String: Any]

    // MARK: - Media gần đây

    /// Trả tối đa `limit` ảnh/video mới nhất. `path` là thumbnail JPG xuất
    /// ra thư mục tạm, `uri` là localIdentifier của PHAsset.
    /// Chưa được cấp quyền đọc thư viện thì trả danh sách rỗng (không giả).
    static func recentMedia(limit: Int, completion: @escaping ([MediaMap]) -> Void) {
        let fetchAndExport = {
            DispatchQueue.global(qos: .userInitiated).async {
                let options = PHFetchOptions()
                options.sortDescriptors = [
                    NSSortDescriptor(key: "creationDate", ascending: false)
                ]
                options.fetchLimit = max(limit, 0)
                options.predicate = NSPredicate(
                    format: "mediaType == %d OR mediaType == %d",
                    PHAssetMediaType.image.rawValue,
                    PHAssetMediaType.video.rawValue
                )
                let assets = PHAsset.fetchAssets(with: options)
                var results: [MediaMap] = []
                let manager = PHImageManager.default()
                let requestOptions = PHImageRequestOptions()
                requestOptions.isSynchronous = true
                requestOptions.deliveryMode = .highQualityFormat
                requestOptions.resizeMode = .fast
                requestOptions.isNetworkAccessAllowed = true

                assets.enumerateObjects { asset, _, _ in
                    var thumbnailPath = ""
                    manager.requestImage(
                        for: asset,
                        targetSize: CGSize(width: 400, height: 400),
                        contentMode: .aspectFill,
                        options: requestOptions
                    ) { image, _ in
                        guard let image, let data = image.jpegData(compressionQuality: 0.8)
                        else { return }
                        let url = FileManager.default.temporaryDirectory
                            .appendingPathComponent(
                                "thumb-\(asset.localIdentifier.replacingOccurrences(of: "/", with: "_")).jpg"
                            )
                        if (try? data.write(to: url, options: .atomic)) != nil {
                            thumbnailPath = url.path
                        }
                    }
                    let resources = PHAssetResource.assetResources(for: asset)
                    let name = resources.first?.originalFilename
                        ?? (asset.mediaType == .video ? "video.mp4" : "photo.jpg")
                    results.append([
                        "path": thumbnailPath,
                        "uri": asset.localIdentifier,
                        "isVideo": asset.mediaType == .video,
                        "name": name,
                    ])
                }
                DispatchQueue.main.async { completion(results) }
            }
        }

        switch PHPhotoLibrary.authorizationStatus(for: .readWrite) {
        case .authorized, .limited:
            fetchAndExport()
        case .notDetermined:
            PHPhotoLibrary.requestAuthorization(for: .readWrite) { status in
                if status == .authorized || status == .limited {
                    fetchAndExport()
                } else {
                    DispatchQueue.main.async { completion([]) }
                }
            }
        default:
            completion([])
        }
    }

    // MARK: - Mở media

    /// Video: phát thật bằng AVPlayerViewController.
    /// Ảnh: trình xem native đơn giản, vuốt xuống hoặc nút Đóng để thoát.
    /// Ưu tiên file tại `path` nếu tồn tại, không thì PHAsset theo `uri`.
    static func openMedia(
        uri: String?,
        path: String?,
        isVideo: Bool,
        completion: @escaping (Bool) -> Void
    ) {
        DispatchQueue.main.async {
            guard let presenter = topViewController() else {
                completion(false)
                return
            }
            if let path, !path.isEmpty, FileManager.default.fileExists(atPath: path),
               !isThumbnailPath(path) {
                let url = URL(fileURLWithPath: path)
                if isVideo {
                    presentPlayer(url: url, from: presenter)
                    completion(true)
                } else if let image = UIImage(contentsOfFile: path) {
                    presentImage(image, from: presenter)
                    completion(true)
                } else {
                    completion(false)
                }
                return
            }
            guard let uri, !uri.isEmpty else {
                completion(false)
                return
            }
            let assets = PHAsset.fetchAssets(withLocalIdentifiers: [uri], options: nil)
            guard let asset = assets.firstObject else {
                completion(false)
                return
            }
            if asset.mediaType == .video {
                let options = PHVideoRequestOptions()
                options.isNetworkAccessAllowed = true
                options.deliveryMode = .automatic
                PHImageManager.default().requestAVAsset(
                    forVideo: asset, options: options
                ) { avAsset, _, _ in
                    DispatchQueue.main.async {
                        guard let avAsset else {
                            completion(false)
                            return
                        }
                        let player = AVPlayer(playerItem: AVPlayerItem(asset: avAsset))
                        let controller = AVPlayerViewController()
                        controller.player = player
                        presenter.present(controller, animated: true) {
                            player.play()
                        }
                        completion(true)
                    }
                }
            } else {
                let options = PHImageRequestOptions()
                options.isNetworkAccessAllowed = true
                options.deliveryMode = .highQualityFormat
                PHImageManager.default().requestImage(
                    for: asset,
                    targetSize: PHImageManagerMaximumSize,
                    contentMode: .aspectFit,
                    options: options
                ) { image, info in
                    // Bỏ qua bản mờ tải dần, chỉ hiện bản cuối.
                    if let degraded = info?[PHImageResultIsDegradedKey] as? Bool, degraded {
                        return
                    }
                    DispatchQueue.main.async {
                        guard let image else {
                            completion(false)
                            return
                        }
                        presentImage(image, from: presenter)
                        completion(true)
                    }
                }
            }
        }
    }

    /// Thumbnail xuất ra thư mục tạm không phải file gốc để mở xem.
    private static func isThumbnailPath(_ path: String) -> Bool {
        URL(fileURLWithPath: path).lastPathComponent.hasPrefix("thumb-")
    }

    private static func presentPlayer(url: URL, from presenter: UIViewController) {
        let player = AVPlayer(url: url)
        let controller = AVPlayerViewController()
        controller.player = player
        presenter.present(controller, animated: true) {
            player.play()
        }
    }

    private static func presentImage(_ image: UIImage, from presenter: UIViewController) {
        let viewer = PhotoViewerViewController(image: image)
        viewer.modalPresentationStyle = .fullScreen
        presenter.present(viewer, animated: true)
    }

    private static func topViewController() -> UIViewController? {
        let scenes = UIApplication.shared.connectedScenes
            .compactMap { $0 as? UIWindowScene }
        let window = scenes.flatMap(\.windows).first { $0.isKeyWindow }
            ?? scenes.flatMap(\.windows).first
        var controller = window?.rootViewController
        while let presented = controller?.presentedViewController {
            controller = presented
        }
        return controller
    }
}

/// Trình xem ảnh native tối giản: ảnh vừa khung, chạm để đóng.
private final class PhotoViewerViewController: UIViewController {
    private let image: UIImage

    init(image: UIImage) {
        self.image = image
        super.init(nibName: nil, bundle: nil)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("init(coder:) không được dùng")
    }

    override func viewDidLoad() {
        super.viewDidLoad()
        view.backgroundColor = .black
        let imageView = UIImageView(image: image)
        imageView.contentMode = .scaleAspectFit
        imageView.translatesAutoresizingMaskIntoConstraints = false
        view.addSubview(imageView)
        NSLayoutConstraint.activate([
            imageView.leadingAnchor.constraint(equalTo: view.leadingAnchor),
            imageView.trailingAnchor.constraint(equalTo: view.trailingAnchor),
            imageView.topAnchor.constraint(equalTo: view.topAnchor),
            imageView.bottomAnchor.constraint(equalTo: view.bottomAnchor),
        ])

        let closeButton = UIButton(type: .system)
        closeButton.setTitle("Đóng", for: .normal)
        closeButton.setTitleColor(.white, for: .normal)
        closeButton.titleLabel?.font = .systemFont(ofSize: 17, weight: .semibold)
        closeButton.translatesAutoresizingMaskIntoConstraints = false
        closeButton.addTarget(self, action: #selector(close), for: .touchUpInside)
        view.addSubview(closeButton)
        NSLayoutConstraint.activate([
            closeButton.topAnchor.constraint(
                equalTo: view.safeAreaLayoutGuide.topAnchor, constant: 12
            ),
            closeButton.trailingAnchor.constraint(
                equalTo: view.safeAreaLayoutGuide.trailingAnchor, constant: -16
            ),
        ])
    }

    @objc private func close() {
        dismiss(animated: true)
    }
}
