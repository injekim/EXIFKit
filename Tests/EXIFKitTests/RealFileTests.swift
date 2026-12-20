import XCTest
import Foundation
import EXIFKit

/// Runs EXIFKit against the real camera fixtures listed in Scripts/fixtures/manifest.json.
///
/// Skipped when the fixtures are absent (they are git-ignored). Environment:
/// - `EXIFKIT_FIXTURES`: fixture directory (default `<package>/Tests/Fixtures/real`)
/// - `EXIFKIT_MANIFEST`: manifest path (default `<package>/Scripts/fixtures/manifest.json`)
/// - `EXIFKIT_TRUTH`: directory of `<file>.json` main-document-only ground truth
///   (`exiftool -j -a -G3:1 -n`, `Main:` prefix removed). Default: `<file>.exiftool.json` next to the
///   fixture, whose `-G1` keys merge embedded documents (the RW2's JpgFromRaw EXIF lands in `ExifIFD:*`).
/// - `EXIFKIT_OUTPUT`: if set, every output file plus `swift-results.json` is written here
///   for Scripts/verify_real_files.py to check independently.
///
/// Uses only public API that also exists at commit 080a123, so the same file gives a baseline run there.
final class RealFileTests: XCTestCase {

    // Tag IDs as literals: Tag.xmp / Tag.iptc / Tag.photoshop don't exist at the baseline commit.
    private static let xmpTag: UInt16 = 0x02BC
    private static let iptcTag: UInt16 = 0x83BB
    private static let photoshopTag: UInt16 = 0x8649
    /// Offsets to other IFDs: they legitimately change when a table moves.
    private static let pointerTags: Set<UInt16> = [Tag.exifIFDPointer, Tag.gpsIFDPointer, Tag.interopIFDPointer, 0x014A]
    private static let editedIFD0: Set<UInt16> = [Tag.software, Tag.artist, Tag.imageDescription]
    /// EXIF-IFD tags that identify the person, time or device (README "Stripping EXIF"): DateTimeOriginal/Digitized,
    /// OffsetTime*, SubSecTime*, UserComment, ImageUniqueID, CameraOwnerName, Body/LensSerialNumber
    private static let identifyingExif: [UInt16] = [
        0x9003, 0x9004, 0x9010, 0x9011, 0x9012, 0x9290, 0x9291, 0x9292, 0x9286, 0xA420, 0xA430, 0xA431, 0xA435,
    ]
    private static let gpsSetBySetter: Set<UInt16> = [
        Tag.gpsVersionID, Tag.gpsLatitudeRef, Tag.gpsLatitude, Tag.gpsLongitudeRef,
        Tag.gpsLongitude, Tag.gpsAltitudeRef, Tag.gpsAltitude, 0x0009 /* GPSStatus "V" (no fix) is dropped */,
    ]
    /// Messages of the EXIFError cases that are documented limitations, not bugs.
    private static let limitationMessages = [
        "adding boxes is not supported",          // CR3 without a CMT4 box
        "it must fit in the original",            // CR3 metadata grew past its CMT box
        "Cannot locate EXIF item for writing",    // HEIF without an Exif item
        "a JPEG APP1 segment holds at most 65533", // JPEG APP1 limit
    ]

    private static let packageRoot = URL(fileURLWithPath: #filePath)
        .deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()

    struct Fixture {
        let id: String
        let file: String
        let format: ImageFormat
        let url: URL
    }

    private var results: [[String: Any]] = []

    // MARK: - Entry point

    func testRealFiles() throws {
        let env = ProcessInfo.processInfo.environment
        let fixtureDir = env["EXIFKIT_FIXTURES"].map { URL(fileURLWithPath: $0) }
            ?? Self.packageRoot.appendingPathComponent("Tests/Fixtures/real")
        let manifestURL = env["EXIFKIT_MANIFEST"].map { URL(fileURLWithPath: $0) }
            ?? Self.packageRoot.appendingPathComponent("Scripts/fixtures/manifest.json")
        guard FileManager.default.fileExists(atPath: manifestURL.path),
              FileManager.default.fileExists(atPath: fixtureDir.path) else {
            throw XCTSkip("Real fixtures not found (\(fixtureDir.path)); run Scripts/fetch_fixtures.py")
        }
        let outputDir = env["EXIFKIT_OUTPUT"].map { URL(fileURLWithPath: $0) }
        if let outputDir {
            try FileManager.default.createDirectory(at: outputDir, withIntermediateDirectories: true)
        }

        let manifest = try JSONSerialization.jsonObject(with: Data(contentsOf: manifestURL)) as? [[String: Any]] ?? []
        var fixtures: [Fixture] = []
        for item in manifest {
            guard let id = item["id"] as? String, let file = item["file"] as? String,
                  let raw = item["format"] as? String else { continue }
            guard let format = ImageFormat(rawValue: raw) else {
                XCTFail("\(file): unknown format \(raw)"); continue
            }
            let url = fixtureDir.appendingPathComponent(file)
            guard FileManager.default.fileExists(atPath: url.path) else { continue } // e.g. manual HEIC downloads
            fixtures.append(Fixture(id: id, file: file, format: format, url: url))
        }
        if fixtures.isEmpty { throw XCTSkip("No fixture files present in \(fixtureDir.path)") }

        for fixture in fixtures {
            checkGroundTruth(fixture)
            for op in ["noop", "edit", "removeGPS", "strip"] {
                runOperation(op, on: fixture, outputDir: outputDir)
            }
        }

        if let outputDir {
            let json = try JSONSerialization.data(withJSONObject: results, options: [.prettyPrinted, .sortedKeys])
            try json.write(to: outputDir.appendingPathComponent("swift-results.json"))
        }
    }

    // MARK: - (a) Ground truth

    private func checkGroundTruth(_ fixture: Fixture) {
        var problems: [String] = []
        defer {
            record(fixture, op: "read", status: problems.isEmpty ? "ok" : "fail",
                   message: problems.joined(separator: "; "), output: nil, outputSize: nil)
            for p in problems { XCTFail("\(fixture.file): \(p)") }
        }
        let truthURL = ProcessInfo.processInfo.environment["EXIFKIT_TRUTH"]
            .map { URL(fileURLWithPath: $0).appendingPathComponent(fixture.file + ".json") }
            ?? fixture.url.deletingLastPathComponent().appendingPathComponent(fixture.file + ".exiftool.json")
        guard let truthData = try? Data(contentsOf: truthURL),
              let truth = (try? JSONSerialization.jsonObject(with: truthData) as? [[String: Any]])?.first else {
            problems.append("missing or unreadable \(truthURL.lastPathComponent)"); return
        }
        let s: TIFFStructure
        do { s = try EXIFKit.read(from: fixture.url) } catch {
            problems.append("read threw: \(error)"); return
        }

        func trimmed(_ v: String?) -> String? {
            v?.trimmingCharacters(in: CharacterSet.whitespaces.union(CharacterSet(charactersIn: "\0")))
        }
        func string(_ key: String, _ actual: String?) {
            guard let t = truth[key] else { return }
            let expected = trimmed("\(t)")
            if trimmed(actual) != expected { problems.append("\(key): expected \(expected ?? "nil"), got \(actual ?? "nil")") }
        }
        func number(_ key: String, _ actual: Double?, abs absTol: Double, rel relTol: Double = 0, expected override: Double? = nil) {
            guard let expected = override ?? (truth[key] as? NSNumber)?.doubleValue else { return }
            guard let actual else { problems.append("\(key): expected \(expected), got nil"); return }
            if Swift.abs(actual - expected) > Swift.max(absTol, relTol * Swift.abs(expected)) {
                problems.append("\(key): expected \(expected), got \(actual)")
            }
        }

        string("IFD0:Make", s.make)
        string("IFD0:Model", s.model)
        number("IFD0:Orientation", s.orientation.map(Double.init), abs: 0)
        number("ExifIFD:ISO", s.iso.map(Double.init), abs: 0)
        number("ExifIFD:FNumber", s.fNumber, abs: 0.01, rel: 1e-4)
        number("ExifIFD:ExposureTime", s.exposureTime, abs: 1e-9, rel: 1e-6) // exiftool prints 10 significant digits
        number("ExifIFD:FocalLength", s.focalLength, abs: 0.01)
        string("ExifIFD:DateTimeOriginal", s.dateTimeOriginal)
        string("ExifIFD:LensModel", s.lensModel)
        number("ExifIFD:ExifImageWidth", s.pixelWidth.map(Double.init), abs: 0)
        number("ExifIFD:ExifImageHeight", s.pixelHeight.map(Double.init), abs: 0)
        for (axis, negativeRef, actual) in [("Latitude", "S", s.latitude), ("Longitude", "W", s.longitude)] {
            guard let magnitude = (truth["GPS:GPS\(axis)"] as? NSNumber)?.doubleValue else { continue }
            let ref = truth["GPS:GPS\(axis)Ref"] as? String
            let signed = (truth["Composite:GPS\(axis)"] as? NSNumber)?.doubleValue
                ?? (ref == negativeRef ? -magnitude : magnitude)
            number("GPS:GPS\(axis) (signed)", actual, abs: 1e-6, expected: signed)
        }
    }

    // MARK: - (b) Operations

    private func runOperation(_ op: String, on fixture: Fixture, outputDir: URL?) {
        var outputURL: URL?
        var outputSize: Int?
        do {
            let original = try Data(contentsOf: fixture.url)
            let before = try EXIFKit.read(from: fixture.url)
            let output: Data
            switch op {
            case "noop":
                output = try EXIFKit.write(before, to: original, format: fixture.format)
            case "edit":
                var s = before
                s.ifd0.set(tagID: Tag.software, value: .ascii("EXIFKit test"))
                s.ifd0.set(tagID: Tag.artist, value: .ascii("Tester"))
                s.ifd0.set(tagID: Tag.imageDescription, value: .ascii(String(repeating: "x", count: 200)))
                try s.setGPSCoordinates(latitude: 48.8584, longitude: 2.2945, altitude: 35)
                output = try EXIFKit.write(s, to: original, format: fixture.format)
            case "removeGPS":
                var s = before
                s.gpsIFD = nil
                s.ifd0.remove(tagID: Tag.gpsIFDPointer)
                output = try EXIFKit.write(s, to: original, format: fixture.format)
            default:
                output = try EXIFKit.strip(from: original, format: fixture.format)
            }
            outputSize = output.count

            // Re-read through a file with the original extension, as a user would.
            let ext = fixture.url.pathExtension
            let stem = fixture.url.deletingPathExtension().lastPathComponent
            let dir = outputDir ?? FileManager.default.temporaryDirectory
            let url = dir.appendingPathComponent("\(stem).\(op).\(ext)")
            try output.write(to: url)
            outputURL = url

            var problems = verify(op, before: before, outputURL: url, format: fixture.format)
            // The auto-detecting API must do exactly what the explicit-format one does: detection reports
            // NEF/ARW/PEF/SRW as .tiff, which once made auto strip drop the MakerNote LibRaw needs
            let auto: Data? = switch op {
            case "strip": try EXIFKit.strip(from: original)
            case "noop": try EXIFKit.write(before, to: original)
            default: nil
            }
            if let auto, auto != output { problems.append("auto-detected \(op) differs from \(fixture.format.rawValue) \(op)") }
            if outputDir == nil { try? FileManager.default.removeItem(at: url) }
            record(fixture, op: op, status: problems.isEmpty ? "ok" : "fail",
                   message: problems.joined(separator: "; "),
                   output: outputDir == nil ? nil : url.path, outputSize: outputSize)
            for p in problems { XCTFail("\(fixture.file) [\(op)]: \(p)") }
        } catch let error as EXIFError where Self.limitationMessages.contains(where: { error.description.contains($0) }) {
            record(fixture, op: op, status: "unsupported", message: error.description, output: nil, outputSize: nil)
        } catch {
            record(fixture, op: op, status: "fail", message: "threw: \(error)", output: outputURL?.path, outputSize: outputSize)
            XCTFail("\(fixture.file) [\(op)]: threw \(error)")
        }
    }

    /// Re-reads the output and returns what is wrong with it.
    private func verify(_ op: String, before: TIFFStructure, outputURL: URL, format: ImageFormat) -> [String] {
        var problems: [String] = []
        if op == "strip" {
            // A stripped JPEG/PNG/HEIF may have no EXIF block left at all: then reading throws, which is fine.
            guard let after = try? EXIFKit.read(from: outputURL) else {
                if let o = before.orientation, o != 1, format == .jpeg || format == .png {
                    problems.append("non-default Orientation \(o) was not kept")
                }
                return problems
            }
            // RAW strip keeps an EXIF IFD that holds a MakerNote (README "Stripping EXIF": LibRaw reads white
            // balance and decode parameters there; dropping it leaves NEF/PEF undecodable). Then only its
            // identifying tags must be gone and the MakerNote untouched. Everything else must drop the EXIF IFD.
            let makerNote = before.exifIFD?.value(for: Tag.makerNote)
            // CR3 keeps CMT2 (its EXIF IFD) by design; its MakerNote is CMT3, outside the EXIF IFD
            let mayKeepExif = (makerNote != nil && ![.jpeg, .png, .heif].contains(format)) || format == .cr3
            // CR3 keeps each CMT box as an empty TIFF, which reads back as an empty IFD: nothing is left in it
            if let exif = after.exifIFD, !exif.entries.isEmpty {
                if mayKeepExif {
                    let left = Self.identifyingExif.filter { exif.entry(for: $0) != nil }
                    if !left.isEmpty {
                        problems.append("kept EXIF IFD still has identifying tag(s) " + left.map { "0x" + String($0, radix: 16, uppercase: true) }.joined(separator: ","))
                    }
                    // An RW2's MakerNote is in its preview JPEG (IFD0 0x002E), whose metadata strip scrubs
                    if exif.value(for: Tag.makerNote) != makerNote, format != .rw2 { problems.append("MakerNote changed by strip") }
                } else {
                    problems.append("EXIF IFD still present (\(exif.entries.count) entries)")
                }
            }
            if let gps = after.gpsIFD, !gps.entries.isEmpty { problems.append("GPS IFD still present (\(gps.entries.count) entries)") }
            for tag in [Tag.exifIFDPointer, Tag.gpsIFDPointer, Self.xmpTag, Self.iptcTag, Self.photoshopTag]
            where after.ifd0.entry(for: tag) != nil && !(tag == Tag.exifIFDPointer && mayKeepExif) {
                problems.append("IFD0 still has tag 0x\(String(tag, radix: 16, uppercase: true))")
            }
            if let o = before.orientation, o != 1, format == .jpeg || format == .png, after.orientation != o {
                problems.append("non-default Orientation \(o) was not kept (got \(after.orientation.map { "\($0)" } ?? "nil"))")
            }
            if format.isTIFFBased {
                // TIFF-family strip keeps IFD0's image tags (decoders need them); identifying tags may go,
                // and must for the privacy checks in verify_real_files.py, so their removal is not a change here
                let removed: Set<UInt16> = [Tag.exifIFDPointer, Tag.gpsIFDPointer, Self.xmpTag, Self.iptcTag, Self.photoshopTag]
                var identifying: Set<UInt16> = [
                    Tag.imageDescription, Tag.dateTime, Tag.artist, Tag.copyright, 0x013C /* HostComputer */,
                    Tag.dateTimeOriginal, 0xC62F /* CameraSerialNumber */, 0xC634 /* DNGPrivateData */,
                    0x9010, 0x9011, // OffsetTime, OffsetTimeOriginal (some RAWs keep them in IFD0)
                    0x9C9B, 0x9C9C, 0x9C9D, 0x9C9E, 0x9C9F, // XPTitle, XPComment, XPAuthor, XPKeywords, XPSubject
                    0xC65D, 0xC68B, 0xC68C, // DNG RawDataUniqueID, OriginalRawFileName, OriginalRawFileData
                ]
                // RW2 keeps its preview JPEG as an IFD0 value (0x002E): strip may scrub its metadata in place
                if let o = before.ifd0.value(for: 0x002E), let n = after.ifd0.value(for: 0x002E), o != n {
                    if o.count != n.count { problems.append("IFD0 0x2E preview changed size \(o.count) -> \(n.count)") }
                    identifying.insert(0x002E)
                    // Its descriptive IFD0 tags (Software, ...) are read from that JPEG, whose EXIF strip blanks
                    if format == .rw2 { identifying.formUnion([Tag.software, 0x010D, Tag.xmp, 0x4746, 0x4749]) }
                }
                let dropped = identifying.filter { before.ifd0.entry(for: $0) != nil && (after.ifd0.entry(for: $0) == nil || $0 == 0x002E) }
                problems += diff(before.ifd0, after.ifd0, ignoring: Self.pointerTags.union(removed).union(dropped), label: "IFD0")
            }
            return problems
        }

        let after: TIFFStructure
        do { after = try EXIFKit.read(from: outputURL) } catch {
            return ["re-read threw: \(error)"]
        }
        let makerBefore = before.exifIFD?.value(for: Tag.makerNote)?.rawData
        let makerAfter = after.exifIFD?.value(for: Tag.makerNote)?.rawData
        if makerBefore != makerAfter {
            problems.append("MakerNote bytes changed (\(makerBefore?.count ?? 0) -> \(makerAfter?.count ?? 0) bytes)")
        }
        var ifd0Ignored = op == "edit" ? Self.pointerTags.union(Self.editedIFD0) : Self.pointerTags
        // An RW2 keeps its EXIF and GPS IFDs in its preview JPEG (IFD0 0x002E), rewritten in place at the same size
        if format == .rw2, let o = before.ifd0.value(for: 0x002E), let n = after.ifd0.value(for: 0x002E) {
            if o.count != n.count { problems.append("IFD0 0x2E preview changed size \(o.count) -> \(n.count)") }
            ifd0Ignored.insert(0x002E)
        }
        problems += diff(before.ifd0, after.ifd0, ignoring: ifd0Ignored, label: "IFD0")
        problems += diff(before.exifIFD, after.exifIFD, ignoring: Self.pointerTags, label: "EXIF")

        switch op {
        case "noop":
            problems += diff(before.gpsIFD, after.gpsIFD, ignoring: [], label: "GPS")
        case "edit":
            if after.software != "EXIFKit test" { problems.append("Software = \(after.software ?? "nil")") }
            if after.artist != "Tester" { problems.append("Artist = \(after.artist ?? "nil")") }
            if after.imageDescription != String(repeating: "x", count: 200) {
                problems.append("ImageDescription has \(after.imageDescription?.count ?? 0) chars, expected 200 'x'")
            }
            let coords: [(String, Double?, Double)] = [
                ("latitude", after.latitude, 48.8584), ("longitude", after.longitude, 2.2945), ("altitude", after.altitude, 35),
            ]
            for (name, actual, expected) in coords where actual.map({ abs($0 - expected) > 1e-6 }) ?? true {
                problems.append("GPS \(name) = \(actual.map { "\($0)" } ?? "nil"), expected \(expected)")
            }
            problems += diff(before.gpsIFD, after.gpsIFD, ignoring: Self.gpsSetBySetter, label: "GPS", allowMissingBefore: true)
        default: // removeGPS
            if let gps = after.gpsIFD, !gps.entries.isEmpty { problems.append("GPS IFD still present (\(gps.entries.count) entries)") }
            if after.ifd0.entry(for: Tag.gpsIFDPointer) != nil { problems.append("IFD0 still has the GPS pointer") }
            if after.latitude != nil || after.longitude != nil { problems.append("coordinates still readable") }
        }
        return problems
    }

    /// Tags that differ between two IFDs, ignoring `ignoring`.
    private func diff(_ a: IFD?, _ b: IFD?, ignoring: Set<UInt16>, label: String, allowMissingBefore: Bool = false) -> [String] {
        if a == nil && b == nil { return [] }
        if a == nil && allowMissingBefore { return [] }
        guard let a, let b else { return ["\(label) IFD \(a == nil ? "appeared" : "disappeared")"] }
        var problems: [String] = []
        let tags = Set(a.entries.map(\.tagID)).union(b.entries.map(\.tagID)).subtracting(ignoring)
        for tag in tags.sorted() {
            let va = a.value(for: tag), vb = b.value(for: tag)
            if va != vb {
                let name = label == "GPS" ? Tag.gpsName(for: tag) : Tag.name(for: tag)
                problems.append("\(label) \(name) (0x\(String(tag, radix: 16, uppercase: true))) changed: \(short(va)) -> \(short(vb))")
            }
        }
        return problems
    }

    private func short(_ v: TagValue?) -> String {
        guard let v else { return "absent" }
        let d = v.description
        return d.count > 60 ? String(d.prefix(60)) + "..." : d
    }

    private func record(_ fixture: Fixture, op: String, status: String, message: String, output: String?, outputSize: Int?) {
        let size = (try? FileManager.default.attributesOfItem(atPath: fixture.url.path)[.size] as? Int) ?? 0
        var r: [String: Any] = [
            "id": fixture.id, "file": fixture.file, "format": fixture.format.rawValue, "op": op,
            "status": status, "message": message, "original_size": size,
        ]
        if let output { r["output"] = output }
        if let outputSize { r["output_size"] = outputSize }
        results.append(r)
    }
}
