import CoreMediaIO
import Foundation

// The virtual camera. macOS runs this as a camera extension: it shows up in
// other apps as a camera called "Pocket Monitor". It has two streams. The app
// feeds finished frames into the sink; the source hands them on to whichever
// app has picked the camera. With nothing feeding it, it shows a plain frame.

let provider = CameraProvider(clientQueue: nil)
CMIOExtensionProvider.startService(provider: provider.provider)
CFRunLoopRun()
