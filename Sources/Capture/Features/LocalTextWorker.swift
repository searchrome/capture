import Foundation
import ImageIO
import Vision

enum LocalTextWorker {
    static let argument = "--local-text-worker"
    static let fastArgument = "--fast"

    static func run(preferSpeed: Bool) async throws {
        defer {
            try? FileHandle.standardOutput.close()
        }
        let input = FileHandle.standardInput.readDataToEndOfFile()
        guard let source = CGImageSourceCreateWithData(input as CFData, nil),
              let image = CGImageSourceCreateImageAtIndex(source, 0, nil) else {
            throw LocalTextProcess.Failure.unavailable
        }
        if preferSpeed {
            let observations = try? await TextRecognizer.shared.recognize(
                image, usesLanguageCorrection: false, level: .fast)
            let text = format(observations ?? [])
            if !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                try FileHandle.standardOutput.write(contentsOf: Data(text.utf8))
                return
            }
        }
        let text = try await accurateTranscript(for: image)
        try FileHandle.standardOutput.write(contentsOf: Data(text.utf8))
    }

    private static func accurateTranscript(for image: CGImage) async throws -> String {
        let observations: [VNRecognizedTextObservation]
        do {
            observations = try await TextRecognizer.shared.recognize(image, usesLanguageCorrection: false)
        } catch {
            return try await LocalTextRecovery.transcript(for: image, after: error)
        }
        return format(observations)
    }

    private static func format(_ observations: [VNRecognizedTextObservation]) -> String {
        // Vision coordinates have their origin at the lower left. Group overlapping
        // boxes into rows, then read each row from left to right.
        var rows: [[VNRecognizedTextObservation]] = []
        for observation in observations.sorted(by: { $0.boundingBox.midY > $1.boundingBox.midY }) {
            if let index = rows.firstIndex(where: { row in
                row.contains { item in
                    let a = item.boundingBox, b = observation.boundingBox
                    return min(a.maxY, b.maxY) - max(a.minY, b.minY) > min(a.height, b.height) * 0.5
                }
            }) {
                rows[index].append(observation)
            } else {
                rows.append([observation])
            }
        }
        return rows.map { row in
            row.sorted { $0.boundingBox.minX < $1.boundingBox.minX }
                .compactMap { $0.topCandidates(1).first?.string }.joined(separator: " ")
        }.joined(separator: "\n")
    }
}
