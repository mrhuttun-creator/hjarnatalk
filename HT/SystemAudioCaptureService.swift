import Foundation
import AVFoundation

final class SystemAudioCaptureService {

    static let shared = SystemAudioCaptureService()

    var onBuffer: ((AVAudioPCMBuffer) -> Void)?

    private(set) var isCapturing = false
    private(set) var selectedProcess: AudioProcess?

    private var tap: ProcessTap?
    private var recorder: ProcessTapRecorder?

    private init() {}

    func startCapture(for process: AudioProcess) throws {

        // Preserve the callback set prior to calling startCapture
        let existingOnBuffer = onBuffer

        stopCapture()

        // Restore the callback after teardown
        onBuffer = existingOnBuffer

        let newTap = ProcessTap(process: process)

        let fileURL = FileManager.default.temporaryDirectory
            .appendingPathComponent(UUID().uuidString)
            .appendingPathExtension("caf")

        let newRecorder = ProcessTapRecorder(
            fileURL: fileURL,
            tap: newTap
        )

        newRecorder.onPCMBuffer = { [weak self] buffer in
            self?.onBuffer?(buffer)
        }


        do {
            try newRecorder.start()
        } catch {
            newRecorder.onPCMBuffer = nil
            newTap.invalidate()
            throw error
        }

        tap = newTap
        recorder = newRecorder
        selectedProcess = process
        isCapturing = true
    }

    func stopCapture() {

        onBuffer = nil

        recorder?.onPCMBuffer = nil
        recorder?.stop()
        recorder = nil

        tap?.invalidate()
        tap = nil

        selectedProcess = nil
        isCapturing = false
    }
}
