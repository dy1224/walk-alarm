import AVFoundation
import SwiftUI

/// 울림 화면 배경에 깔리는 후면 카메라 프리뷰. 위에 흐림과 그라데이션을 덮어 쓴다.
struct CameraPreview: UIViewRepresentable {

    let session: AVCaptureSession

    func makeUIView(context: Context) -> PreviewView {
        let view = PreviewView()
        view.previewLayer.session = session
        view.previewLayer.videoGravity = .resizeAspectFill
        view.isUserInteractionEnabled = false
        return view
    }

    func updateUIView(_ uiView: PreviewView, context: Context) {}

    final class PreviewView: UIView {
        override class var layerClass: AnyClass { AVCaptureVideoPreviewLayer.self }

        var previewLayer: AVCaptureVideoPreviewLayer {
            // layerClass를 바꿨으므로 항상 이 형이다.
            layer as! AVCaptureVideoPreviewLayer
        }
    }
}
