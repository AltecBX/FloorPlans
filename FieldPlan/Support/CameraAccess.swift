import AVFoundation
import SwiftUI
import UIKit

/// Camera permission, asked for before the camera is needed. If iOS puts its
/// question up once a scan is already running, the scan is interrupted by it.
enum CameraAccess {
    static func request() async -> Bool {
        switch AVCaptureDevice.authorizationStatus(for: .video) {
        case .authorized: return true
        case .notDetermined: return await AVCaptureDevice.requestAccess(for: .video)
        default: return false
        }
    }
}

/// Shown instead of a black screen when camera access has been turned off.
struct CameraDeniedView: View {
    var onClose: (() -> Void)? = nil

    var body: some View {
        VStack(spacing: 16) {
            Image(systemName: "camera.fill")
                .font(.system(size: 44))
                .foregroundStyle(.secondary)
            Text("Camera Is Turned Off")
                .font(.title3.weight(.semibold))
            Text("\(AppInfo.appName) needs the camera to scan rooms and take photos. Tap Open Settings and turn on Camera.")
                .multilineTextAlignment(.center)
                .foregroundStyle(.secondary)
            Button("Open Settings") {
                if let url = URL(string: UIApplication.openSettingsURLString) {
                    UIApplication.shared.open(url)
                }
            }
            .buttonStyle(BigButtonStyle())
            if let onClose {
                Button("Not Now", action: onClose)
                    .buttonStyle(BigButtonStyle(prominent: false))
            }
        }
        .padding(30)
    }
}
