import CoreGraphics
import Foundation
import ImageIO
import UniformTypeIdentifiers

/// Launch a fresh recognizer so a failed Apple OCR session cannot affect the next capture.
struct LocalTextProcess {
    var executableURL = Bundle.main.executableURL

    enum Failure: LocalizedError {
        case noText, unavailable, timedOut

        var errorDescription: String? {
            switch self {
            case .noText:
                return "No readable text was found. Try selecting a clearer or larger portion of the text."
            case .unavailable:
                return "macOS couldn’t read this selection locally. Try a smaller, clearer area or copy the original text with ⌘C if it is selectable."
            case .timedOut:
                return "Local text recognition timed out. Try again with a smaller selection."
            }
        }
    }

    func recognize(_ image: CGImage, preferSpeed: Bool = false) async throws -> String {
        try Task.checkCancellation()
        guard let executableURL else { throw Failure.unavailable }
        let input = try Self.anonymousFile()
        let output = try Self.anonymousFile()
        defer {
            try? input.close()
            try? output.close()
        }

        let bytes = NSMutableData()
        guard let encoder = CGImageDestinationCreateWithData(
            bytes, UTType.png.identifier as CFString, 1, nil
        ) else { throw Failure.unavailable }
        CGImageDestinationAddImage(encoder, image, nil)
        guard CGImageDestinationFinalize(encoder) else { throw Failure.unavailable }
        try input.write(contentsOf: bytes as Data)
        try input.seek(toOffset: 0)
        try Task.checkCancellation()

        let process = Process()
        process.executableURL = executableURL
        process.arguments = [LocalTextWorker.argument]
        if preferSpeed { process.arguments?.append(LocalTextWorker.fastArgument) }
        process.standardInput = input
        process.standardOutput = output
        process.standardError = FileHandle.nullDevice
        try process.run()
        defer {
            if process.isRunning { process.terminate() }
        }

        let clock = ContinuousClock()
        let deadline = clock.now + .seconds(75)
        while process.isRunning {
            if clock.now >= deadline { throw Failure.timedOut }
            try await Task.sleep(for: .milliseconds(100))
        }
        try Task.checkCancellation()
        guard process.terminationStatus == 0 else { throw Failure.unavailable }
        try output.seek(toOffset: 0)
        guard let data = try output.readToEnd(), let text = String(data: data, encoding: .utf8) else {
            throw Failure.noText
        }
        guard !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { throw Failure.noText }
        return text
    }

    // Unlink before writing any image or text. Only the inherited descriptors
    // can access the contents, and the OS releases them when they are closed.
    private static func anonymousFile() throws -> FileHandle {
        var path = FileManager.default.temporaryDirectory
            .appendingPathComponent("capture-ocr.XXXXXX").path.utf8CString
        return try path.withUnsafeMutableBufferPointer { buffer in
            guard let filename = buffer.baseAddress else { throw Failure.unavailable }
            let fd = mkstemp(filename)
            guard fd >= 0 else { throw Failure.unavailable }
            guard unlink(filename) == 0 else {
                close(fd)
                throw Failure.unavailable
            }
            return FileHandle(fileDescriptor: fd, closeOnDealloc: true)
        }
    }
}
