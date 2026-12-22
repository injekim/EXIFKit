import XCTest
@testable import EXIFKit

final class EXIFKitTests: XCTestCase {

    // MARK: - ByteReader / ByteWriter round-trip

    func testByteReaderWriterRoundTrip() throws {
        var writer = ByteWriter(byteOrder: .littleEndian)
        writer.writeUInt16(0x1234)
        writer.writeUInt32(0xDEADBEEF)
        writer.writeURational(URational(numerator: 22, denominator: 7))

        var reader = ByteReader(data: writer.data, byteOrder: .littleEndian)
        XCTAssertEqual(try reader.readUInt16(), 0x1234)
        XCTAssertEqual(try reader.readUInt32(), 0xDEADBEEF)
        let rational = try reader.readURational()
        XCTAssertEqual(rational.numerator, 22)
        XCTAssertEqual(rational.denominator, 7)
    }

    func testByteOrderMatters() throws {
        var writer = ByteWriter(byteOrder: .bigEndian)
        writer.writeUInt16(0x0102)

        var reader = ByteReader(data: writer.data, byteOrder: .bigEndian)
        XCTAssertEqual(try reader.readUInt16(), 0x0102)

        var readerLE = ByteReader(data: writer.data, byteOrder: .littleEndian)
        XCTAssertEqual(try readerLE.readUInt16(), 0x0201)
    }

    func testBoundsChecking() {
        let data = Data([0x01, 0x02])
        var reader = ByteReader(data: data, byteOrder: .bigEndian)
        XCTAssertNoThrow(try reader.readUInt16())
        XCTAssertThrowsError(try reader.readByte()) // should fail - at end
    }

    func testSeekValidation() {
        var reader = ByteReader(data: Data([0x01]), byteOrder: .bigEndian)
        XCTAssertThrowsError(try reader.seek(to: -1))
        XCTAssertThrowsError(try reader.seek(to: 100))
        XCTAssertNoThrow(try reader.seek(to: 0))
        XCTAssertNoThrow(try reader.seek(to: 1)) // seek to end is valid
    }

    // MARK: - IFD

    func testIFDSetAndGet() {
        var ifd = IFD()
        ifd.set(tagID: Tag.make, value: .ascii("Apple"))
        ifd.set(tagID: Tag.model, value: .ascii("iPhone 15 Pro"))

        XCTAssertEqual(ifd.value(for: Tag.make)?.stringValue, "Apple")
        XCTAssertEqual(ifd.value(for: Tag.model)?.stringValue, "iPhone 15 Pro")
    }

    func testIFDSortedInsertion() {
        var ifd = IFD()
        ifd.set(tagID: 0x0200, value: .short(1))
        ifd.set(tagID: 0x0100, value: .short(2))
        ifd.set(tagID: 0x0150, value: .short(3))
        XCTAssertEqual(ifd.entries.map(\.tagID), [0x0100, 0x0150, 0x0200])
    }

    func testIFDRemove() {
        var ifd = IFD()
        ifd.set(tagID: Tag.make, value: .ascii("Apple"))
        XCTAssertNotNil(ifd.value(for: Tag.make))
        ifd.remove(tagID: Tag.make)
        XCTAssertNil(ifd.value(for: Tag.make))
    }

    func testIFDReplace() {
        var ifd = IFD()
        ifd.set(tagID: Tag.make, value: .ascii("Apple"))
        ifd.set(tagID: Tag.make, value: .ascii("Canon"))
        XCTAssertEqual(ifd.entries.count, 1)
        XCTAssertEqual(ifd.value(for: Tag.make)?.stringValue, "Canon")
    }

    // MARK: - TagValue

    func testTagValueSizes() {
        XCTAssertEqual(TagValue.byte(0).totalSize, 1)
        XCTAssertEqual(TagValue.short(0).totalSize, 2)
        XCTAssertEqual(TagValue.long(0).totalSize, 4)
        XCTAssertEqual(TagValue.rational(URational(numerator: 1, denominator: 1)).totalSize, 8)
        XCTAssertEqual(TagValue.ascii("Hello").totalSize, 6) // 5 chars + null
        XCTAssertEqual(TagValue.signedByte(0).totalSize, 1)
        XCTAssertEqual(TagValue.signedShort(0).totalSize, 2)
        XCTAssertEqual(TagValue.float(0).totalSize, 4)
        XCTAssertEqual(TagValue.double(0).totalSize, 8)
    }

    func testTagValueAccessors() {
        XCTAssertEqual(TagValue.byte(42).intValue, 42)
        XCTAssertEqual(TagValue.signedShort(-100).intValue, -100)
        XCTAssertEqual(TagValue.signedLong(-999).intValue, -999)
        XCTAssertEqual(TagValue.float(3.14).doubleValue!, 3.14, accuracy: 0.01)
        XCTAssertEqual(TagValue.double(2.718).doubleValue!, 2.718, accuracy: 0.001)
        XCTAssertEqual(TagValue.ascii("test").stringValue, "test")
        XCTAssertNil(TagValue.long(0).stringValue)

        let data = Data([0x01, 0x02, 0x03])
        XCTAssertEqual(TagValue.undefined(data).rawData, data)
    }

    func testTagValueDataTypes() {
        XCTAssertEqual(TagValue.signedByte(0).dataType, .sbyte)
        XCTAssertEqual(TagValue.signedShort(0).dataType, .sshort)
        XCTAssertEqual(TagValue.float(0).dataType, .float)
        XCTAssertEqual(TagValue.double(0).dataType, .double)
    }

    // MARK: - All data type round-trips through IFD

    func testAllDataTypeSerializationRoundTrip() throws {
        var ifd = IFD()
        ifd.set(tagID: 0x0001, value: .byte(42))
        ifd.set(tagID: 0x0002, value: .ascii("Hello"))
        ifd.set(tagID: 0x0003, value: .short(1000))
        ifd.set(tagID: 0x0004, value: .long(100000))
        ifd.set(tagID: 0x0005, value: .rational(URational(numerator: 22, denominator: 7)))
        ifd.set(tagID: 0x0006, value: .signedByte(-42))
        ifd.set(tagID: 0x0007, value: .undefined(Data([0xDE, 0xAD])))
        ifd.set(tagID: 0x0008, value: .signedShort(-500))
        ifd.set(tagID: 0x0009, value: .signedLong(-100000))
        ifd.set(tagID: 0x000A, value: .srational(SRational(numerator: -22, denominator: 7)))

        let byteOrder = ByteOrder.littleEndian
        let written = IFDWriter.writeIFD(ifd, baseOffset: 0, byteOrder: byteOrder)
        let parsed = try IFDReader.readIFD(from: written, at: 0, byteOrder: byteOrder)

        XCTAssertEqual(parsed.entries.count, 10)
        XCTAssertEqual(parsed.value(for: 0x0001)?.intValue, 42)
        XCTAssertEqual(parsed.value(for: 0x0002)?.stringValue, "Hello")
        XCTAssertEqual(parsed.value(for: 0x0003)?.intValue, 1000)
        XCTAssertEqual(parsed.value(for: 0x0004)?.intValue, 100000)
        XCTAssertEqual(parsed.value(for: 0x0005)!.doubleValue!, 22.0/7.0, accuracy: 0.0001)
        XCTAssertEqual(parsed.value(for: 0x0006)?.intValue, -42)
        XCTAssertEqual(parsed.value(for: 0x0008)?.intValue, -500)
        XCTAssertEqual(parsed.value(for: 0x0009)?.intValue, -100000)
        XCTAssertEqual(parsed.value(for: 0x000A)!.doubleValue!, -22.0/7.0, accuracy: 0.0001)
    }

    // MARK: - GPS helpers

    func testGPSCoordinateRoundTrip() throws {
        var structure = TIFFStructure(byteOrder: .bigEndian)
        try structure.setGPSCoordinates(latitude: 51.5074, longitude: -0.1278, altitude: 11.0)

        XCTAssertNotNil(structure.latitude)
        XCTAssertNotNil(structure.longitude)
        XCTAssertEqual(structure.latitude!, 51.5074, accuracy: 0.0001)
        XCTAssertEqual(structure.longitude!, -0.1278, accuracy: 0.0001)
        XCTAssertEqual(structure.altitude!, 11.0, accuracy: 0.01)
    }

    func testGPSNegativeAltitude() throws {
        var structure = TIFFStructure(byteOrder: .bigEndian)
        try structure.setGPSCoordinates(latitude: 31.5, longitude: 35.5, altitude: -400.0)
        XCTAssertEqual(structure.altitude!, -400.0, accuracy: 0.1)
    }

    func testGPSSouthernHemisphere() throws {
        var structure = TIFFStructure(byteOrder: .littleEndian)
        try structure.setGPSCoordinates(latitude: -33.8688, longitude: 151.2093)
        XCTAssertEqual(structure.latitude!, -33.8688, accuracy: 0.001)
        XCTAssertEqual(structure.longitude!, 151.2093, accuracy: 0.001)
    }

    // MARK: - Format Detection

    func testFormatDetection() {
        let jpeg = Data([0xFF, 0xD8, 0xFF, 0xE0, 0x00, 0x10, 0x4A, 0x46, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00])
        XCTAssertEqual(ImageFormat.detect(from: jpeg), .jpeg)

        let png = Data([0x89, 0x50, 0x4E, 0x47, 0x0D, 0x0A, 0x1A, 0x0A, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00])
        XCTAssertEqual(ImageFormat.detect(from: png), .png)

        let tiffLE = Data([0x49, 0x49, 0x2A, 0x00, 0x08, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00])
        XCTAssertEqual(ImageFormat.detect(from: tiffLE), .tiff)

        let tiffBE = Data([0x4D, 0x4D, 0x00, 0x2A, 0x00, 0x00, 0x00, 0x08, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00])
        XCTAssertEqual(ImageFormat.detect(from: tiffBE), .tiff)

        // CR2: TIFF + "CR" at bytes 8-9
        let cr2 = Data([0x49, 0x49, 0x2A, 0x00, 0x10, 0x00, 0x00, 0x00, 0x43, 0x52, 0x02, 0x00, 0x00, 0x00, 0x00, 0x00])
        XCTAssertEqual(ImageFormat.detect(from: cr2), .cr2)

        // ORF: magic 0x4F52
        let orf = Data([0x49, 0x49, 0x52, 0x4F, 0x08, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00])
        XCTAssertEqual(ImageFormat.detect(from: orf), .orf)

        // RW2: magic 0x0055
        let rw2 = Data([0x49, 0x49, 0x55, 0x00, 0x08, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00])
        XCTAssertEqual(ImageFormat.detect(from: rw2), .rw2)

        let unknown = Data([0x00, 0x01, 0x02, 0x03, 0x04, 0x05, 0x06, 0x07, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00])
        XCTAssertNil(ImageFormat.detect(from: unknown))
    }

    func testExtensionDetection() {
        XCTAssertEqual(ImageFormat.detect(fromExtension: "jpg"), .jpeg)
        XCTAssertEqual(ImageFormat.detect(fromExtension: "JPEG"), .jpeg)
        XCTAssertEqual(ImageFormat.detect(fromExtension: "png"), .png)
        XCTAssertEqual(ImageFormat.detect(fromExtension: "tif"), .tiff)
        XCTAssertEqual(ImageFormat.detect(fromExtension: "dng"), .dng)
        XCTAssertEqual(ImageFormat.detect(fromExtension: "cr2"), .cr2)
        XCTAssertEqual(ImageFormat.detect(fromExtension: "cr3"), .cr3)
        XCTAssertEqual(ImageFormat.detect(fromExtension: "nef"), .nef)
        XCTAssertEqual(ImageFormat.detect(fromExtension: "arw"), .arw)
        XCTAssertEqual(ImageFormat.detect(fromExtension: "raf"), .raf)
        XCTAssertEqual(ImageFormat.detect(fromExtension: "orf"), .orf)
        XCTAssertEqual(ImageFormat.detect(fromExtension: "rw2"), .rw2)
        XCTAssertEqual(ImageFormat.detect(fromExtension: "pef"), .pef)
        XCTAssertEqual(ImageFormat.detect(fromExtension: "heic"), .heif)
        XCTAssertEqual(ImageFormat.detect(fromExtension: "avif"), .heif)
        XCTAssertNil(ImageFormat.detect(fromExtension: "bmp"))
    }

    func testImageFormatProperties() {
        XCTAssertTrue(ImageFormat.cr2.isTIFFBased)
        XCTAssertTrue(ImageFormat.nef.isTIFFBased)
        XCTAssertTrue(ImageFormat.orf.isTIFFBased)
        XCTAssertFalse(ImageFormat.jpeg.isTIFFBased)
        XCTAssertFalse(ImageFormat.cr3.isTIFFBased)

        XCTAssertTrue(ImageFormat.cr3.isISOBMFF)
        XCTAssertTrue(ImageFormat.heif.isISOBMFF)
        XCTAssertFalse(ImageFormat.jpeg.isISOBMFF)
    }

    // MARK: - IFD Writer round-trip

    func testIFDWriteReadRoundTrip() throws {
        var ifd = IFD()
        ifd.set(tagID: Tag.make, value: .ascii("TestCamera"))
        ifd.set(tagID: Tag.model, value: .ascii("Model X"))
        ifd.set(tagID: Tag.orientation, value: .short(1))
        ifd.set(tagID: Tag.xResolution, value: .rational(URational(numerator: 72, denominator: 1)))

        let byteOrder = ByteOrder.littleEndian
        let written = IFDWriter.writeIFD(ifd, baseOffset: 0, byteOrder: byteOrder)
        let parsed = try IFDReader.readIFD(from: written, at: 0, byteOrder: byteOrder)

        XCTAssertEqual(parsed.entries.count, 4)
        XCTAssertEqual(parsed.value(for: Tag.make)?.stringValue, "TestCamera")
        XCTAssertEqual(parsed.value(for: Tag.model)?.stringValue, "Model X")
        XCTAssertEqual(parsed.value(for: Tag.orientation)?.uint32Value, 1)
        XCTAssertEqual(parsed.value(for: Tag.xResolution)?.doubleValue, 72.0)
    }

    // MARK: - TIFF Structure round-trip

    func testTIFFSerializeParseRoundTrip() throws {
        var structure = TIFFStructure(byteOrder: .bigEndian)
        structure.ifd0.set(tagID: Tag.make, value: .ascii("Apple"))
        structure.ifd0.set(tagID: Tag.model, value: .ascii("iPhone 15 Pro"))
        structure.ifd0.set(tagID: Tag.orientation, value: .short(1))

        structure.exifIFD = IFD()
        structure.exifIFD!.set(tagID: Tag.isoSpeedRatings, value: .short(100))
        structure.exifIFD!.set(tagID: Tag.fNumber, value: .rational(URational(numerator: 18, denominator: 10)))
        structure.exifIFD!.set(tagID: Tag.lensModel, value: .ascii("iPhone 15 Pro back triple camera 6.765mm f/1.78"))

        try structure.setGPSCoordinates(latitude: 37.7749, longitude: -122.4194)

        let tiffData = TIFFSerializer.serialize(structure)
        let parsed = try TIFFParser.parse(tiffData)

        XCTAssertEqual(parsed.make, "Apple")
        XCTAssertEqual(parsed.model, "iPhone 15 Pro")
        XCTAssertEqual(parsed.orientation, 1)
        XCTAssertEqual(parsed.iso, 100)
        XCTAssertNotNil(parsed.fNumber)
        XCTAssertEqual(parsed.fNumber!, 1.8, accuracy: 0.01)
        XCTAssertEqual(parsed.lensModel, "iPhone 15 Pro back triple camera 6.765mm f/1.78")
        XCTAssertEqual(parsed.latitude!, 37.7749, accuracy: 0.001)
        XCTAssertEqual(parsed.longitude!, -122.4194, accuracy: 0.001)
    }

    // MARK: - Convenience accessors

    func testConvenienceAccessors() throws {
        var structure = TIFFStructure(byteOrder: .littleEndian)
        structure.ifd0.set(tagID: Tag.make, value: .ascii("NIKON CORPORATION"))
        structure.ifd0.set(tagID: Tag.model, value: .ascii("NIKON Z 8"))
        structure.ifd0.set(tagID: Tag.imageDescription, value: .ascii("Test Photo"))
        structure.ifd0.set(tagID: Tag.artist, value: .ascii("Photographer"))
        structure.ifd0.set(tagID: Tag.copyright, value: .ascii("2024"))
        structure.ifd0.set(tagID: Tag.software, value: .ascii("EXIFKit"))

        structure.exifIFD = IFD()
        structure.exifIFD!.set(tagID: Tag.dateTimeOriginal, value: .ascii("2024:01:15 14:30:00"))
        structure.exifIFD!.set(tagID: Tag.dateTimeDigitized, value: .ascii("2024:01:15 14:30:00"))
        structure.exifIFD!.set(tagID: Tag.offsetTimeOriginal, value: .ascii("+09:00"))
        structure.exifIFD!.set(tagID: Tag.focalLength35mm, value: .short(50))
        structure.exifIFD!.set(tagID: Tag.exposureBias, value: .srational(SRational(numerator: -1, denominator: 3)))
        structure.exifIFD!.set(tagID: Tag.lensMake, value: .ascii("NIKKOR"))
        structure.exifIFD!.set(tagID: Tag.flash, value: .short(0x0001)) // fired
        structure.exifIFD!.set(tagID: Tag.colorSpace, value: .short(1)) // sRGB
        structure.exifIFD!.set(tagID: Tag.pixelXDimension, value: .long(8256))
        structure.exifIFD!.set(tagID: Tag.pixelYDimension, value: .long(5504))

        XCTAssertEqual(structure.imageDescription, "Test Photo")
        XCTAssertEqual(structure.artist, "Photographer")
        XCTAssertEqual(structure.copyright, "2024")
        XCTAssertEqual(structure.dateTimeDigitized, "2024:01:15 14:30:00")
        XCTAssertEqual(structure.offsetTimeOriginal, "+09:00")
        XCTAssertEqual(structure.focalLength35mm, 50)
        XCTAssertEqual(structure.exposureBias!, -1.0/3.0, accuracy: 0.001)
        XCTAssertEqual(structure.lensMake, "NIKKOR")
        XCTAssertEqual(structure.flashFired, true)
        XCTAssertEqual(structure.colorSpace, 1)
        XCTAssertEqual(structure.pixelWidth, 8256)
        XCTAssertEqual(structure.pixelHeight, 5504)
    }

    // MARK: - Error descriptions

    func testErrorDescriptions() {
        let err1 = EXIFError.invalidJPEG("no SOI")
        XCTAssertTrue(err1.description.contains("JPEG"))
        XCTAssertNotNil(err1.errorDescription)

        let err2 = EXIFError.invalidHEIF("no meta")
        XCTAssertTrue(err2.description.contains("HEIF"))

        let err3 = EXIFError.writeFailed("size mismatch")
        XCTAssertTrue(err3.description.contains("Write"))
    }

    // MARK: - Rational number edge cases

    func testRationalZeroDenominator() {
        let r = URational(numerator: 1, denominator: 0)
        XCTAssertEqual(r.doubleValue, 0) // Not NaN or crash

        let sr = SRational(numerator: -1, denominator: 0)
        XCTAssertEqual(sr.doubleValue, 0)
    }

    func testRationalFromDouble() {
        let r = URational(3.14159)
        XCTAssertEqual(r.doubleValue, 3.14159, accuracy: 0.001)

        let sr = SRational(-2.5)
        XCTAssertEqual(sr.doubleValue, -2.5, accuracy: 0.001)
    }

    // MARK: - CRC32 (PNG)

    func testPNGRoundTrip() throws {
        // Build a minimal valid PNG
        let signature = Data([0x89, 0x50, 0x4E, 0x47, 0x0D, 0x0A, 0x1A, 0x0A])
        var png = signature

        // IHDR chunk (13 bytes of data)
        let ihdrData = Data([
            0x00, 0x00, 0x00, 0x01, // width = 1
            0x00, 0x00, 0x00, 0x01, // height = 1
            0x08,                   // bit depth = 8
            0x02,                   // color type = RGB
            0x00, 0x00, 0x00        // compression, filter, interlace
        ])
        png.append(buildPNGChunk(type: "IHDR", data: ihdrData))

        // Minimal IDAT
        let idatData = Data([0x08, 0xD7, 0x63, 0xF8, 0xCF, 0xC0, 0x00, 0x00, 0x00, 0x03, 0x00, 0x01])
        png.append(buildPNGChunk(type: "IDAT", data: idatData))

        // IEND
        png.append(buildPNGChunk(type: "IEND", data: Data()))

        // Create EXIF structure and write it into the PNG
        var structure = TIFFStructure(byteOrder: .bigEndian)
        structure.ifd0.set(tagID: Tag.make, value: .ascii("TestCam"))
        let withExif = try PNGContainer.writeEXIF(
            TIFFStructure(byteOrder: .bigEndian, ifd0: structure.ifd0),
            to: png
        )

        // Read it back
        let parsed = try PNGContainer.readEXIF(from: withExif)
        XCTAssertEqual(parsed.make, "TestCam")

        // Strip and verify
        let stripped = try PNGContainer.stripEXIF(from: withExif)
        XCTAssertThrowsError(try PNGContainer.readEXIF(from: stripped))
    }

    private func buildPNGChunk(type: String, data: Data) -> Data {
        var chunk = Data()
        var length = UInt32(data.count).bigEndian
        chunk.append(Data(bytes: &length, count: 4))
        let typeBytes = Array(type.utf8)
        chunk.append(contentsOf: typeBytes)
        chunk.append(data)
        // CRC32
        var crcInput = Data(typeBytes)
        crcInput.append(data)
        var crc = crc32(crcInput).bigEndian
        chunk.append(Data(bytes: &crc, count: 4))
        return chunk
    }

    private func crc32(_ data: Data) -> UInt32 {
        let table: [UInt32] = (0..<256).map { n -> UInt32 in
            var c = UInt32(n)
            for _ in 0..<8 {
                c = (c & 1 != 0) ? (0xEDB88320 ^ (c >> 1)) : (c >> 1)
            }
            return c
        }
        var crc: UInt32 = 0xFFFFFFFF
        for byte in data {
            crc = table[Int((crc ^ UInt32(byte)) & 0xFF)] ^ (crc >> 8)
        }
        return crc ^ 0xFFFFFFFF
    }

    // MARK: - Dump

    func testDumpOutput() throws {
        var structure = TIFFStructure(byteOrder: .littleEndian)
        structure.ifd0.set(tagID: Tag.make, value: .ascii("Apple"))
        structure.ifd0.set(tagID: Tag.model, value: .ascii("iPhone"))
        structure.exifIFD = IFD()
        structure.exifIFD!.set(tagID: Tag.isoSpeedRatings, value: .short(800))
        try structure.setGPSCoordinates(latitude: 37.0, longitude: -122.0)

        let dump = EXIFKit.dump(structure)
        XCTAssertTrue(dump.contains("Apple"))
        XCTAssertTrue(dump.contains("iPhone"))
        XCTAssertTrue(dump.contains("800"))
        XCTAssertTrue(dump.contains("37.0"))
        XCTAssertTrue(dump.contains("Byte Order"))
    }

    // MARK: - JPEG Full Round-Trip

    private func buildMinimalJPEG() -> Data {
        var jpeg = Data()
        jpeg.append(contentsOf: [0xFF, 0xD8]) // SOI
        jpeg.append(contentsOf: [0xFF, 0xE0]) // APP0
        let jfifPayload = Data([0x4A, 0x46, 0x49, 0x46, 0x00, 0x01, 0x01, 0x00, 0x00, 0x01, 0x00, 0x01, 0x00, 0x00])
        let jfifLen = UInt16(jfifPayload.count + 2)
        jpeg.append(UInt8(jfifLen >> 8))
        jpeg.append(UInt8(jfifLen & 0xFF))
        jpeg.append(jfifPayload)
        jpeg.append(contentsOf: [0xFF, 0xDA, 0x00, 0x08, 0x01, 0x00, 0x00, 0x3F, 0x00, 0x7B])
        jpeg.append(contentsOf: [0x00, 0x01, 0x02, 0x03])
        jpeg.append(contentsOf: [0xFF, 0xD9]) // EOI
        return jpeg
    }

    func testJPEGWriteReadRoundTrip() throws {
        let jpeg = buildMinimalJPEG()
        XCTAssertEqual(ImageFormat.detect(from: jpeg), .jpeg)

        var structure = TIFFStructure(byteOrder: .littleEndian)
        structure.ifd0.set(tagID: Tag.make, value: .ascii("TestCamera"))
        structure.ifd0.set(tagID: Tag.model, value: .ascii("Model X"))
        structure.ifd0.set(tagID: Tag.orientation, value: .short(1))

        structure.exifIFD = IFD()
        structure.exifIFD!.set(tagID: Tag.isoSpeedRatings, value: .short(400))
        structure.exifIFD!.set(tagID: Tag.fNumber, value: .rational(URational(numerator: 28, denominator: 10)))
        structure.exifIFD!.set(tagID: Tag.dateTimeOriginal, value: .ascii("2024:06:15 10:30:00"))

        let withExif = try EXIFKit.write(structure, to: jpeg)
        let parsed = try EXIFKit.read(from: withExif)

        XCTAssertEqual(parsed.make, "TestCamera")
        XCTAssertEqual(parsed.model, "Model X")
        XCTAssertEqual(parsed.orientation, 1)
        XCTAssertEqual(parsed.iso, 400)
        XCTAssertEqual(parsed.fNumber!, 2.8, accuracy: 0.01)
        XCTAssertEqual(parsed.dateTimeOriginal, "2024:06:15 10:30:00")
    }

    func testJPEGWriteWithGPSThenModify() throws {
        let jpeg = buildMinimalJPEG()

        var structure = TIFFStructure(byteOrder: .littleEndian)
        structure.ifd0.set(tagID: Tag.make, value: .ascii("Camera"))
        try structure.setGPSCoordinates(latitude: 51.5074, longitude: -0.1278, altitude: 30.0)

        let withGPS = try EXIFKit.write(structure, to: jpeg)
        let parsed = try EXIFKit.read(from: withGPS)
        XCTAssertEqual(parsed.latitude!, 51.5074, accuracy: 0.001)
        XCTAssertEqual(parsed.longitude!, -0.1278, accuracy: 0.001)
        XCTAssertEqual(parsed.altitude!, 30.0, accuracy: 0.1)

        // Modify GPS
        var modified = parsed
        try modified.setGPSCoordinates(latitude: 48.8566, longitude: 2.3522)
        modified.ifd0.set(tagID: Tag.software, value: .ascii("EXIFKit"))

        let rewritten = try EXIFKit.write(modified, to: withGPS)
        let reparsed = try EXIFKit.read(from: rewritten)
        XCTAssertEqual(reparsed.software, "EXIFKit")
        XCTAssertEqual(reparsed.latitude!, 48.8566, accuracy: 0.001)
        XCTAssertEqual(reparsed.longitude!, 2.3522, accuracy: 0.001)
    }

    func testJPEGStripEXIF() throws {
        let jpeg = buildMinimalJPEG()

        var structure = TIFFStructure(byteOrder: .littleEndian)
        structure.ifd0.set(tagID: Tag.make, value: .ascii("Camera"))
        let withExif = try EXIFKit.write(structure, to: jpeg)

        // Verify EXIF exists
        let _ = try EXIFKit.read(from: withExif)

        // Strip
        let stripped = try EXIFKit.strip(from: withExif)
        XCTAssertThrowsError(try EXIFKit.read(from: stripped))
    }

    // MARK: - TIFF Container Round-Trip

    func testTIFFContainerAddGPS() throws {
        // Build a minimal TIFF
        var structure = TIFFStructure(byteOrder: .littleEndian)
        structure.ifd0.set(tagID: Tag.make, value: .ascii("Nikon"))
        structure.ifd0.set(tagID: Tag.model, value: .ascii("Z 8"))
        structure.exifIFD = IFD()
        structure.exifIFD!.set(tagID: Tag.isoSpeedRatings, value: .short(200))
        let tiff = TIFFSerializer.serialize(structure)

        let parsed = try EXIFKit.read(from: tiff, format: .tiff)
        XCTAssertEqual(parsed.make, "Nikon")
        XCTAssertNil(parsed.gpsIFD)

        // Add GPS
        var modified = parsed
        try modified.setGPSCoordinates(latitude: 35.6762, longitude: 139.6503)
        let written = try EXIFKit.write(modified, to: tiff)
        let reparsed = try EXIFKit.read(from: written, format: .tiff)

        XCTAssertEqual(reparsed.make, "Nikon")
        XCTAssertEqual(reparsed.model, "Z 8")
        XCTAssertEqual(reparsed.iso, 200)
        XCTAssertEqual(reparsed.latitude!, 35.6762, accuracy: 0.001)
        XCTAssertEqual(reparsed.longitude!, 139.6503, accuracy: 0.001)
    }

    // MARK: - Big Endian Round-Trip

    func testBigEndianTIFFRoundTrip() throws {
        var structure = TIFFStructure(byteOrder: .bigEndian)
        structure.ifd0.set(tagID: Tag.make, value: .ascii("Canon"))
        structure.exifIFD = IFD()
        structure.exifIFD!.set(tagID: Tag.lensSpecification, value: .rationals([
            URational(numerator: 24, denominator: 1),
            URational(numerator: 105, denominator: 1),
            URational(numerator: 40, denominator: 10),
            URational(numerator: 40, denominator: 10)
        ]))
        structure.exifIFD!.set(tagID: Tag.exifVersion, value: .undefined(Data([0x30, 0x32, 0x33, 0x32])))

        let tiffData = TIFFSerializer.serialize(structure)
        let parsed = try TIFFParser.parse(tiffData)

        XCTAssertEqual(parsed.make, "Canon")
        if case .rationals(let rats) = parsed.exifIFD?.value(for: Tag.lensSpecification) {
            XCTAssertEqual(rats.count, 4)
            XCTAssertEqual(rats[0].doubleValue, 24.0)
            XCTAssertEqual(rats[1].doubleValue, 105.0)
        } else {
            XCTFail("Expected rationals for lens spec")
        }
        if case .undefined(let data) = parsed.exifIFD?.value(for: Tag.exifVersion) {
            XCTAssertEqual(String(data: data, encoding: .ascii), "0232")
        } else {
            XCTFail("Expected undefined for exif version")
        }
    }

    // MARK: - All IFD Array Types Round-Trip

    func testArrayDataTypesRoundTrip() throws {
        var ifd = IFD()
        ifd.set(tagID: 0xF001, value: .float(3.14))
        ifd.set(tagID: 0xF002, value: .double(2.71828))
        ifd.set(tagID: 0xF003, value: .floats([1.0, 2.0, 3.0]))
        ifd.set(tagID: 0xF004, value: .doubles([4.0, 5.0]))
        ifd.set(tagID: 0xF005, value: .shorts([100, 200, 300]))
        ifd.set(tagID: 0xF006, value: .longs([1000, 2000]))
        ifd.set(tagID: 0xF007, value: .signedShorts([-1, -2, -3]))
        ifd.set(tagID: 0xF008, value: .signedLongs([-100, -200]))
        ifd.set(tagID: 0xF009, value: .srationals([
            SRational(numerator: -1, denominator: 3),
            SRational(numerator: 2, denominator: 3)
        ]))
        ifd.set(tagID: 0xF00A, value: .bytes([0x01, 0x02, 0x03, 0x04, 0x05]))
        ifd.set(tagID: 0xF00B, value: .signedBytes([-1, -2, 3, 4]))

        let written = IFDWriter.writeIFD(ifd, baseOffset: 0, byteOrder: .littleEndian)
        let parsed = try IFDReader.readIFD(from: written, at: 0, byteOrder: .littleEndian)

        if case .float(let f) = parsed.value(for: 0xF001) {
            XCTAssertEqual(f, 3.14, accuracy: 0.001)
        } else { XCTFail("float") }

        if case .double(let d) = parsed.value(for: 0xF002) {
            XCTAssertEqual(d, 2.71828, accuracy: 0.0001)
        } else { XCTFail("double") }

        if case .floats(let fs) = parsed.value(for: 0xF003) {
            XCTAssertEqual(fs, [1.0, 2.0, 3.0])
        } else { XCTFail("floats") }

        if case .doubles(let ds) = parsed.value(for: 0xF004) {
            XCTAssertEqual(ds, [4.0, 5.0])
        } else { XCTFail("doubles") }

        if case .shorts(let ss) = parsed.value(for: 0xF005) {
            XCTAssertEqual(ss, [100, 200, 300])
        } else { XCTFail("shorts") }

        if case .longs(let ls) = parsed.value(for: 0xF006) {
            XCTAssertEqual(ls, [1000, 2000])
        } else { XCTFail("longs") }

        if case .signedShorts(let ss) = parsed.value(for: 0xF007) {
            XCTAssertEqual(ss, [-1, -2, -3])
        } else { XCTFail("signedShorts") }

        if case .signedLongs(let sl) = parsed.value(for: 0xF008) {
            XCTAssertEqual(sl, [-100, -200])
        } else { XCTFail("signedLongs") }

        if case .srationals(let srs) = parsed.value(for: 0xF009) {
            XCTAssertEqual(srs.count, 2)
            XCTAssertEqual(srs[0].numerator, -1)
            XCTAssertEqual(srs[0].denominator, 3)
        } else { XCTFail("srationals") }

        if case .bytes(let bs) = parsed.value(for: 0xF00A) {
            XCTAssertEqual(bs, [0x01, 0x02, 0x03, 0x04, 0x05])
        } else { XCTFail("bytes") }

        if case .signedBytes(let sbs) = parsed.value(for: 0xF00B) {
            XCTAssertEqual(sbs, [-1, -2, 3, 4])
        } else { XCTFail("signedBytes") }
    }

    // MARK: - PNG Write + Modify Round-Trip

    func testPNGWriteModifyRoundTrip() throws {
        // Build minimal PNG
        let signature = Data([0x89, 0x50, 0x4E, 0x47, 0x0D, 0x0A, 0x1A, 0x0A])
        var png = signature
        let ihdrData = Data([
            0x00, 0x00, 0x00, 0x01, 0x00, 0x00, 0x00, 0x01,
            0x08, 0x02, 0x00, 0x00, 0x00
        ])
        png.append(buildPNGChunk(type: "IHDR", data: ihdrData))
        let idatData = Data([0x08, 0xD7, 0x63, 0xF8, 0xCF, 0xC0, 0x00, 0x00, 0x00, 0x03, 0x00, 0x01])
        png.append(buildPNGChunk(type: "IDAT", data: idatData))
        png.append(buildPNGChunk(type: "IEND", data: Data()))

        // Write initial EXIF
        var s = TIFFStructure(byteOrder: .bigEndian)
        s.ifd0.set(tagID: Tag.make, value: .ascii("TestCam"))
        s.exifIFD = IFD()
        s.exifIFD!.set(tagID: Tag.isoSpeedRatings, value: .short(100))
        try s.setGPSCoordinates(latitude: 37.0, longitude: -122.0)

        let withExif = try PNGContainer.writeEXIF(s, to: png)
        let parsed = try PNGContainer.readEXIF(from: withExif)
        XCTAssertEqual(parsed.make, "TestCam")
        XCTAssertEqual(parsed.iso, 100)
        XCTAssertEqual(parsed.latitude!, 37.0, accuracy: 0.01)

        // Modify
        var modified = parsed
        try modified.setGPSCoordinates(latitude: 48.0, longitude: 2.0)
        let rewritten = try PNGContainer.writeEXIF(modified, to: withExif)
        let reparsed = try PNGContainer.readEXIF(from: rewritten)
        XCTAssertEqual(reparsed.make, "TestCam")
        XCTAssertEqual(reparsed.latitude!, 48.0, accuracy: 0.01)
        XCTAssertEqual(reparsed.longitude!, 2.0, accuracy: 0.01)
    }

    // MARK: - EXIFKit Auto-Detection Integration

    func testAutoDetectJPEG() throws {
        let jpeg = buildMinimalJPEG()
        var s = TIFFStructure(byteOrder: .littleEndian)
        s.ifd0.set(tagID: Tag.make, value: .ascii("Auto"))
        let withExif = try EXIFKit.write(s, to: jpeg)
        let parsed = try EXIFKit.read(from: withExif)
        XCTAssertEqual(parsed.make, "Auto")
    }

    func testAutoDetectPNG() throws {
        let signature = Data([0x89, 0x50, 0x4E, 0x47, 0x0D, 0x0A, 0x1A, 0x0A])
        var png = signature
        let ihdr = Data([0x00, 0x00, 0x00, 0x01, 0x00, 0x00, 0x00, 0x01, 0x08, 0x02, 0x00, 0x00, 0x00])
        png.append(buildPNGChunk(type: "IHDR", data: ihdr))
        let idat = Data([0x08, 0xD7, 0x63, 0xF8, 0xCF, 0xC0, 0x00, 0x00, 0x00, 0x03, 0x00, 0x01])
        png.append(buildPNGChunk(type: "IDAT", data: idat))
        png.append(buildPNGChunk(type: "IEND", data: Data()))

        var s = TIFFStructure(byteOrder: .bigEndian)
        s.ifd0.set(tagID: Tag.make, value: .ascii("PNGCam"))
        let withExif = try EXIFKit.write(s, to: png)
        let parsed = try EXIFKit.read(from: withExif)
        XCTAssertEqual(parsed.make, "PNGCam")
    }

    func testUnsupportedFormat() {
        let garbage = Data([0x00, 0x01, 0x02, 0x03, 0x04, 0x05])
        XCTAssertThrowsError(try EXIFKit.read(from: garbage))
    }

    // MARK: - Tag Name Lookup

    func testTagNameLookup() {
        XCTAssertEqual(Tag.name(for: Tag.make), "Make")
        XCTAssertEqual(Tag.name(for: Tag.model), "Model")
        XCTAssertTrue(Tag.name(for: 0xFFFF).contains("Unknown"))
        XCTAssertEqual(Tag.gpsName(for: Tag.gpsLatitude), "GPSLatitude")
        XCTAssertTrue(Tag.gpsName(for: 0xFFFF).contains("Unknown"))
    }

    // MARK: - IFD Writer Big Endian

    func testIFDWriteReadBigEndian() throws {
        var ifd = IFD()
        ifd.set(tagID: Tag.make, value: .ascii("BigEndianCam"))
        ifd.set(tagID: Tag.orientation, value: .short(6))
        ifd.set(tagID: Tag.xResolution, value: .rational(URational(numerator: 300, denominator: 1)))

        let written = IFDWriter.writeIFD(ifd, baseOffset: 0, byteOrder: .bigEndian)
        let parsed = try IFDReader.readIFD(from: written, at: 0, byteOrder: .bigEndian)

        XCTAssertEqual(parsed.value(for: Tag.make)?.stringValue, "BigEndianCam")
        XCTAssertEqual(parsed.value(for: Tag.orientation)?.uint32Value, 6)
        XCTAssertEqual(parsed.value(for: Tag.xResolution)?.doubleValue, 300.0)
    }

    // MARK: - MakerNote Passthrough

    func testMakerNotePreservedAsUndefined() throws {
        // Simulate a MakerNote blob surviving a TIFF round-trip
        var structure = TIFFStructure(byteOrder: .littleEndian)
        structure.ifd0.set(tagID: Tag.make, value: .ascii("Canon"))
        structure.exifIFD = IFD()
        let fakeNote = Data(repeating: 0xAB, count: 256)
        structure.exifIFD!.set(tagID: Tag.makerNote, value: .undefined(fakeNote))

        let tiffData = TIFFSerializer.serialize(structure)
        let parsed = try TIFFParser.parse(tiffData)

        if case .undefined(let data) = parsed.exifIFD?.value(for: Tag.makerNote) {
            XCTAssertEqual(data.count, 256)
            XCTAssertEqual(data[0], 0xAB)
        } else {
            XCTFail("MakerNote should be preserved as undefined")
        }
    }

    // MARK: - Regression: shared parsing

    func testReadBytesRejectsNegativeCount() {
        var reader = ByteReader(data: Data([0x01, 0x02]), byteOrder: .bigEndian)
        XCTAssertThrowsError(try reader.readBytes(-1))
    }

    func testNonASCIIStringsRoundTrip() throws {
        var structure = TIFFStructure(byteOrder: .littleEndian)
        structure.ifd0.set(tagID: Tag.artist, value: .ascii("José Müller"))
        structure.ifd0.set(tagID: Tag.copyright, value: .ascii("© 2024"))

        let parsed = try TIFFParser.parse(TIFFSerializer.serialize(structure))
        XCTAssertEqual(parsed.artist, "José Müller")
        XCTAssertEqual(parsed.copyright, "© 2024")
    }

    func testIFDTypedSubIFDPointerResolves() throws {
        var structure = TIFFStructure(byteOrder: .bigEndian)
        structure.exifIFD = IFD()
        structure.exifIFD!.set(tagID: Tag.isoSpeedRatings, value: .short(640))
        var tiff = TIFFSerializer.serialize(structure)

        // IFD0 (at 8) holds only the EXIF pointer; retype it from LONG (4) to IFD (13)
        XCTAssertEqual(tiff[12...13], Data([0x00, 0x04]))
        tiff[13] = 13
        XCTAssertEqual(try TIFFParser.parse(tiff).iso, 640)
    }

    // MARK: - Regression: JPEG

    /// Camera-style EXIF block: IFD0 → ExifIFD → InteropIFD, and IFD1 whose JPEG thumbnail sits after all IFDs.
    private func buildCameraTIFF(thumbnail: Data) -> Data {
        let byteOrder = ByteOrder.littleEndian
        func size(_ ifd: IFD) -> Int { IFDWriter.writeIFD(ifd, baseOffset: 0, byteOrder: byteOrder).count }

        var ifd0 = IFD()
        ifd0.set(tagID: Tag.make, value: .ascii("Canon"))
        ifd0.set(tagID: Tag.exifIFDPointer, value: .long(0))
        var ifd1 = IFD()
        ifd1.set(tagID: 0x0201, value: .long(0)) // JPEGInterchangeFormat
        ifd1.set(tagID: 0x0202, value: .long(UInt32(thumbnail.count)))
        var exif = IFD()
        exif.set(tagID: Tag.isoSpeedRatings, value: .short(100))
        exif.set(tagID: 0xA005, value: .long(0)) // InteropIFDPointer
        var interop = IFD()
        interop.set(tagID: 0x0001, value: .ascii("R98"))

        let ifd1Offset = 8 + size(ifd0)
        let exifOffset = ifd1Offset + size(ifd1)
        let interopOffset = exifOffset + size(exif)
        ifd0.set(tagID: Tag.exifIFDPointer, value: .long(UInt32(exifOffset)))
        ifd0.nextIFDOffset = UInt32(ifd1Offset)
        ifd1.set(tagID: 0x0201, value: .long(UInt32(interopOffset + size(interop))))
        exif.set(tagID: 0xA005, value: .long(UInt32(interopOffset)))

        var writer = ByteWriter(byteOrder: byteOrder)
        writer.writeBytes([0x49, 0x49])
        writer.writeUInt16(42)
        writer.writeUInt32(8)
        for (ifd, offset) in [(ifd0, 8), (ifd1, ifd1Offset), (exif, exifOffset), (interop, interopOffset)] {
            writer.writeBytes(IFDWriter.writeIFD(ifd, baseOffset: UInt32(offset), byteOrder: byteOrder))
        }
        writer.writeBytes(thumbnail)
        return writer.data
    }

    /// buildMinimalJPEG with an EXIF APP1 holding `tiff` right after SOI
    private func buildJPEG(exif tiff: Data) -> Data {
        let payload = Data("Exif".utf8) + [0, 0] + tiff
        let length = payload.count + 2
        return Data([0xFF, 0xD8, 0xFF, 0xE1, UInt8(length >> 8), UInt8(length & 0xFF)])
            + payload + buildMinimalJPEG().dropFirst(2)
    }

    func testJPEGRewriteKeepsThumbnailAndInteropIFD() throws {
        let thumbnail = Data([0xFF, 0xD8]) + Data(repeating: 0x5A, count: 300) + Data([0xFF, 0xD9])
        let jpeg = buildJPEG(exif: buildCameraTIFF(thumbnail: thumbnail))
        var structure = try EXIFKit.read(from: jpeg)
        XCTAssertEqual(structure.thumbnailData, thumbnail)

        structure.ifd0.set(tagID: Tag.software, value: .ascii("EXIFKit"))
        let rewritten = try EXIFKit.read(from: EXIFKit.write(structure, to: jpeg))

        XCTAssertEqual(rewritten.software, "EXIFKit")
        XCTAssertEqual(rewritten.thumbnailData, thumbnail)
        let interopPointer = try XCTUnwrap(rewritten.exifIFD?.value(for: 0xA005)?.uint32Value)
        let interop = try IFDReader.readIFD(
            from: XCTUnwrap(rewritten.sourceTIFFData), at: Int(interopPointer), byteOrder: .littleEndian
        )
        XCTAssertEqual(interop.value(for: 0x0001)?.stringValue, "R98")
    }

    func testJPEGWriteRejectsOversizedEXIF() {
        var structure = TIFFStructure(byteOrder: .littleEndian)
        structure.exifIFD = IFD()
        structure.exifIFD!.set(tagID: Tag.makerNote, value: .undefined(Data(count: 70_000)))
        XCTAssertThrowsError(try EXIFKit.write(structure, to: buildMinimalJPEG()))
    }

    func testJPEGInsertsEXIFAfterJFIFAndSkipsFillBytes() throws {
        var jpeg = buildMinimalJPEG()
        jpeg.insert(0xFF, at: 2) // fill byte before APP0

        var structure = TIFFStructure(byteOrder: .littleEndian)
        structure.ifd0.set(tagID: Tag.make, value: .ascii("Camera"))
        let written = try EXIFKit.write(structure, to: jpeg)

        XCTAssertEqual([UInt8](written.prefix(4)), [0xFF, 0xD8, 0xFF, 0xE0]) // JFIF APP0 stays first
        XCTAssertEqual(try EXIFKit.read(from: written).make, "Camera")
    }

    func testJPEGWriteWithoutImageDataThrows() {
        // SOI + APP0 only, e.g. a truncated download: there is no SOS to carry over
        let headerOnly = buildMinimalJPEG().prefix(20)
        XCTAssertThrowsError(try EXIFKit.write(TIFFStructure(byteOrder: .littleEndian), to: headerOnly))
    }

    // MARK: - Regression: TIFF

    func testTIFFWriteKeepsIFDsWordAligned() throws {
        var structure = TIFFStructure(byteOrder: .littleEndian)
        structure.ifd0.set(tagID: Tag.make, value: .ascii("Nikon"))
        let tiff = TIFFSerializer.serialize(structure) + [0x00] // odd length, like trailing image data

        var modified = try EXIFKit.read(from: tiff, format: .tiff)
        try modified.setGPSCoordinates(latitude: 1, longitude: 2)
        let written = try EXIFKit.write(modified, to: tiff, format: .tiff)

        var reader = ByteReader(data: written, byteOrder: .littleEndian)
        try reader.seek(to: 4)
        XCTAssertEqual(try reader.readUInt32() % 2, 0)
        let gpsPointer = try XCTUnwrap(EXIFKit.read(from: written, format: .tiff).ifd0.value(for: Tag.gpsIFDPointer))
        XCTAssertEqual(try XCTUnwrap(gpsPointer.uint32Value) % 2, 0)
    }

    func testTIFFRewriteReusesOriginalBytes() throws {
        var structure = TIFFStructure(byteOrder: .littleEndian)
        structure.ifd0.set(tagID: Tag.make, value: .ascii("Canon"))
        structure.exifIFD = IFD()
        structure.exifIFD!.set(tagID: Tag.isoSpeedRatings, value: .short(100))
        structure.exifIFD!.set(tagID: Tag.makerNote, value: .undefined(Data(repeating: 0xAB, count: 4096)))
        let tiff = TIFFSerializer.serialize(structure)

        // An unchanged write is byte-identical
        XCTAssertEqual(try EXIFKit.write(EXIFKit.read(from: tiff), to: tiff), tiff)

        // An edit appends only what changed; the 4 KB MakerNote stays where it was
        var edited = try EXIFKit.read(from: tiff)
        edited.exifIFD!.set(tagID: Tag.isoSpeedRatings, value: .short(200))
        edited.ifd0.set(tagID: Tag.artist, value: .ascii("Someone"))
        let once = try EXIFKit.write(edited, to: tiff)
        XCTAssertLessThan(once.count - tiff.count, 256)
        XCTAssertEqual(try EXIFKit.read(from: once).iso, 200)
        XCTAssertEqual(once.range(of: Data(repeating: 0xAB, count: 4096)), tiff.range(of: Data(repeating: 0xAB, count: 4096)))

        // Saving the same metadata again doesn't grow the file
        XCTAssertEqual(try EXIFKit.write(edited, to: once).count, once.count)
    }

    func testTIFFStripErasesOldGPSBytes() throws {
        var structure = TIFFStructure(byteOrder: .littleEndian)
        structure.ifd0.set(tagID: Tag.make, value: .ascii("Nikon"))
        try structure.setGPSCoordinates(latitude: 35.6762, longitude: 139.6503)
        structure.gpsIFD!.set(tagID: Tag.gpsMapDatum, value: .ascii("SECRET-DATUM"))
        let tiff = TIFFSerializer.serialize(structure)
        XCTAssertNotNil(tiff.range(of: Data("SECRET-DATUM".utf8)))

        let stripped = try EXIFKit.strip(from: tiff)
        let parsed = try EXIFKit.read(from: stripped)
        XCTAssertNil(parsed.gpsIFD)
        XCTAssertEqual(parsed.make, "Nikon")
        XCTAssertNil(stripped.range(of: Data("SECRET-DATUM".utf8)))
    }

    // MARK: - Regression: ISOBMFF (HEIF / CR3)

    private func box(_ type: String, _ payload: Data) -> Data {
        var writer = ByteWriter(byteOrder: .bigEndian)
        writer.writeUInt32(UInt32(payload.count + 8))
        writer.writeBytes(Data(type.utf8))
        writer.writeBytes(payload)
        return writer.data
    }

    /// Exif item per ISO 23008-12: big-endian offset to the TIFF header, "Exif\0\0", TIFF
    private func exifItem(_ tiff: Data) -> Data {
        Data([0, 0, 0, 6]) + Data("Exif".utf8) + [0, 0] + tiff
    }

    /// Minimal HEIF: ftyp + meta{iinf{infe "Exif"}, iloc} + mdat holding the Exif item.
    /// iloc uses 8-byte extent offsets so tests can point them anywhere.
    private func buildMinimalHEIF(item: Data, baseOffset: UInt32 = 0, iinfVersion: UInt8 = 0,
                                  extentOffset: UInt64? = nil, baseOffsetSize: UInt8 = 4, offsetSize: UInt8 = 8) -> Data {
        let ftyp = box("ftyp", Data("heic".utf8) + Data(count: 4) + Data("mif1heic".utf8))
        let infe = box("infe", Data([2, 0, 0, 0, 0, 1, 0, 0]) + Data("Exif".utf8) + [0])
        let entryCount = iinfVersion == 0 ? Data([0, 1]) : Data([0, 0, 0, 1])
        let iinf = box("iinf", Data([iinfVersion, 0, 0, 0]) + entryCount + infe)

        func meta(extentOffset: UInt64) -> Data {
            // With no extent offset field, base_offset holds the item's position
            let base = offsetSize == 0 ? extentOffset : UInt64(baseOffset)
            var iloc = ByteWriter(byteOrder: .bigEndian)
            iloc.writeBytes([0, 0, 0, 0])  // version 0, flags
            iloc.writeBytes([offsetSize << 4 | 4, baseOffsetSize << 4])  // offset_size, length_size 4, base_offset_size
            iloc.writeUInt16(1)            // item_count
            iloc.writeUInt16(1)            // item_ID
            iloc.writeUInt16(0)            // data_reference_index
            if baseOffsetSize == 4 { iloc.writeUInt32(UInt32(base)) }
            if baseOffsetSize == 8 { iloc.writeUInt32(UInt32(base >> 32)); iloc.writeUInt32(UInt32(truncatingIfNeeded: base)) }
            iloc.writeUInt16(1)            // extent_count
            if offsetSize == 8 {
                iloc.writeUInt32(UInt32(extentOffset >> 32))
                iloc.writeUInt32(UInt32(truncatingIfNeeded: extentOffset))
            }
            iloc.writeUInt32(UInt32(item.count))
            return box("meta", Data(count: 4) + iinf + box("iloc", iloc.data))
        }

        let itemStart = UInt64(ftyp.count + meta(extentOffset: 0).count + 8)
        let offset = offsetSize == 0 ? itemStart : itemStart - UInt64(baseOffset)
        return ftyp + meta(extentOffset: extentOffset ?? offset) + box("mdat", item)
    }

    func testHEIFInPlaceWriteUsesBigEndianHeaderOffset() throws {
        var structure = TIFFStructure(byteOrder: .bigEndian)
        structure.ifd0.set(tagID: Tag.make, value: .ascii("Apple"))
        let heif = buildMinimalHEIF(item: exifItem(TIFFSerializer.serialize(structure)) + Data(count: 64))
        XCTAssertEqual(ImageFormat.detect(from: heif), .heif)

        structure.ifd0.set(tagID: Tag.model, value: .ascii("iPhone"))
        let written = try EXIFKit.write(structure, to: heif)

        XCTAssertEqual(written.count, heif.count) // fit in place
        XCTAssertNotNil(written.range(of: Data([0, 0, 0, 6]) + Data("Exif".utf8)))
        XCTAssertEqual(try EXIFKit.read(from: written).model, "iPhone")
    }

    func testHEIFWriteThatGrowsAppendsMdat() throws {
        // A nonzero base_offset makes the patched extent offset relative to it
        for baseOffset: UInt32 in [0, 16] {
            var structure = TIFFStructure(byteOrder: .bigEndian)
            structure.ifd0.set(tagID: Tag.make, value: .ascii("Apple"))
            let heif = buildMinimalHEIF(item: exifItem(TIFFSerializer.serialize(structure)), baseOffset: baseOffset)

            structure.ifd0.set(tagID: Tag.imageDescription, value: .ascii(String(repeating: "x", count: 200)))
            let written = try EXIFKit.write(structure, to: heif)

            XCTAssertEqual(try ISOBMFFParser.parse(written).map(\.type), ["ftyp", "meta", "mdat", "mdat"])
            XCTAssertEqual(try EXIFKit.read(from: written).imageDescription?.count, 200)
        }
    }

    /// exiv2 reads an item from base_offset alone, so a grow must move base_offset, not the extent offset
    func testHEIFGrowWritesNewLocationToBaseOffset() throws {
        var structure = TIFFStructure(byteOrder: .bigEndian)
        structure.ifd0.set(tagID: Tag.make, value: .ascii("Apple"))
        // base_offset_size 8 with no extent offset field threw before: there was no field to repoint
        for (baseOffsetSize, offsetSize): (UInt8, UInt8) in [(4, 8), (0, 8), (8, 0)] {
            let heif = buildMinimalHEIF(item: exifItem(TIFFSerializer.serialize(structure)),
                                        baseOffsetSize: baseOffsetSize, offsetSize: offsetSize)
            var grown = structure
            grown.ifd0.set(tagID: Tag.imageDescription, value: .ascii(String(repeating: "x", count: 200)))
            let written = try EXIFKit.write(grown, to: heif)

            let boxes = try ISOBMFFParser.parse(written)
            let item = try ItemLocations(XCTUnwrap(boxes[1].child(ofType: "iloc"))).items[0]
            let newItemStart = UInt64(boxes[3].fileOffset + 8)
            XCTAssertEqual(item.baseOffset, baseOffsetSize == 0 ? 0 : newItemStart)
            XCTAssertEqual(item.baseOffset + item.extents[0].offset, newItemStart, "\(baseOffsetSize)/\(offsetSize)")
            XCTAssertEqual(try EXIFKit.read(from: written).imageDescription?.count, 200)
        }
    }

    /// HEIF with two images, each with its own Exif item: the one listed first describes the non-primary image
    private func buildTwoImageHEIF(primaryModel: String, otherModel: String, wideIDs: Bool = false) -> Data {
        func tiff(_ model: String) -> Data {
            var structure = TIFFStructure(byteOrder: .bigEndian)
            structure.ifd0.set(tagID: Tag.model, value: .ascii(model))
            return exifItem(TIFFSerializer.serialize(structure))
        }
        let items: [(id: UInt16, data: Data)] = [(1, tiff(otherModel)), (2, tiff(primaryModel))]
        let ftyp = box("ftyp", Data("heic".utf8) + Data(count: 4) + Data("mif1heic".utf8))
        let infes = items.map { box("infe", Data([2, 0, 0, 0, 0, UInt8($0.id), 0, 0]) + Data("Exif".utf8) + [0]) }
        let iinf = box("iinf", Data([0, 0, 0, 0, 0, UInt8(items.count)]) + infes.reduce(Data(), +))
        // Version 1 pitm and iref use 32-bit item IDs
        func id(_ value: UInt8) -> Data { wideIDs ? Data([0, 0, 0, value]) : Data([0, value]) }
        let version: UInt8 = wideIDs ? 1 : 0
        let pitm = box("pitm", Data([version, 0, 0, 0]) + id(20))
        // cdsc: Exif 1 describes image 21, Exif 2 describes the primary image 20
        let iref = box("iref", Data([version, 0, 0, 0]) + box("cdsc", id(1) + [0, 1] + id(21)) + box("cdsc", id(2) + [0, 1] + id(20)))
        func meta(itemStart: Int) -> Data {
            var iloc = ByteWriter(byteOrder: .bigEndian)
            iloc.writeBytes([0, 0, 0, 0, 0x44, 0x00]) // version 0; offset_size 4, length_size 4, base_offset_size 0
            iloc.writeUInt16(UInt16(items.count))
            var offset = itemStart
            for item in items {
                iloc.writeUInt16(item.id)
                iloc.writeUInt16(0) // data_reference_index
                iloc.writeUInt16(1) // extent_count
                iloc.writeUInt32(UInt32(offset))
                iloc.writeUInt32(UInt32(item.data.count))
                offset += item.data.count
            }
            return box("meta", Data(count: 4) + pitm + iinf + iref + box("iloc", iloc.data))
        }
        let itemStart = ftyp.count + meta(itemStart: 0).count + 8
        return ftyp + meta(itemStart: itemStart) + box("mdat", items.map(\.data).reduce(Data(), +))
    }

    func testHEIFMultiImageReadsAndWritesPrimaryImageExif() throws {
        XCTAssertEqual(try EXIFKit.read(from: buildTwoImageHEIF(primaryModel: "Primary", otherModel: "Other", wideIDs: true)).model, "Primary")
        let heif = buildTwoImageHEIF(primaryModel: "Primary", otherModel: "Other")
        var structure = try EXIFKit.read(from: heif)
        XCTAssertEqual(structure.model, "Primary")

        structure.ifd0.set(tagID: Tag.model, value: .ascii("Edited!"))
        let written = try EXIFKit.write(structure, to: heif) // grows: the items have no slack
        XCTAssertEqual(try EXIFKit.read(from: written).model, "Edited!")
        XCTAssertNotNil(written.range(of: Data("Other".utf8)))
        XCTAssertNil(written.range(of: Data("Primary".utf8)))
    }

    func testHEIFReadsIinfVersion1AndZeroHeaderOffset() throws {
        var structure = TIFFStructure(byteOrder: .littleEndian)
        structure.ifd0.set(tagID: Tag.make, value: .ascii("Sony"))
        // Header offset 0: TIFF starts right after the 4-byte field
        let heif = buildMinimalHEIF(item: Data(count: 4) + TIFFSerializer.serialize(structure), iinfVersion: 1)
        XCTAssertEqual(try EXIFKit.read(from: heif).make, "Sony")
    }

    func testHEIFOutOfRangeItemOffsetThrows() {
        let heif = buildMinimalHEIF(item: exifItem(Data(count: 16)), extentOffset: UInt64.max - 1)
        XCTAssertThrowsError(try EXIFKit.read(from: heif))
        XCTAssertThrowsError(try EXIFKit.write(TIFFStructure(byteOrder: .bigEndian), to: heif))
        XCTAssertThrowsError(try EXIFKit.strip(from: heif))
    }

    /// Minimal CR3: ftyp("crx ") + moov{uuid(Canon){CMT1, CMT2}} + mdat
    private func buildMinimalCR3(ifd0: IFD, exif: IFD, moovExtra: Data = Data()) -> Data {
        func cmt(_ type: String, _ ifd: IFD) -> Data {
            box(type, TIFFSerializer.serialize(TIFFStructure(byteOrder: .littleEndian, ifd0: ifd)))
        }
        let uuid = box("uuid", CR3Container.canonUUID + cmt("CMT1", ifd0) + cmt("CMT2", exif))
        return box("ftyp", Data("crx ".utf8) + Data(count: 4) + Data("crx isom".utf8))
            + box("moov", uuid + moovExtra) + box("mdat", Data("RAWDATA".utf8))
    }

    func testCR3WriteNeverMovesMdat() throws {
        var ifd0 = IFD()
        ifd0.set(tagID: Tag.make, value: .ascii("Canon"))
        ifd0.set(tagID: Tag.model, value: .ascii("Canon EOS R5"))
        var exif = IFD()
        exif.set(tagID: Tag.isoSpeedRatings, value: .short(100))
        let cr3 = buildMinimalCR3(ifd0: ifd0, exif: exif)
        XCTAssertEqual(ImageFormat.detect(from: cr3), .cr3)

        // Shrinking metadata is padded in place, so mdat keeps its offset
        var structure = try EXIFKit.read(from: cr3)
        structure.ifd0.set(tagID: Tag.model, value: .ascii("R5"))
        let written = try EXIFKit.write(structure, to: cr3)
        XCTAssertEqual(written.count, cr3.count)
        XCTAssertEqual(written.suffix(7), Data("RAWDATA".utf8))
        let reparsed = try EXIFKit.read(from: written)
        XCTAssertEqual(reparsed.model, "R5")
        XCTAssertEqual(reparsed.iso, 100)

        // Growing would shift mdat (and every absolute offset into it)
        structure.ifd0.set(tagID: Tag.model, value: .ascii(String(repeating: "x", count: 100)))
        XCTAssertThrowsError(try EXIFKit.write(structure, to: cr3))

        // No CMT4 box to hold GPS: must not be silently dropped
        structure = try EXIFKit.read(from: cr3)
        try structure.setGPSCoordinates(latitude: 1, longitude: 2)
        XCTAssertThrowsError(try EXIFKit.write(structure, to: cr3))

        // Strip removes identifying tags but keeps what LibRaw needs (Make/Model), and moves nothing
        structure = try EXIFKit.read(from: cr3)
        structure.ifd0.set(tagID: Tag.artist, value: .ascii("Jane"))
        exif.set(tagID: Tag.dateTimeOriginal, value: .ascii("2024:01:01 00:00:00"))
        let cr3WithOwner = buildMinimalCR3(ifd0: structure.ifd0, exif: exif)
        let stripped = try EXIFKit.strip(from: cr3WithOwner)
        XCTAssertEqual(stripped.count, cr3WithOwner.count)
        let strippedStructure = try EXIFKit.read(from: stripped)
        XCTAssertEqual(strippedStructure.model, "Canon EOS R5")
        XCTAssertEqual(strippedStructure.iso, 100)
        XCTAssertNil(strippedStructure.ifd0.entry(for: Tag.artist))
        XCTAssertNil(strippedStructure.exifIFD?.entry(for: Tag.dateTimeOriginal))
    }

    // MARK: - Regression: review fixes

    /// Offset of the MakerNote's bytes within an EXIF block
    private func makerNoteOffset(in tiff: Data) throws -> Int {
        let s = try TIFFParser.parse(tiff)
        let exifOffset = try XCTUnwrap(s.ifd0.value(for: Tag.exifIFDPointer)?.uint32Value)
        let layout = try IFDLayout(in: tiff, at: Int(exifOffset), byteOrder: s.byteOrder)
        return try XCTUnwrap(layout.values[Tag.makerNote]).lowerBound
    }

    private func buildMinimalPNG() -> Data {
        let ihdr = Data([0, 0, 0, 1, 0, 0, 0, 1, 8, 2, 0, 0, 0])
        let idat = Data([0x08, 0xD7, 0x63, 0xF8, 0xCF, 0xC0, 0x00, 0x00, 0x00, 0x03, 0x00, 0x01])
        return Data([0x89, 0x50, 0x4E, 0x47, 0x0D, 0x0A, 0x1A, 0x0A]) + buildPNGChunk(type: "IHDR", data: ihdr)
            + buildPNGChunk(type: "IDAT", data: idat) + buildPNGChunk(type: "IEND", data: Data())
    }

    private func jpegSegment(_ marker: UInt8, _ payload: Data) -> Data {
        let length = payload.count + 2
        return Data([0xFF, marker, UInt8(length >> 8), UInt8(length & 0xFF)]) + payload
    }

    /// Canon, Sony, Panasonic... MakerNotes hold offsets relative to the TIFF header, so a rewrite
    /// must leave the MakerNote where it was.
    func testContainerRewritesKeepMakerNoteOffset() throws {
        var structure = TIFFStructure(byteOrder: .littleEndian)
        structure.ifd0.set(tagID: Tag.make, value: .ascii("Canon"))
        structure.exifIFD = IFD()
        structure.exifIFD!.set(tagID: Tag.isoSpeedRatings, value: .short(100))
        structure.exifIFD!.set(tagID: Tag.makerNote, value: .undefined(Data((0..<64).map { UInt8($0) })))
        let tiff = TIFFSerializer.serialize(structure)
        let offset = try makerNoteOffset(in: tiff)

        let containers: [(name: String, file: Data)] = [
            ("JPEG", buildJPEG(exif: tiff)),
            ("PNG", try PNGContainer.writeEXIF(structure, to: buildMinimalPNG())),
            ("HEIF", buildMinimalHEIF(item: exifItem(tiff))),
        ]
        for (name, file) in containers {
            var read = try EXIFKit.read(from: file)
            // Grow IFD0 and add GPS: everything before the MakerNote changes size in a rebuild
            read.ifd0.set(tagID: Tag.software, value: .ascii(String(repeating: "s", count: 100)))
            read.ifd0.set(tagID: Tag.artist, value: .ascii("Someone"))
            try read.setGPSCoordinates(latitude: 35.0, longitude: 139.0)
            let reread = try EXIFKit.read(from: EXIFKit.write(read, to: file))

            XCTAssertEqual(try makerNoteOffset(in: XCTUnwrap(reread.sourceTIFFData)), offset, name)
            XCTAssertEqual(reread.exifIFD?.value(for: Tag.makerNote), structure.exifIFD?.value(for: Tag.makerNote), name)
            XCTAssertEqual(reread.software?.count, 100, name)
            XCTAssertEqual(reread.latitude ?? 0, 35.0, accuracy: 0.0001, name)
        }
    }

    func testDumpSurvivesZeroExposureTime() {
        for exposure in [URational(numerator: 0, denominator: 1), URational(numerator: 0, denominator: 0)] {
            var structure = TIFFStructure(byteOrder: .littleEndian)
            structure.exifIFD = IFD()
            structure.exifIFD!.set(tagID: Tag.exposureTime, value: .rational(exposure))
            XCTAssertFalse(EXIFKit.dump(structure).contains("Shutter: 1/"))
        }
        // A tiny exposure stored as a double made 1/exp overflow Int
        var structure = TIFFStructure(byteOrder: .littleEndian)
        structure.exifIFD = IFD()
        structure.exifIFD!.set(tagID: Tag.exposureTime, value: .double(1e-300))
        XCTAssertTrue(EXIFKit.dump(structure).contains("Shutter: 1/"))
    }

    func testSetGPSRejectsInvalidCoordinates() {
        var structure = TIFFStructure(byteOrder: .littleEndian)
        for (lat, lon, alt) in [(Double.nan, 0.0, nil), (0, .infinity, nil), (90.5, 0, nil),
                                (0, -180.5, nil), (0, 0, Double.nan), (0, 0, 1e10)] as [(Double, Double, Double?)] {
            XCTAssertThrowsError(try structure.setGPSCoordinates(latitude: lat, longitude: lon, altitude: alt))
        }
        XCTAssertNil(structure.gpsIFD)
    }

    func testGPSSecondsNeverRoundUpToSixty() throws {
        var structure = TIFFStructure(byteOrder: .littleEndian)
        try structure.setGPSCoordinates(latitude: 10.999999999, longitude: -180)
        guard case .rationals(let lat) = structure.gpsIFD?.value(for: Tag.gpsLatitude) else { return XCTFail() }
        XCTAssertEqual(lat.map(\.doubleValue), [11, 0, 0])
        XCTAssertEqual(structure.longitude ?? 0, -180, accuracy: 1e-9)
    }

    func testHEIFGrowingWriteZeroesOldItem() throws {
        var structure = TIFFStructure(byteOrder: .bigEndian)
        structure.ifd0.set(tagID: Tag.imageDescription, value: .ascii("old-secret-description"))
        let heif = buildMinimalHEIF(item: exifItem(TIFFSerializer.serialize(structure)))

        var read = try EXIFKit.read(from: heif)
        read.ifd0.set(tagID: Tag.imageDescription, value: .ascii(String(repeating: "n", count: 200)))
        let written = try EXIFKit.write(read, to: heif)

        XCTAssertGreaterThan(written.count, heif.count) // appended
        XCTAssertNil(written.range(of: Data("old-secret-description".utf8)))
        XCTAssertEqual(try EXIFKit.read(from: written).imageDescription?.count, 200)
    }

    func testRewritesLeaveNoStaleValues() throws {
        var structure = TIFFStructure(byteOrder: .littleEndian)
        structure.ifd0.set(tagID: Tag.make, value: .ascii("Nikon"))
        structure.ifd0.set(tagID: Tag.imageDescription, value: .ascii("old-secret-description"))
        try structure.setGPSCoordinates(latitude: 12.3456, longitude: 65.4321)
        let tiff = TIFFSerializer.serialize(structure)
        let oldLatitude = IFDWriter.serializeValue(try XCTUnwrap(structure.gpsIFD?.value(for: Tag.gpsLatitude)), byteOrder: .littleEndian)

        for file in [tiff, buildJPEG(exif: tiff)] {
            // Change one value, drop GPS entirely
            var read = try EXIFKit.read(from: file)
            read.ifd0.set(tagID: Tag.imageDescription, value: .ascii("new"))
            read.gpsIFD = nil
            read.ifd0.remove(tagID: Tag.gpsIFDPointer)
            let written = try EXIFKit.write(read, to: file)

            XCTAssertNil(written.range(of: Data("old-secret-description".utf8)))
            XCTAssertNil(written.range(of: oldLatitude))
            let reread = try EXIFKit.read(from: written)
            XCTAssertNil(reread.gpsIFD)
            XCTAssertEqual(reread.imageDescription, "new")
            XCTAssertEqual(reread.make, "Nikon")
        }
    }

    func testJPEGStripRemovesXMPAndIPTCButKeepsOrientation() throws {
        var structure = TIFFStructure(byteOrder: .littleEndian)
        structure.ifd0.set(tagID: Tag.make, value: .ascii("Apple"))
        structure.ifd0.set(tagID: Tag.orientation, value: .short(6))
        try structure.setGPSCoordinates(latitude: 1, longitude: 2)
        let xmp = jpegSegment(0xE1, Data("http://ns.adobe.com/xap/1.0/\0<x:xmpmeta>secret-xmp</x:xmpmeta>".utf8))
        let iptc = jpegSegment(0xED, Data("Photoshop 3.0\0secret-iptc".utf8))
        let icc = jpegSegment(0xE2, Data("ICC_PROFILE\0keep-me".utf8))
        let jpeg = try EXIFKit.write(structure, to: Data([0xFF, 0xD8]) + xmp + iptc + icc + buildMinimalJPEG().dropFirst(2))

        let stripped = try EXIFKit.strip(from: jpeg)
        for secret in ["secret-xmp", "secret-iptc", "Apple"] {
            XCTAssertNil(stripped.range(of: Data(secret.utf8)), secret)
        }
        XCTAssertNotNil(stripped.range(of: Data("keep-me".utf8)))
        let kept = try EXIFKit.read(from: stripped)
        XCTAssertEqual(kept.orientation, 6)
        XCTAssertEqual(kept.ifd0.entries.count, 1)
        XCTAssertNil(kept.gpsIFD)

        // Default orientation: nothing left to keep
        structure.ifd0.set(tagID: Tag.orientation, value: .short(1))
        XCTAssertThrowsError(try EXIFKit.read(from: EXIFKit.strip(from: EXIFKit.write(structure, to: buildMinimalJPEG()))))
    }

    func testPNGStripRemovesXMPAndKeepsOtherChunksByteForByte() throws {
        let png = buildMinimalPNG()
        let xmp = buildPNGChunk(type: "iTXt", data: Data("XML:com.adobe.xmp\0\0\0\0\0secret-xmp".utf8))
        let profile = buildPNGChunk(type: "zTXt", data: Data("Raw profile type exif\0\0secret-profile".utf8))
        // A chunk with a wrong CRC is still passed through untouched
        var comment = buildPNGChunk(type: "tEXt", data: Data("Comment\0keep-me".utf8))
        comment[comment.count - 1] ^= 0xFF
        let ihdrEnd = 8 + 25
        var withChunks = png.prefix(ihdrEnd) + xmp + profile + comment + png.dropFirst(ihdrEnd)
        var structure = TIFFStructure(byteOrder: .bigEndian)
        structure.ifd0.set(tagID: Tag.orientation, value: .short(3))
        withChunks = try EXIFKit.write(structure, to: withChunks)

        let stripped = try EXIFKit.strip(from: withChunks)
        XCTAssertNil(stripped.range(of: Data("secret-xmp".utf8)))
        XCTAssertNil(stripped.range(of: Data("secret-profile".utf8)))
        XCTAssertNotNil(stripped.range(of: comment))
        XCTAssertNotNil(stripped.range(of: png.dropFirst(ihdrEnd))) // IDAT + IEND unchanged
        XCTAssertEqual(try EXIFKit.read(from: stripped).orientation, 3)
    }

    func testHEIFStripZeroesXMPItem() throws {
        var structure = TIFFStructure(byteOrder: .bigEndian)
        structure.ifd0.set(tagID: Tag.make, value: .ascii("Apple"))
        let heif = buildMinimalHEIF(item: exifItem(TIFFSerializer.serialize(structure)))
        let meta = try XCTUnwrap(ISOBMFFParser.parse(heif).first(where: { $0.type == "meta" }))
        // Re-declare item 1 as an XMP mime item: strip must zero it like the Exif item
        let infe = box("infe", Data([2, 0, 0, 0, 0, 1, 0, 0]) + Data("mime".utf8) + [0]
                       + Data("application/rdf+xml".utf8) + [0])
        let xmpMeta = ISOBMFFBox(type: "meta", data: Data(), children: [
            ISOBMFFBox(type: "iinf", data: Data(), children: [
                ISOBMFFBox(type: "infe", data: infe.dropFirst(8), children: [], fileOffset: 0, totalSize: infe.count)
            ], fileOffset: 0, totalSize: 0),
        ], fileOffset: 0, totalSize: 0)
        XCTAssertEqual(ISOBMFFParser.itemInfos(in: xmpMeta).first?.contentType, "application/rdf+xml")
        XCTAssertEqual(ISOBMFFParser.findExifItemID(in: meta), 1)

        let stripped = try EXIFKit.strip(from: heif)
        XCTAssertNil(stripped.range(of: Data("Apple".utf8)))
        XCTAssertEqual(stripped.count, heif.count)
    }

    func testURLReadPrefersContentsOverExtension() throws {
        var structure = TIFFStructure(byteOrder: .bigEndian)
        structure.ifd0.set(tagID: Tag.make, value: .ascii("Samsung"))
        let heif = buildMinimalHEIF(item: exifItem(TIFFSerializer.serialize(structure)))
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("exifkit-\(UUID().uuidString).jpg")
        try heif.write(to: url)
        defer { try? FileManager.default.removeItem(at: url) }
        XCTAssertEqual(try EXIFKit.read(from: url).make, "Samsung")
    }

    func testORFAndRW2ReadThumbnails() throws {
        let thumbnail = Data([0xFF, 0xD8]) + Data(repeating: 0x33, count: 40) + Data([0xFF, 0xD9])
        for magic in [Data([0x52, 0x4F]), Data([0x55, 0x00])] { // "IIRO" (ORF), "IIU\0" (RW2)
            var raw = buildCameraTIFF(thumbnail: thumbnail)
            raw.replaceSubrange(2..<4, with: magic)
            let structure = try EXIFKit.read(from: raw)
            XCTAssertEqual(structure.make, "Canon")
            XCTAssertEqual(structure.thumbnailData, thumbnail)
        }
    }

    func testUnreadableEntriesAreDropped() throws {
        var writer = ByteWriter(byteOrder: .littleEndian)
        writer.writeBytes([0x49, 0x49]); writer.writeUInt16(42); writer.writeUInt32(8)
        writer.writeUInt16(3)
        // Unknown type 99
        writer.writeUInt16(0x9999); writer.writeUInt16(99); writer.writeUInt32(1); writer.writeUInt32(0)
        // Value offset past the end
        writer.writeUInt16(Tag.imageDescription); writer.writeUInt16(2); writer.writeUInt32(20); writer.writeUInt32(0xFFFF)
        // Valid
        writer.writeUInt16(Tag.orientation); writer.writeUInt16(3); writer.writeUInt32(1); writer.writeUInt32(6)
        writer.writeUInt32(0)

        let structure = try TIFFParser.parse(writer.data)
        XCTAssertEqual(structure.ifd0.entries.map(\.tagID), [Tag.orientation])
        XCTAssertEqual(structure.orientation, 6)
    }

    func testLargeValuesAreRead() throws {
        // The old 10 MB cap turned big (but present) values into junk 4-byte entries
        var structure = TIFFStructure(byteOrder: .littleEndian)
        structure.ifd0.set(tagID: 0xC634, value: .bytes([UInt8](repeating: 7, count: 11 * 1024 * 1024)))
        let parsed = try TIFFParser.parse(TIFFSerializer.serialize(structure))
        XCTAssertEqual(parsed.ifd0.value(for: 0xC634)?.rawData?.count, 11 * 1024 * 1024)
    }

    func testJPEGRemovingIFD1ZeroesThumbnail() throws {
        let thumbnail = Data([0xFF, 0xD8]) + Data("thumbnail-pixels".utf8) + Data([0xFF, 0xD9])
        let jpeg = buildJPEG(exif: buildCameraTIFF(thumbnail: thumbnail))
        var structure = try EXIFKit.read(from: jpeg)
        structure.ifd1 = nil
        let written = try EXIFKit.write(structure, to: jpeg)

        XCTAssertNil(written.range(of: Data("thumbnail-pixels".utf8)))
        let reread = try EXIFKit.read(from: written)
        XCTAssertNil(reread.ifd1)
        XCTAssertEqual(reread.make, "Canon")
        XCTAssertEqual(reread.iso, 100)
    }

    func testJPEGStripScrubsMPFImages() throws {
        func tiff(_ artist: String) -> Data {
            var structure = TIFFStructure(byteOrder: .littleEndian)
            structure.ifd0.set(tagID: Tag.artist, value: .ascii(artist))
            return TIFFSerializer.serialize(structure)
        }
        // A second image after the primary's EOI, as MPF (gain maps, depth, previews) stores it
        let secondary = buildJPEG(exif: tiff("secondary-owner"))
        let jpeg = buildJPEG(exif: tiff("primary-owner")) + secondary
        let stripped = try EXIFKit.strip(from: jpeg)

        XCTAssertNil(stripped.range(of: Data("primary-owner".utf8)))
        XCTAssertNil(stripped.range(of: Data("secondary-owner".utf8)))
        XCTAssertEqual(stripped.suffix(secondary.count).count, secondary.count)
        // Its EXIF APP1 became a COM segment of the same length: nothing moved
        let tail = stripped.suffix(secondary.count)
        XCTAssertEqual(Array(tail.prefix(6)), [0xFF, 0xD8, 0xFF, 0xFE] + Array(secondary.prefix(6).suffix(2)))
        XCTAssertEqual(stripped.suffix(secondary.count).suffix(2), Data([0xFF, 0xD9]))
    }

    func testScrubberSurvivesInvalidSegmentLengths() {
        for bytes: [UInt8] in [[0xFF, 0xE1, 0x00, 0x00, 0x45], [0xFF, 0xE1, 0x00, 0x01], [0xFF, 0xED, 0xFF, 0xFF]] {
            var data = Data(bytes)
            JPEGContainer.scrubEmbeddedMetadata(in: &data)
            XCTAssertEqual(data, Data(bytes))
        }
    }

    /// A RAW-like TIFF: IFD0 owner tags, an EXIF IFD with a MakerNote, GPS, and a preview JPEG with its own EXIF
    private func buildRAWLikeTIFF() throws -> Data {
        var preview = TIFFStructure(byteOrder: .littleEndian)
        preview.ifd0.set(tagID: Tag.artist, value: .ascii("preview-owner"))
        var structure = TIFFStructure(byteOrder: .littleEndian)
        structure.ifd0.set(tagID: Tag.make, value: .ascii("NIKON CORPORATION"))
        structure.ifd0.set(tagID: Tag.artist, value: .ascii("raw-owner"))
        structure.ifd0.set(tagID: 0xC62F, value: .ascii("SERIAL123")) // CameraSerialNumber
        structure.ifd0.set(tagID: 0xC000, value: .undefined(buildJPEG(exif: TIFFSerializer.serialize(preview))))
        structure.exifIFD = IFD()
        structure.exifIFD!.set(tagID: Tag.makerNote, value: .undefined(Data("Nikon\0white-balance".utf8)))
        structure.exifIFD!.set(tagID: Tag.isoSpeedRatings, value: .short(400))
        structure.exifIFD!.set(tagID: Tag.dateTimeOriginal, value: .ascii("2024:01:01 12:00:00"))
        try structure.setGPSCoordinates(latitude: 51.5, longitude: -0.1)
        return TIFFSerializer.serialize(structure)
    }

    func testRAWStripKeepsDecoderDataAndScrubsPreviews() throws {
        let raw = try buildRAWLikeTIFF()
        let stripped = try EXIFKit.strip(from: raw, format: .nef)
        let structure = try EXIFKit.read(from: stripped, format: .nef)

        XCTAssertEqual(stripped.count, raw.count)
        XCTAssertEqual(structure.make, "NIKON CORPORATION")
        XCTAssertEqual(structure.iso, 400)
        XCTAssertNotNil(structure.exifIFD?.entry(for: Tag.makerNote))
        XCTAssertNil(structure.gpsIFD)
        XCTAssertNil(structure.ifd0.entry(for: Tag.gpsIFDPointer))
        XCTAssertNil(structure.exifIFD?.entry(for: Tag.dateTimeOriginal))
        for text in ["raw-owner", "SERIAL123", "preview-owner", "2024:01:01"] {
            XCTAssertNil(stripped.range(of: Data(text.utf8)), text)
        }

        // Auto-detection reports NEF, ARW and PEF as .tiff: the MakerNote must survive that too
        let auto = try EXIFKit.read(from: EXIFKit.strip(from: raw))
        XCTAssertNotNil(auto.exifIFD?.entry(for: Tag.makerNote))
        XCTAssertNil(auto.exifIFD?.entry(for: Tag.dateTimeOriginal))

        // Without a MakerNote nothing needs the EXIF IFD, so it goes
        var plain = try EXIFKit.read(from: raw, format: .tiff)
        plain.exifIFD?.remove(tagID: Tag.makerNote)
        let plainTIFF = try EXIFKit.write(plain, to: raw, format: .tiff)
        let stripped2 = try EXIFKit.read(from: EXIFKit.strip(from: plainTIFF, format: .tiff), format: .tiff)
        XCTAssertNil(stripped2.exifIFD)
        XCTAssertEqual(stripped2.make, "NIKON CORPORATION")
    }

    func testRemoveIdentifyingMetadataKeepsCaptureSettings() throws {
        var structure = TIFFStructure(byteOrder: .littleEndian)
        structure.ifd0.set(tagID: Tag.copyright, value: .ascii("me"))
        structure.ifd0.set(tagID: Tag.orientation, value: .short(6))
        structure.ifd1 = IFD()
        structure.ifd1!.set(tagID: Tag.artist, value: .ascii("me"))
        structure.exifIFD = IFD()
        structure.exifIFD!.set(tagID: Tag.isoSpeedRatings, value: .short(200))
        structure.exifIFD!.set(tagID: 0xA431, value: .ascii("BODY-SERIAL"))
        structure.exifIFD!.set(tagID: 0xA437, value: .ascii("Photographer"))
        structure.ifd0.set(tagID: 0x9C9D, value: .bytes(Array("A\0".utf8))) // XPAuthor
        structure.ifd0.set(tagID: 0xC68C, value: .undefined(Data("original raw".utf8)))
        try structure.setGPSCoordinates(latitude: 1, longitude: 2)

        structure.removeIdentifyingMetadata(keepingExifIFD: true)
        XCTAssertNil(structure.gpsIFD)
        XCTAssertNil(structure.ifd0.entry(for: Tag.copyright))
        XCTAssertNil(structure.ifd1?.entry(for: Tag.artist))
        XCTAssertNil(structure.exifIFD?.entry(for: 0xA431))
        XCTAssertNil(structure.exifIFD?.entry(for: 0xA437))
        XCTAssertNil(structure.ifd0.entry(for: 0x9C9D))
        XCTAssertNil(structure.ifd0.entry(for: 0xC68C))
        XCTAssertEqual(structure.orientation, 6)
        XCTAssertEqual(structure.iso, 200)

        structure.removeIdentifyingMetadata(keepingExifIFD: false)
        XCTAssertNil(structure.exifIFD)
        XCTAssertNil(structure.ifd0.entry(for: Tag.exifIFDPointer))
    }

    func testJPEGWriteTrimsPaddingThatWouldOverflowAPP1() throws {
        // Fujifilm pads its EXIF block to ~64 KB (with a pattern, not zeros), so any growth in place overflows
        var structure = TIFFStructure(byteOrder: .littleEndian)
        structure.ifd0.set(tagID: Tag.make, value: .ascii("FUJIFILM"))
        var tiff = TIFFSerializer.serialize(structure)
        tiff += Data((0..<(65_500 - tiff.count)).map { UInt8(truncatingIfNeeded: $0) })
        let jpeg = buildJPEG(exif: tiff)

        var read = try EXIFKit.read(from: jpeg)
        read.ifd0.set(tagID: Tag.software, value: .ascii(String(repeating: "s", count: 200)))
        let reread = try EXIFKit.read(from: EXIFKit.write(read, to: jpeg))
        XCTAssertEqual(reread.software, String(repeating: "s", count: 200))
        XCTAssertEqual(reread.make, "FUJIFILM")
    }

    func testTIFFWritesIFD1Edits() throws {
        let tiff = buildCameraTIFF(thumbnail: Data([0xFF, 0xD8, 1, 2, 3, 0xFF, 0xD9]))
        var structure = try EXIFKit.read(from: tiff, format: .tiff)
        structure.ifd1?.set(tagID: Tag.artist, value: .ascii("thumb"))
        let reread = try EXIFKit.read(from: EXIFKit.write(structure, to: tiff, format: .tiff), format: .tiff)
        XCTAssertEqual(reread.ifd1?.value(for: Tag.artist)?.stringValue, "thumb")
        XCTAssertEqual(reread.thumbnailData, Data([0xFF, 0xD8, 1, 2, 3, 0xFF, 0xD9]))
    }

    func testEntriesSharingOneValueCannotAmplifyMemory() throws {
        // 100 entries all pointing at the same 4 KB value would otherwise read 400 KB from a 5 KB file
        var writer = ByteWriter(byteOrder: .littleEndian)
        writer.writeBytes([0x49, 0x49]); writer.writeUInt16(42); writer.writeUInt32(8)
        let valueOffset: UInt32 = 1214 // header 8 + count 2 + 100 entries * 12 + next 4
        writer.writeUInt16(100)
        for i in 0..<100 {
            writer.writeUInt16(UInt16(0xC000 + i)); writer.writeUInt16(7); writer.writeUInt32(4096); writer.writeUInt32(valueOffset)
        }
        writer.writeUInt32(0)
        writer.writeBytes([UInt8](repeating: 1, count: 4096))

        let structure = try TIFFParser.parse(writer.data)
        let total = structure.ifd0.entries.compactMap { $0.value.rawData?.count }.reduce(0, +)
        XCTAssertLessThanOrEqual(total, writer.data.count)
        XCTAssertGreaterThan(structure.ifd0.entries.count, 0)
    }

    /// IFD0 → IFD1 (GPS pointer) → IFD2, and a SubIFD off IFD0: only IFD0 and IFD1 are in `TIFFStructure`
    private func buildMultiPageTIFF() -> Data {
        let byteOrder = ByteOrder.littleEndian
        func size(_ ifd: IFD) -> Int { IFDWriter.writeIFD(ifd, baseOffset: 0, byteOrder: byteOrder).count }
        var ifd0 = IFD(), ifd1 = IFD(), ifd2 = IFD(), sub = IFD(), gps = IFD()
        ifd0.set(tagID: Tag.make, value: .ascii("Camera"))
        ifd0.set(tagID: 0x014A, value: .long(0))
        ifd1.set(tagID: Tag.artist, value: .ascii("page2-owner"))
        ifd1.set(tagID: Tag.gpsIFDPointer, value: .long(0))
        ifd2.set(tagID: 0x0100, value: .long(640))
        ifd2.set(tagID: Tag.artist, value: .ascii("page3-owner"))
        ifd2.set(tagID: 0x0101, value: .long(480))
        sub.set(tagID: Tag.copyright, value: .ascii("subifd-owner"))
        gps.set(tagID: 0x0012, value: .ascii("gps-secret-datum"))

        let o1 = 8 + size(ifd0), o2 = o1 + size(ifd1), oSub = o2 + size(ifd2), oGPS = oSub + size(sub)
        ifd0.set(tagID: 0x014A, value: .long(UInt32(oSub)))
        ifd0.nextIFDOffset = UInt32(o1)
        ifd1.set(tagID: Tag.gpsIFDPointer, value: .long(UInt32(oGPS)))
        ifd1.nextIFDOffset = UInt32(o2)
        var writer = ByteWriter(byteOrder: byteOrder)
        writer.writeBytes([0x49, 0x49]); writer.writeUInt16(42); writer.writeUInt32(8)
        for (ifd, offset) in [(ifd0, 8), (ifd1, o1), (ifd2, o2), (sub, oSub), (gps, oGPS)] {
            writer.writeBytes(IFDWriter.writeIFD(ifd, baseOffset: UInt32(offset), byteOrder: byteOrder))
        }
        return writer.data
    }

    func testTIFFStripReachesEveryIFD() throws {
        let tiff = buildMultiPageTIFF()
        let ifd2Offset = Int(try XCTUnwrap(EXIFKit.read(from: tiff, format: .tiff).ifd1?.nextIFDOffset))
        let stripped = try EXIFKit.strip(from: tiff, format: .tiff)

        XCTAssertEqual(stripped.count, tiff.count)
        for text in ["page2-owner", "page3-owner", "subifd-owner", "gps-secret-datum"] {
            XCTAssertNil(stripped.range(of: Data(text.utf8)), text)
        }
        let reread = try EXIFKit.read(from: stripped, format: .tiff)
        XCTAssertEqual(reread.make, "Camera")
        XCTAssertNil(reread.ifd1?.entry(for: Tag.gpsIFDPointer))
        // Removed entries leave the table; the rest still read, from where they were
        let ifd2 = try IFDReader.readIFD(from: stripped, at: ifd2Offset, byteOrder: .littleEndian)
        XCTAssertEqual(ifd2.entries.map(\.tagID), [0x0100, 0x0101])
        XCTAssertEqual(ifd2.value(for: 0x0101)?.uint32Value, 480)
    }

    func testJPEGStripKeepsMPFOffsets() throws {
        func tiff(_ artist: String, orientation: UInt16? = nil) -> Data {
            var structure = TIFFStructure(byteOrder: .littleEndian)
            structure.ifd0.set(tagID: Tag.artist, value: .ascii(artist))
            if let orientation { structure.ifd0.set(tagID: Tag.orientation, value: .short(orientation)) }
            return TIFFSerializer.serialize(structure)
        }
        let secondary = buildJPEG(exif: tiff("secondary-owner"))
        // XMP after the MPF APP2: removing it would shift the secondary image away from where MPF says it is
        let jpeg = Data([0xFF, 0xD8])
            + jpegSegment(0xE1, Data("Exif".utf8) + [0, 0] + tiff("primary-owner", orientation: 6))
            + jpegSegment(0xE2, Data("MPF\0".utf8) + Data(count: 16))
            + jpegSegment(0xE1, Data("http://ns.adobe.com/xap/1.0/\0xmp-owner".utf8))
            + buildMinimalJPEG().dropFirst(2) + secondary
        func distance(_ data: Data) throws -> Int {
            (data.count - secondary.count) - (try XCTUnwrap(data.range(of: Data("MPF\0".utf8))).lowerBound)
        }
        let stripped = try EXIFKit.strip(from: jpeg)

        XCTAssertEqual(try distance(stripped), try distance(jpeg))
        for text in ["primary-owner", "secondary-owner", "xmp-owner"] {
            XCTAssertNil(stripped.range(of: Data(text.utf8)), text)
        }
        XCTAssertEqual(try EXIFKit.read(from: stripped).orientation, 6)
    }

    func testJPEGStripRemovesEXIFWithNonZeroSixthHeaderByte() throws {
        var structure = TIFFStructure(byteOrder: .littleEndian)
        structure.ifd0.set(tagID: Tag.artist, value: .ascii("odd-header-owner"))
        var jpeg = buildJPEG(exif: TIFFSerializer.serialize(structure))
        jpeg[jpeg.startIndex + 6 + 5] = 0xFF // "Exif\0\xFF": exiftool still reads it
        XCTAssertNil(try EXIFKit.strip(from: jpeg).range(of: Data("odd-header-owner".utf8)))
    }

    func testCR3StripZeroesQuickTimeTimes() throws {
        var ifd0 = IFD()
        ifd0.set(tagID: Tag.make, value: .ascii("Canon"))
        let times = Data([0xDE, 0xAD, 0xBE, 0xEF, 0xCA, 0xFE, 0xBA, 0xBE])
        let mvhd = box("mvhd", Data(count: 4) + times + Data(repeating: 0x11, count: 88))
        let cr3 = buildMinimalCR3(ifd0: ifd0, exif: IFD(), moovExtra: box("trak", box("tkhd", Data(count: 4) + times + Data(count: 72))) + mvhd)
        let stripped = try EXIFKit.strip(from: cr3)
        XCTAssertEqual(stripped.count, cr3.count)
        XCTAssertNil(stripped.range(of: times))
        XCTAssertNotNil(stripped.range(of: Data(repeating: 0x11, count: 88))) // only the times
        XCTAssertEqual(try EXIFKit.read(from: stripped).make, "Canon")
    }

    func testUnreadableIFD1PointerIsNotZeroedOnEdit() throws {
        // IFD0's next-IFD pointer lands on bytes that read as a 1040-entry table: IFDReader rejects it,
        // and an edit must not zero the 12 KB that table would span
        var structure = TIFFStructure(byteOrder: .littleEndian)
        structure.ifd0.set(tagID: 0xC000, value: .undefined(Data([0x10, 0x04]) + Data(repeating: 0x22, count: 30)))
        structure.exifIFD = IFD()
        structure.exifIFD!.set(tagID: Tag.isoSpeedRatings, value: .short(100))
        structure.exifIFD!.set(tagID: Tag.makerNote, value: .undefined(Data(repeating: 0x33, count: 20_000)))
        var tiff = TIFFSerializer.serialize(structure)
        let bogus = try XCTUnwrap(tiff.range(of: Data([0x10, 0x04, 0x22, 0x22]))).lowerBound
        let ifd0Count = Int(tiff[8]) | Int(tiff[9]) << 8
        let nextField = 8 + 2 + ifd0Count * 12
        tiff.replaceSubrange(nextField..<nextField + 4, with: withUnsafeBytes(of: UInt32(bogus).littleEndian) { Data($0) })
        let jpeg = buildJPEG(exif: tiff)

        var read = try EXIFKit.read(from: jpeg)
        XCTAssertNil(read.ifd1)
        read.ifd0.set(tagID: Tag.software, value: .ascii("edited"))
        let reread = try EXIFKit.read(from: EXIFKit.write(read, to: jpeg))
        XCTAssertEqual(reread.software, "edited")
        XCTAssertEqual(reread.iso, 100)
        XCTAssertEqual(reread.exifIFD?.value(for: Tag.makerNote)?.rawData, Data(repeating: 0x33, count: 20_000))
        // Zeroing the EXIF IFD made the rewrite re-append the MakerNote, breaking its relative offsets
        XCTAssertEqual(try makerNoteOffset(in: XCTUnwrap(reread.sourceTIFFData)), try makerNoteOffset(in: tiff))
    }

    func testNoOpWriteIsByteFaithful() throws {
        // Leica stores ASCII without its NUL, cameras leave junk in inline padding and write count-0
        // strings: re-encoding those moved values and grew the file on a no-op write
        var w = ByteWriter(byteOrder: .littleEndian)
        w.writeBytes([0x49, 0x49]); w.writeUInt16(42); w.writeUInt32(8)
        w.writeUInt16(3)
        w.writeUInt16(Tag.make); w.writeUInt16(2); w.writeUInt32(7); w.writeUInt32(50)          // "LEICACA", no NUL
        w.writeUInt16(Tag.orientation); w.writeUInt16(3); w.writeUInt32(1); w.writeBytes([6, 0, 0xAB, 0xAB])
        w.writeUInt16(Tag.artist); w.writeUInt16(2); w.writeUInt32(0); w.writeUInt32(0)         // count 0
        w.writeUInt32(0)
        w.writeBytes(Data("LEICACA".utf8)); w.writeByte(0)
        let tiff = w.data

        let structure = try EXIFKit.read(from: tiff, format: .tiff)
        XCTAssertEqual(structure.make, "LEICACA")
        XCTAssertEqual(try EXIFKit.write(structure, to: tiff, format: .tiff), tiff)
        let jpeg = buildJPEG(exif: tiff)
        XCTAssertEqual(try EXIFKit.write(EXIFKit.read(from: jpeg), to: jpeg), jpeg)
    }

    func testBlankXMPPacketFillsExactly() {
        for length in [0, 10, 300] {
            XCTAssertEqual(ISOBMFFParser.blankXMPPacket(length: length).count, length)
        }
        let packet = String(decoding: ISOBMFFParser.blankXMPPacket(length: 300), as: UTF8.self)
        XCTAssertTrue(packet.hasPrefix("<?xpacket begin="))
        XCTAssertTrue(packet.hasSuffix("<?xpacket end=\"w\"?>"))
    }

    func testHEIFItemReferencesParse() throws {
        // pitm v0 (item 1); iref v0 with cdsc: item 5 describes items 1 and 2
        let meta = box("meta", Data(count: 4)
                       + box("pitm", Data([0, 0, 0, 0, 0, 1]))
                       + box("iref", Data(count: 4) + box("cdsc", Data([0, 5, 0, 2, 0, 1, 0, 2])))
                       + box("hdlr", Data(count: 24)))
        let parsed = try XCTUnwrap(ISOBMFFParser.parse(meta).first)
        XCTAssertEqual(ISOBMFFParser.primaryItemID(in: parsed), 1)
        XCTAssertEqual(ISOBMFFParser.describedItems(in: parsed), [5: [1, 2]])
    }

    func testStripKeepsSonySR2PrivateButDropsDNGPrivateData() throws {
        // 0xC634 is SR2Private in Sony ARWs (older bodies' as-shot white balance), DNGPrivateData in DNGs
        var structure = TIFFStructure(byteOrder: .littleEndian)
        structure.ifd0.set(tagID: Tag.make, value: .ascii("SONY"))
        structure.ifd0.set(tagID: 0xC634, value: .long(1234))
        let arw = TIFFSerializer.serialize(structure)
        XCTAssertNotNil(try EXIFKit.read(from: EXIFKit.strip(from: arw, format: .arw), format: .arw).ifd0.entry(for: 0xC634))
        XCTAssertNotNil(try EXIFKit.read(from: EXIFKit.strip(from: arw)).ifd0.entry(for: 0xC634))

        structure.ifd0.set(tagID: 0xC612, value: .bytes([1, 4, 0, 0])) // DNGVersion
        structure.ifd0.set(tagID: 0xC634, value: .undefined(Data("Adobe\0MakN".utf8)))
        let dng = TIFFSerializer.serialize(structure)
        XCTAssertNil(try EXIFKit.read(from: EXIFKit.strip(from: dng, format: .dng), format: .dng).ifd0.entry(for: 0xC634))
    }

    func testDuplicateTagIsNotReplacedByItsUnreadableCopy() throws {
        // Make twice: a readable ASCII entry, then one of unknown type 99 (dropped by the reader)
        var w = ByteWriter(byteOrder: .littleEndian)
        w.writeBytes([0x49, 0x49]); w.writeUInt16(42); w.writeUInt32(8)
        w.writeUInt16(3)
        w.writeUInt16(Tag.make); w.writeUInt16(2); w.writeUInt32(11); w.writeUInt32(50)
        w.writeUInt16(Tag.make); w.writeUInt16(99); w.writeUInt32(1); w.writeUInt32(0)
        w.writeUInt16(Tag.orientation); w.writeUInt16(3); w.writeUInt32(1); w.writeUInt32(6)
        w.writeUInt32(0)
        w.writeBytes(Data("TestCamera\0".utf8)); w.writeByte(0)
        let tiff = w.data

        var structure = try EXIFKit.read(from: tiff, format: .tiff)
        XCTAssertEqual(structure.make, "TestCamera")
        XCTAssertEqual(try EXIFKit.read(from: EXIFKit.write(structure, to: tiff, format: .tiff), format: .tiff).make, "TestCamera")
        structure.ifd0.set(tagID: Tag.artist, value: .ascii("A"))
        let edited = try EXIFKit.read(from: EXIFKit.write(structure, to: tiff, format: .tiff), format: .tiff)
        XCTAssertEqual(edited.make, "TestCamera")
        XCTAssertEqual(edited.orientation, 6)
    }

    /// IFD0 DateTime and EXIF DateTimeOriginal share one value; IFD0 and IFD1 share XResolution
    private func buildSharedValueTIFF() -> Data {
        var w = ByteWriter(byteOrder: .littleEndian)
        w.writeBytes([0x49, 0x49]); w.writeUInt16(42); w.writeUInt32(8)
        // IFD0 at 8: XResolution, DateTime, ExifIFDPointer; next -> IFD1
        let ifd0 = 8, ifd1 = ifd0 + 2 + 3 * 12 + 4, exif = ifd1 + 2 + 3 * 12 + 4
        let date = exif + 2 + 1 * 12 + 4, resolution = date + 20, thumb = resolution + 8
        w.writeUInt16(3)
        w.writeUInt16(0x011A); w.writeUInt16(5); w.writeUInt32(1); w.writeUInt32(UInt32(resolution))
        w.writeUInt16(Tag.dateTime); w.writeUInt16(2); w.writeUInt32(20); w.writeUInt32(UInt32(date))
        w.writeUInt16(Tag.exifIFDPointer); w.writeUInt16(4); w.writeUInt32(1); w.writeUInt32(UInt32(exif))
        w.writeUInt32(UInt32(ifd1))
        // IFD1: XResolution (shared), thumbnail offset/length
        w.writeUInt16(3)
        w.writeUInt16(0x011A); w.writeUInt16(5); w.writeUInt32(1); w.writeUInt32(UInt32(resolution))
        w.writeUInt16(0x0201); w.writeUInt16(4); w.writeUInt32(1); w.writeUInt32(UInt32(thumb))
        w.writeUInt16(0x0202); w.writeUInt16(4); w.writeUInt32(1); w.writeUInt32(4)
        w.writeUInt32(0)
        // EXIF: DateTimeOriginal (shared with IFD0 DateTime)
        w.writeUInt16(1)
        w.writeUInt16(Tag.dateTimeOriginal); w.writeUInt16(2); w.writeUInt32(20); w.writeUInt32(UInt32(date))
        w.writeUInt32(0)
        w.writeBytes(Data("2020:01:01 10:00:00\0".utf8))
        w.writeUInt32(72); w.writeUInt32(1)
        w.writeBytes([0xFF, 0xD8, 0xFF, 0xD9])
        return w.data
    }

    func testRewritesNeverZeroBytesAnotherIFDStillUses() throws {
        let jpeg = buildJPEG(exif: buildSharedValueTIFF())
        var structure = try EXIFKit.read(from: jpeg)
        XCTAssertEqual(structure.ifd0.value(for: Tag.dateTime)?.stringValue, "2020:01:01 10:00:00")

        structure.exifIFD?.set(tagID: Tag.dateTimeOriginal, value: .ascii("2021:02:02 11:11:11"))
        var reread = try EXIFKit.read(from: EXIFKit.write(structure, to: jpeg))
        XCTAssertEqual(reread.ifd0.value(for: Tag.dateTime)?.stringValue, "2020:01:01 10:00:00")
        XCTAssertEqual(reread.exifIFD?.value(for: Tag.dateTimeOriginal)?.stringValue, "2021:02:02 11:11:11")

        structure = try EXIFKit.read(from: jpeg)
        structure.ifd1 = nil
        reread = try EXIFKit.read(from: EXIFKit.write(structure, to: jpeg))
        XCTAssertNil(reread.ifd1)
        XCTAssertEqual(reread.ifd0.value(for: 0x011A)?.doubleValue, 72)
    }

    // MARK: - Regression: writing a structure into a TIFF or RAW it wasn't read from

    func testWriteUsesTargetByteOrder() throws {
        let raw = try buildRAWLikeTIFF() // little-endian
        let read = try EXIFKit.read(from: raw, format: .nef)
        var structure = TIFFStructure(byteOrder: .bigEndian, ifd0: read.ifd0, exifIFD: read.exifIFD, gpsIFD: read.gpsIFD)
            .withSourceData(raw)
        structure.ifd0.set(tagID: Tag.model, value: .ascii("D700"))

        let written = try EXIFKit.write(structure, to: raw, format: .nef)
        XCTAssertEqual(written.prefix(2), Data("II".utf8))
        let reread = try EXIFKit.read(from: written, format: .nef)
        XCTAssertEqual(reread.model, "D700")
        XCTAssertEqual(reread.iso, 400)
        XCTAssertEqual(reread.exifIFD?.value(for: Tag.makerNote), read.exifIFD?.value(for: Tag.makerNote))
        XCTAssertEqual(reread.gpsIFD?.value(for: Tag.gpsLatitude), read.gpsIFD?.value(for: Tag.gpsLatitude))
    }

    func testForeignStructureKeepsTargetImageAndDecoderData() throws {
        var original = try EXIFKit.read(from: buildRAWLikeTIFF(), format: .nef)
        original.exifIFD!.set(tagID: 0xA302, value: .undefined(Data([0, 2, 0, 2, 1, 0, 2, 1]))) // CFAPattern
        let raw = try EXIFKit.write(original, to: buildRAWLikeTIFF(), format: .nef)

        var foreign = TIFFStructure(byteOrder: .bigEndian)
        foreign.ifd0.set(tagID: Tag.make, value: .ascii("NIKON"))
        foreign.ifd0.set(tagID: Tag.artist, value: .ascii("new-owner"))
        foreign.ifd0.set(tagID: Tag.imageWidth, value: .long(1))       // describes another file's pixels
        foreign.ifd0.set(tagID: Tag.orientation, value: .short(8))
        foreign.ifd1 = IFD()
        foreign.ifd1!.set(tagID: Tag.jpegInterchangeFormat, value: .long(12345))
        foreign.exifIFD = IFD()
        foreign.exifIFD!.set(tagID: Tag.isoSpeedRatings, value: .short(800))
        foreign.exifIFD!.set(tagID: Tag.makerNote, value: .undefined(Data("Canon-note".utf8)))
        foreign.exifIFD!.set(tagID: Tag.interopIFDPointer, value: .long(0xDEAD))
        foreign.exifIFD!.set(tagID: 0xA302, value: .undefined(Data([0, 2, 0, 2, 0, 1, 1, 2])))

        let written = try EXIFKit.write(foreign, to: raw, format: .nef)
        let reread = try EXIFKit.read(from: written, format: .nef)
        XCTAssertEqual(reread.make, "NIKON CORPORATION") // decoders pick the RAW decoder from Make/Model
        XCTAssertEqual(reread.ifd0.value(for: Tag.artist)?.stringValue, "new-owner")
        XCTAssertEqual(reread.exifIFD?.value(for: 0xA302), original.exifIFD?.value(for: 0xA302))
        XCTAssertNil(reread.ifd0.entry(for: Tag.imageWidth))
        XCTAssertNil(reread.ifd0.entry(for: Tag.orientation))
        XCTAssertNil(reread.ifd1)
        XCTAssertEqual(reread.ifd0.value(for: 0xC000), original.ifd0.value(for: 0xC000)) // preview
        XCTAssertEqual(reread.ifd0.value(for: 0xC62F), original.ifd0.value(for: 0xC62F)) // DNG/vendor tag
        XCTAssertEqual(reread.iso, 800)
        XCTAssertEqual(reread.exifIFD?.value(for: Tag.makerNote), original.exifIFD?.value(for: Tag.makerNote))
        XCTAssertNil(reread.exifIFD?.entry(for: Tag.interopIFDPointer))
        XCTAssertNil(reread.gpsIFD)
        XCTAssertNil(written.range(of: Data("raw-owner".utf8)))

        // No EXIF IFD in the source: the target's MakerNote still stays
        let bare = try EXIFKit.read(from: EXIFKit.write(TIFFStructure(byteOrder: .littleEndian), to: raw, format: .nef), format: .nef)
        XCTAssertEqual(bare.exifIFD?.value(for: Tag.makerNote), original.exifIFD?.value(for: Tag.makerNote))
        XCTAssertNil(bare.iso)
        XCTAssertEqual(bare.ifd0.value(for: 0xC000), original.ifd0.value(for: 0xC000))
    }

    /// A little-endian TIFF with 64 KB of image bytes after its IFDs, derived from `fill`. As an RW2 (magic 0x55),
    /// IFD0 holds Panasonic's placeholder strips and the image is at RawDataOffset (0x0118).
    private func buildPixelTIFF(fill: UInt8, rw2: Bool = false, configure: (inout TIFFStructure) -> Void = { _ in }) -> Data {
        var structure = TIFFStructure(byteOrder: .littleEndian)
        configure(&structure)
        let pixelTag: UInt16 = rw2 ? 0x0118 : Tag.stripOffsets
        structure.ifd0.set(tagID: Tag.stripOffsets, value: .long(rw2 ? 0xFFFF_FFFF : 0))
        structure.ifd0.set(tagID: Tag.stripByteCounts, value: .long(rw2 ? 0 : 1 << 16))
        structure.ifd0.set(tagID: pixelTag, value: .long(0))
        structure.ifd0.set(tagID: pixelTag, value: .long(UInt32(TIFFSerializer.serialize(structure).count)))
        var data = TIFFSerializer.serialize(structure) + Data((0..<(1 << 16)).map { UInt8(truncatingIfNeeded: $0 * Int(fill)) })
        if rw2 { data[2] = 0x55 }
        return data
    }

    /// Writing the same structure again into the file an earlier write produced: still the same image,
    /// so every edit is written, including removals of tags only same-image writes may change
    func testSecondWriteOfSameStructureKeepsEdits() throws {
        for format: ImageFormat in [.tiff, .rw2] {
            let raw = buildPixelTIFF(fill: 3, rw2: format == .rw2) { $0.ifd0.set(tagID: 0xC62F, value: .ascii("SERIAL")) }
            var structure = try EXIFKit.read(from: raw, format: format)
            structure.ifd0.set(tagID: Tag.orientation, value: .short(6))
            let first = try EXIFKit.write(structure, to: raw, format: format)
            structure.ifd0.set(tagID: Tag.orientation, value: .short(8))
            structure.ifd0.remove(tagID: 0xC62F) // CameraSerialNumber
            let second = try EXIFKit.read(from: EXIFKit.write(structure, to: first, format: format), format: format)

            XCTAssertEqual(second.ifd0.value(for: Tag.orientation), .short(8), "\(format)")
            XCTAssertNil(second.ifd0.entry(for: 0xC62F), "\(format)")
        }
    }

    /// Two images with the same layout (every RW2 has the same IFD0 placeholders; same-size TIFFs share strip
    /// offsets) are still different images: only metadata crosses
    func testSameLayoutFromAnotherImageBringsOnlyMetadata() throws {
        for format: ImageFormat in [.tiff, .rw2] {
            func image(_ fill: UInt8, _ model: String, _ orientation: UInt16) -> Data {
                buildPixelTIFF(fill: fill, rw2: format == .rw2) {
                    $0.ifd0.set(tagID: Tag.model, value: .ascii(model))
                    $0.ifd0.set(tagID: Tag.orientation, value: .short(orientation))
                    $0.ifd0.set(tagID: Tag.artist, value: .ascii(model + "-owner"))
                }
            }
            let target = image(5, "Target", 1)
            let written = try EXIFKit.write(EXIFKit.read(from: image(7, "Source", 6), format: format), to: target, format: format)
            let reread = try EXIFKit.read(from: written, format: format)

            XCTAssertEqual(reread.orientation, 1, "\(format)")
            XCTAssertEqual(reread.ifd0.value(for: Tag.artist)?.stringValue, "Source-owner", "\(format)")
            // A RAW keeps its Make/Model, which decoders read; a plain TIFF takes the source's
            XCTAssertEqual(reread.model, format == .rw2 ? "Target" : "Source", "\(format)")
        }
    }

    /// An RW2 whose raw data moved but whose old bytes stayed: its RawDataOffset differs, so it's another image
    func testRW2WithMovedRawDataIsAnotherImage() throws {
        let target = buildPixelTIFF(fill: 5, rw2: true) { $0.ifd0.set(tagID: Tag.model, value: .ascii("Target")) }
        var twin = try EXIFKit.read(from: target, format: .rw2)
        let rawOffset = try XCTUnwrap(twin.ifd0.value(for: 0x0118)?.uint32Value)
        twin.ifd0.set(tagID: 0x0118, value: .long(rawOffset + 16))
        twin.ifd0.set(tagID: Tag.model, value: .ascii("Moved!"))
        let source = try EXIFKit.read(from: EXIFKit.write(twin, to: target, format: .rw2), format: .rw2)

        let written = try EXIFKit.read(from: EXIFKit.write(source, to: target, format: .rw2), format: .rw2)
        XCTAssertEqual(written.ifd0.value(for: 0x0118)?.uint32Value, rawOffset)
        XCTAssertEqual(written.model, "Target")
    }

    /// A crafted list of thousands of SubIFD pointers mustn't make the same-image check parse each one
    func testManySubIFDPointersStayCheap() throws {
        // Every pointer aims at IFD0, made large (400 entries with 200-byte values). Edits keep its table in place.
        func ifd0Offset(_ data: Data) -> UInt32 { data[4..<8].reversed().reduce(0) { $0 << 8 | UInt32($1) } }
        var structure = try EXIFKit.read(from: buildPixelTIFF(fill: 9), format: .tiff)
        for tag in 0xD000..<0xD190 { structure.ifd0.set(tagID: UInt16(tag), value: .undefined(Data(count: 200))) }
        structure.ifd0.set(tagID: Tag.artist, value: .ascii("aaaa"))
        structure.ifd0.set(tagID: Tag.orientation, value: .short(1))
        structure.ifd0.set(tagID: 0x014A, value: .longs(Array(repeating: 0, count: 20_000)))
        var tiff = try EXIFKit.write(structure, to: buildPixelTIFF(fill: 9), format: .tiff)
        structure = try EXIFKit.read(from: tiff, format: .tiff)
        structure.ifd0.set(tagID: 0x014A, value: .longs(Array(repeating: ifd0Offset(tiff), count: 20_000)))
        tiff = try EXIFKit.write(structure, to: tiff, format: .tiff)

        var reread = try EXIFKit.read(from: tiff, format: .tiff)
        reread.ifd0.set(tagID: Tag.artist, value: .ascii("bbbb"))
        let first = try EXIFKit.write(reread, to: tiff, format: .tiff)
        XCTAssertEqual(ifd0Offset(first), ifd0Offset(tiff))
        reread.ifd0.set(tagID: Tag.orientation, value: .short(8))
        let start = Date()
        let second = try EXIFKit.read(from: EXIFKit.write(reread, to: first, format: .tiff), format: .tiff)
        XCTAssertLessThan(Date().timeIntervalSince(start), 3)
        XCTAssertEqual(second.orientation, 8) // still the same image
    }

    func testIPTCStoredAsLongSurvivesByteOrderChange() throws {
        let iptc = Data([0x1C, 0x02, 0x00, 0x00, 0x02, 0x00, 0x04, 0x1C]) // starts like an IPTC record
        var foreign = TIFFStructure(byteOrder: .bigEndian)
        foreign.ifd0.set(tagID: Tag.iptc, value: .longs([0x1C02_0000, 0x0200_041C])) // Photoshop's LONG
        let written = try EXIFKit.write(foreign, to: buildRAWLikeTIFF(), format: .nef) // little-endian
        XCTAssertNotNil(written.range(of: iptc))
        XCTAssertEqual(try EXIFKit.read(from: written, format: .nef).ifd0.value(for: Tag.iptc), .undefined(iptc))
    }

    // MARK: - GPS edits reach preview JPEGs

    /// A DNG-like TIFF with GPS whose preview JPEG (IFD0 0xC000) carries its own copy of the GPS IFD
    private func buildTIFFWithGPSPreview(mainGPS: Bool = true, nested: Data? = nil, duplicateTag: Bool = false) throws -> Data {
        var preview = TIFFStructure(byteOrder: .littleEndian)
        preview.ifd0.set(tagID: Tag.make, value: .ascii("Apple"))
        preview.ifd0.set(tagID: Tag.model, value: .ascii("iPhone 12 Pro"))
        if let nested { preview.ifd0.set(tagID: 0xC000, value: .undefined(nested)) }
        try preview.setGPSCoordinates(latitude: 37.3, longitude: -122.0)
        var exif = TIFFSerializer.serialize(preview)
        if duplicateTag, let model = exif.range(of: Data([0x10, 0x01, 0x02, 0x00])) {
            exif[model.lowerBound] = 0x0F // Model retagged as a second Make: can't be rewritten at the same length
        }
        var structure = TIFFStructure(byteOrder: .littleEndian)
        structure.ifd0.set(tagID: Tag.make, value: .ascii("Apple"))
        structure.ifd0.set(tagID: 0xC000, value: .undefined(buildJPEG(exif: exif)))
        if mainGPS { try structure.setGPSCoordinates(latitude: 37.3, longitude: -122.0) }
        return TIFFSerializer.serialize(structure)
    }

    private func previewEXIF(in tiff: Data) throws -> TIFFStructure {
        guard case .undefined(let jpeg)? = try EXIFKit.read(from: tiff).ifd0.value(for: 0xC000) else {
            throw EXIFError.tagNotFound(0xC000)
        }
        return try JPEGContainer.readEXIF(from: jpeg)
    }

    func testGPSChangeRemovesPreviewGPS() throws {
        let tiff = try buildTIFFWithGPSPreview()
        for format: ImageFormat in [.tiff, .dng] {
            // Other edits, or none, leave the preview alone
            var structure = try EXIFKit.read(from: tiff, format: format)
            XCTAssertNotNil(try previewEXIF(in: EXIFKit.write(structure, to: tiff, format: format)).latitude)
            structure.ifd0.set(tagID: Tag.artist, value: .ascii("me"))
            XCTAssertNotNil(try previewEXIF(in: EXIFKit.write(structure, to: tiff, format: format)).latitude)

            // Removing GPS removes the preview's copy too, without moving anything
            structure.gpsIFD = nil
            let removed = try EXIFKit.write(structure, to: tiff, format: format)
            XCTAssertNil(try previewEXIF(in: removed).gpsIFD, "\(format)")
            XCTAssertEqual(try previewEXIF(in: removed).make, "Apple")
            XCTAssertNil(try EXIFKit.read(from: removed).latitude)

            // A new position: the preview's old one goes rather than staying behind
            try structure.setGPSCoordinates(latitude: 1, longitude: 2)
            let moved = try EXIFKit.write(structure, to: tiff, format: format)
            XCTAssertNil(try previewEXIF(in: moved).gpsIFD, "\(format)")
            XCTAssertEqual(try EXIFKit.read(from: moved).latitude ?? 0, 1, accuracy: 1e-6)
        }
    }

    /// A preview that only has GPS left (main GPS removed by another tool) is cleaned by a write without GPS
    func testWriteWithoutGPSRemovesPreviewOnlyGPS() throws {
        let tiff = try buildTIFFWithGPSPreview(mainGPS: false)
        let written = try EXIFKit.write(EXIFKit.read(from: tiff), to: tiff)
        XCTAssertNil(try previewEXIF(in: written).gpsIFD)
        XCTAssertEqual(written.count, tiff.count)
    }

    func testPreviewGPSRemovalReachesNestedThumbnails() throws {
        var thumb = TIFFStructure(byteOrder: .bigEndian)
        try thumb.setGPSCoordinates(latitude: 51.5, longitude: -0.12)
        let tiff = try buildTIFFWithGPSPreview(nested: buildJPEG(exif: TIFFSerializer.serialize(thumb)))
        var structure = try EXIFKit.read(from: tiff)
        structure.gpsIFD = nil
        let preview = try previewEXIF(in: EXIFKit.write(structure, to: tiff))
        XCTAssertNil(preview.gpsIFD)
        guard case .undefined(let nested)? = preview.ifd0.value(for: 0xC000) else { return XCTFail("nested JPEG lost") }
        XCTAssertNil(try JPEGContainer.readEXIF(from: nested).gpsIFD)
    }

    /// A preview EXIF block that can't be rewritten at its length is blanked instead of failing the write (and strip)
    func testUnrewritablePreviewIsBlankedNotFatal() throws {
        let tiff = try buildTIFFWithGPSPreview(duplicateTag: true)
        var structure = try EXIFKit.read(from: tiff)
        structure.gpsIFD = nil
        let written = try EXIFKit.write(structure, to: tiff)
        XCTAssertEqual(written.count, tiff.count)
        XCTAssertThrowsError(try previewEXIF(in: written)) // no EXIF left in the preview
        XCTAssertNoThrow(try EXIFKit.strip(from: tiff))
    }

    /// Only APPn segments right after an SOI are looked at: an Exif-like pattern after other bytes is not a preview's
    func testPreviewGPSRemovalIgnoresExifAfterNonAPPSegments() throws {
        var gps = TIFFStructure(byteOrder: .littleEndian)
        try gps.setGPSCoordinates(latitude: 1, longitude: 2)
        let app1 = buildJPEG(exif: TIFFSerializer.serialize(gps)).dropFirst(2) // FF E1 ... without the SOI
        let bytes = Data([0xFF, 0xD8, 0xFF, 0xDB, 0x00, 0x04, 0x00, 0x00]) + app1
        var data = bytes
        JPEGContainer.removeEmbeddedGPS(in: &data)
        XCTAssertEqual(data, bytes)
    }

    /// A second GPS pointer that survives the rewrite: the block is blanked
    func testPreviewWithDuplicatedGPSPointerIsBlanked() throws {
        var preview = TIFFStructure(byteOrder: .littleEndian)
        preview.ifd0.set(tagID: Tag.make, value: .ascii("Apple"))
        preview.ifd0.set(tagID: Tag.model, value: .ascii("iPhone"))
        try preview.setGPSCoordinates(latitude: 37.3, longitude: -122.0)
        var exif = TIFFSerializer.serialize(preview)
        let make = exif.range(of: Data([0x0F, 0x01, 0x02, 0x00]))!
        let gps = exif.range(of: Data([0x25, 0x88, 0x04, 0x00]))!
        exif.replaceSubrange(make.lowerBound..<make.lowerBound + 12, with: exif[gps.lowerBound..<gps.lowerBound + 12])
        var data = buildJPEG(exif: exif)
        let before = data.count
        JPEGContainer.removeEmbeddedGPS(in: &data)
        XCTAssertEqual(data.count, before)
        XCTAssertThrowsError(try JPEGContainer.readEXIF(from: data))
    }

    /// Chained SOI/APPn segments are walked once, not once per SOI
    func testPreviewGPSScanIsLinear() {
        var data = Data([0xFF, 0xD8])
        for _ in 0..<100_000 { data.append(contentsOf: [0xFF, 0xE0, 0x00, 0x04, 0xFF, 0xD8]) }
        let start = Date()
        JPEGContainer.removeEmbeddedGPS(in: &data)
        XCTAssertLessThan(Date().timeIntervalSince(start), 2)
    }

    func testPreviewGPSRemovalSurvivesMalformedSegments() throws {
        for tail: [UInt8] in [[0xFF, 0xE1, 0x00, 0x00, 0x45, 0x78, 0x69, 0x66, 0x00, 0x00],
                              [0xFF, 0xE1, 0x00, 0x09, 0x45, 0x78, 0x69, 0x66, 0x00, 0x00, 0x49, 0x49],
                              [0xFF, 0xE1, 0xFF, 0xFF, 0x45, 0x78, 0x69, 0x66, 0x00, 0x00, 0x49, 0x49, 0x2A, 0x00],
                              [0xFF, 0xE0, 0x00, 0x01, 0xFF, 0xE1]] {
            let bytes = [0xFF, 0xD8] + tail
            var data = Data(bytes)
            JPEGContainer.removeEmbeddedGPS(in: &data)
            XCTAssertEqual(data, Data(bytes))
        }
    }

    func testGPSPlaceholderIsNotAPosition() {
        var structure = TIFFStructure(byteOrder: .littleEndian)
        structure.gpsIFD = IFD()
        let noFix = TagValue.rationals(Array(repeating: URational(numerator: 0xFFFF_FFFF, denominator: 1), count: 3))
        structure.gpsIFD!.set(tagID: Tag.gpsLatitudeRef, value: .ascii("N"))
        structure.gpsIFD!.set(tagID: Tag.gpsLatitude, value: noFix)
        structure.gpsIFD!.set(tagID: Tag.gpsLongitudeRef, value: .ascii("E"))
        structure.gpsIFD!.set(tagID: Tag.gpsLongitude, value: noFix)
        XCTAssertNil(structure.latitude)
        XCTAssertNil(structure.longitude)
        // A new position drops the camera's "measurement void" status, which would mark it invalid
        structure.gpsIFD!.set(tagID: 0x0009, value: .ascii("V"))
        try? structure.setGPSCoordinates(latitude: 1, longitude: 2)
        XCTAssertNil(structure.gpsIFD?.entry(for: 0x0009))
    }

    // MARK: - RW2: EXIF and GPS in the JpgFromRaw

    /// A Panasonic-style RW2: magic 0x55, a small EXIF IFD of its own, and the camera's full EXIF (with a
    /// MakerNote) and GPS IFDs in the JpgFromRaw (IFD0 0x002E), whose APP1 has `slack` bytes after its IFDs
    private func buildRW2(slack: Int = 512, jpegPrefix: Data = Data(), jpegAsBytes: Bool = false, raw: Data? = nil) throws -> Data {
        var embedded = TIFFStructure(byteOrder: .littleEndian)
        embedded.ifd0.set(tagID: Tag.make, value: .ascii("Panasonic"))
        embedded.ifd0.set(tagID: Tag.artist, value: .ascii("Camera Owner"))
        embedded.exifIFD = IFD()
        embedded.exifIFD!.set(tagID: Tag.isoSpeedRatings, value: .short(200))
        embedded.exifIFD!.set(tagID: Tag.exposureTime, value: .rational(URational(numerator: 1, denominator: 250)))
        embedded.exifIFD!.set(tagID: Tag.makerNote, value: .undefined(Data("Panasonic\0\0\0white-balance".utf8)))
        // An Interop IFD (InteropIndex R98), resolved by the serializer from this source
        var interop = TIFFStructure(byteOrder: .littleEndian)
        interop.ifd0.set(tagID: 0x0001, value: .ascii("R98"))
        embedded.sourceTIFFData = TIFFSerializer.serialize(interop)
        embedded.exifIFD!.set(tagID: Tag.interopIFDPointer, value: .long(8))
        try embedded.setGPSCoordinates(latitude: 10, longitude: 20)
        let jpeg = buildJPEG(exif: TIFFSerializer.serialize(embedded) + Data(count: slack))
        var structure = TIFFStructure(byteOrder: .littleEndian)
        structure.ifd0.set(tagID: Tag.make, value: .ascii("Panasonic"))
        let jpgFromRaw = Data([0xFF, 0xD8]) + jpegPrefix + jpeg.dropFirst(2)
        structure.ifd0.set(tagID: 0x002E, value: jpegAsBytes ? .bytes([UInt8](jpgFromRaw)) : .undefined(jpgFromRaw))
        structure.ifd0.set(tagID: 0x0017, value: .short(200)) // Panasonic's own ISO
        if raw != nil { structure.ifd0.set(tagID: 0x0118, value: .long(1)) } // RawDataOffset, set below
        structure.exifIFD = IFD()
        structure.exifIFD!.set(tagID: Tag.isoSpeedRatings, value: .short(200))
        var data = TIFFSerializer.serialize(structure)
        data[2] = 0x55
        if let raw {
            setRawDataOffset(data.count, in: &data)
            data += raw
        }
        return data
    }

    private func setRawDataOffset(_ offset: Int, in rw2: inout Data) {
        let entry = rw2.range(of: Data([0x18, 0x01, 0x04, 0x00, 0x01, 0, 0, 0]))!
        rw2.replaceSubrange(entry.upperBound..<entry.upperBound + 4, with: withUnsafeBytes(of: UInt32(offset).littleEndian) { Data($0) })
    }

    private func jpgFromRawEXIF(in rw2: Data) throws -> TIFFStructure {
        switch try EXIFKit.read(from: rw2, format: .rw2).ifd0.value(for: 0x002E) {
        case .undefined(let jpeg)?: return try JPEGContainer.readEXIF(from: jpeg)
        case .bytes(let jpeg)?: return try JPEGContainer.readEXIF(from: Data(jpeg))
        default: throw EXIFError.tagNotFound(0x002E)
        }
    }

    func testRW2ReadsAndWritesJpgFromRawEXIF() throws {
        let rw2 = try buildRW2()
        var structure = try EXIFKit.read(from: rw2)
        XCTAssertEqual(structure.exifIFD?.value(for: Tag.exposureTime), .rational(URational(numerator: 1, denominator: 250)))
        XCTAssertNotNil(structure.exifIFD?.entry(for: Tag.makerNote))
        XCTAssertEqual(structure.latitude ?? 0, 10, accuracy: 1e-6)
        XCTAssertNil(structure.exifIFD?.entry(for: 0xA005)) // it would resolve against the RW2

        try structure.setGPSCoordinates(latitude: 30, longitude: 40)
        structure.exifIFD!.set(tagID: Tag.isoSpeedRatings, value: .short(400))
        let written = try EXIFKit.write(structure, to: rw2)
        XCTAssertEqual(written.count, rw2.count) // the JPEG's slack took the growth: nothing moved
        let reread = try EXIFKit.read(from: written)
        XCTAssertEqual(reread.latitude ?? 0, 30, accuracy: 1e-6)
        XCTAssertEqual(reread.iso, 400)
        XCTAssertEqual(try jpgFromRawEXIF(in: written).exifIFD?.value(for: Tag.makerNote),
                       structure.exifIFD?.value(for: Tag.makerNote))
        XCTAssertNotNil(try jpgFromRawEXIF(in: written).exifIFD?.entry(for: 0xA005)) // the JPEG keeps its own
        // The RW2's own EXIF IFD follows the edit for the tags it has
        let own = try TIFFParser.parse(written, magic: [0x0055])
        XCTAssertEqual(own.iso, 400)
        XCTAssertEqual(own.ifd0.value(for: 0x0017), .short(400))
        XCTAssertNil(own.exifIFD?.entry(for: Tag.exposureTime))

        // Descriptive IFD0 tags live in the JpgFromRaw's IFD0, where readers look for them
        XCTAssertEqual(structure.ifd0.value(for: Tag.artist)?.stringValue, "Camera Owner")
        structure.ifd0.set(tagID: Tag.artist, value: .ascii("New Owner"))
        let artist = try EXIFKit.write(structure, to: rw2)
        XCTAssertEqual(artist.count, rw2.count)
        XCTAssertEqual(try jpgFromRawEXIF(in: artist).ifd0.value(for: Tag.artist)?.stringValue, "New Owner")
        XCTAssertNil(try TIFFParser.parse(artist, magic: [0x0055]).ifd0.entry(for: Tag.artist))
        XCTAssertEqual(try EXIFKit.read(from: artist).ifd0.value(for: Tag.artist)?.stringValue, "New Owner")
        structure.ifd0.set(tagID: Tag.artist, value: .ascii("Camera Owner"))

        structure.gpsIFD = nil
        let removed = try EXIFKit.write(structure, to: rw2)
        XCTAssertNil(try EXIFKit.read(from: removed).gpsIFD)
        XCTAssertNil(try jpgFromRawEXIF(in: removed).gpsIFD)

        // No change to the EXIF/GPS IFDs: the JpgFromRaw stays byte for byte
        XCTAssertEqual(try EXIFKit.write(EXIFKit.read(from: rw2), to: rw2), rw2)
    }

    /// exiftool repacks the JpgFromRaw's APP1 tight: an edit that grows moves the JPEG to the end of the file
    func testRW2WithoutSlackRelocatesJpgFromRaw() throws {
        let rw2 = try buildRW2(slack: 0)
        var structure = try EXIFKit.read(from: rw2)
        structure.exifIFD!.set(tagID: Tag.userComment, value: .undefined(Data(count: 8) + Data(repeating: 0x41, count: 300)))
        let written = try EXIFKit.write(structure, to: rw2)
        XCTAssertGreaterThan(written.count, rw2.count)
        XCTAssertEqual(try EXIFKit.read(from: written).exifIFD?.value(for: Tag.userComment)?.count, 308)
        XCTAssertEqual(try jpgFromRawEXIF(in: written).exifIFD?.value(for: Tag.makerNote),
                       structure.exifIFD?.value(for: Tag.makerNote))
    }

    func testRW2GrowingJpgFromRawStoredAsBytesRelocates() throws {
        let rw2 = try buildRW2(slack: 0, jpegAsBytes: true)
        var structure = try EXIFKit.read(from: rw2)
        structure.exifIFD!.set(tagID: Tag.userComment, value: .undefined(Data(count: 8) + Data(repeating: 0x41, count: 300)))
        let written = try EXIFKit.write(structure, to: rw2)
        XCTAssertEqual(try EXIFKit.read(from: written).exifIFD?.value(for: Tag.userComment)?.count, 308)
        XCTAssertNotNil(try jpgFromRawEXIF(in: written).exifIFD?.entry(for: Tag.makerNote))
    }

    /// A JpgFromRaw whose bytes reach the raw data isn't moved: moving zeroes its old bytes
    func testRW2JpgFromRawOverlappingRawDataIsNotRelocated() throws {
        var rw2 = try buildRW2(slack: 0, raw: Data(repeating: 0xAB, count: 64))
        // RawDataOffset inside the JPEG (a bad JpgFromRaw count)
        setRawDataOffset(rw2.range(of: Data([0xFF, 0xD8, 0xFF]))!.lowerBound + 100, in: &rw2)
        var structure = try EXIFKit.read(from: rw2)
        structure.exifIFD!.set(tagID: Tag.userComment, value: .undefined(Data(count: 8) + Data(repeating: 0x41, count: 300)))
        XCTAssertThrowsError(try EXIFKit.write(structure, to: rw2))
    }

    /// A relocated JpgFromRaw sits after the raw data: later growing edits relocate it again
    func testRW2RelocatesAgainAfterRelocation() throws {
        let raw = Data(repeating: 0xAB, count: 4096)
        let rw2 = try buildRW2(slack: 0, raw: raw)
        var structure = try EXIFKit.read(from: rw2)
        structure.exifIFD!.set(tagID: Tag.userComment, value: .undefined(Data(count: 8) + Data(repeating: 0x41, count: 300)))
        let once = try EXIFKit.write(structure, to: rw2)
        var again = try EXIFKit.read(from: once)
        again.exifIFD!.set(tagID: Tag.userComment, value: .undefined(Data(count: 8) + Data(repeating: 0x42, count: 600)))
        let twice = try EXIFKit.write(again, to: once)
        XCTAssertEqual(try EXIFKit.read(from: twice).exifIFD?.value(for: Tag.userComment)?.count, 608)
        XCTAssertNotNil(twice.range(of: raw))
        // What the first write appended after the raw data is still zeroed, and strip still works there
        XCTAssertNil(twice.range(of: Data(repeating: 0x41, count: 300)))
        XCTAssertNoThrow(try EXIFKit.strip(from: twice))
    }

    /// One damaged byte makes the EXIF IFD claim raw data as a value: a write or strip that would zero it throws
    func testRW2WithDamagedIFDKeepsItsRawData() throws {
        let raw = Data(repeating: 0xAB, count: 4096)
        var rw2 = try buildRW2(raw: raw)
        let start = rw2.count - raw.count
        // The RW2's own EXIF IFD holds one entry, ISO. As a 200-byte ASCII string its value lies in the raw data
        let own = try TIFFParser.parse(rw2, magic: [0x0055])
        let entry = Int(own.ifd0.value(for: Tag.exifIFDPointer)!.uint32Value!) + 2
        var bytes = ByteWriter(byteOrder: .littleEndian)
        bytes.writeUInt16(Tag.dateTimeOriginal); bytes.writeUInt16(2); bytes.writeUInt32(200); bytes.writeUInt32(UInt32(start + 1000))
        rw2.replaceSubrange(entry..<entry + 12, with: bytes.data)

        let structure = try EXIFKit.read(from: rw2)
        XCTAssertEqual(try EXIFKit.write(structure, to: rw2), rw2) // nothing to zero: still a no-op
        var edited = structure
        edited.exifIFD!.set(tagID: Tag.dateTimeOriginal, value: .ascii("2024:01:01 00:00:00"))
        XCTAssertThrowsError(try EXIFKit.write(edited, to: rw2))
        XCTAssertThrowsError(try EXIFKit.strip(from: rw2))
        // An edit that leaves that value alone still goes through, raw data intact
        var gps = structure
        try gps.setGPSCoordinates(latitude: 1, longitude: 2)
        XCTAssertEqual(try EXIFKit.write(gps, to: rw2).suffix(raw.count), raw)
    }

    /// A damaged EXIF pointer into the raw data, at bytes that nearly parse as an IFD: still raw data
    func testRW2PointerIntoRawDataIsNotTrusted() throws {
        func entry(_ tag: UInt16, _ type: UInt16) -> [UInt16] { [tag, type, 20, 0, 0x1000, 0] } // 20 bytes at 0x1000
        for entries in [entry(0xA431, 2) + entry(0x9003, 2), entry(0x9003, 2) + entry(0xA431, 0x99)] { // tags descending; bad type
            var table = ByteWriter(byteOrder: .littleEndian)
            table.writeUInt16(2)
            entries.forEach { table.writeUInt16($0) }
            table.writeUInt32(0)
            var rw2 = try buildRW2(raw: Data(repeating: 0xAB, count: 1000) + table.data + Data(repeating: 0xAB, count: 8000))
            let pointer = rw2.range(of: Data([0x69, 0x87, 0x04, 0x00, 0x01, 0, 0, 0]))!.upperBound
            let target = UInt32(rw2.count - 8000 - table.data.count)
            rw2.replaceSubrange(pointer..<pointer + 4, with: withUnsafeBytes(of: target.littleEndian) { Data($0) })
            XCTAssertThrowsError(try EXIFKit.strip(from: rw2))
        }
    }

    /// Older versions left dead bytes between the IFDs they appended after the raw data: those aren't raw data
    func testRW2WithDeadBytesAfterRawDataCanBeStripped() throws {
        let raw = Data(repeating: 0xAB, count: 4096)
        var rw2 = try buildRW2(raw: raw)
        let own = try TIFFParser.parse(rw2, magic: [0x0055])
        let pointer = rw2.range(of: Data([0x69, 0x87, 0x04, 0x00, 0x01, 0, 0, 0]))!.upperBound
        let exif = Int(own.ifd0.value(for: Tag.exifIFDPointer)!.uint32Value!)
        let moved = rw2.count
        rw2 += rw2[exif..<exif + 18] + Data(repeating: 0xCD, count: 50) // the EXIF IFD (one entry), then dead bytes
        rw2.replaceSubrange(pointer..<pointer + 4, with: withUnsafeBytes(of: UInt32(moved).littleEndian) { Data($0) })
        var structure = try EXIFKit.read(from: rw2)
        structure.exifIFD!.set(tagID: Tag.isoSpeedRatings, value: .short(400))
        let written = try EXIFKit.write(structure, to: rw2)
        XCTAssertEqual(try TIFFParser.parse(written, magic: [0x0055]).iso, 400)
        // ...and dead copies of the JpgFromRaw, whose EXIF strip blanks
        var dead = TIFFStructure(byteOrder: .littleEndian)
        dead.ifd0.set(tagID: Tag.artist, value: .ascii("Dead Copy"))
        rw2.insert(contentsOf: buildJPEG(exif: TIFFSerializer.serialize(dead)), at: moved)
        rw2.replaceSubrange(pointer..<pointer + 4, with: withUnsafeBytes(of: UInt32(rw2.count - 68).littleEndian) { Data($0) })
        let stripped = try EXIFKit.strip(from: rw2)
        XCTAssertNotNil(stripped.range(of: raw))
        XCTAssertNil(stripped.range(of: Data("Dead Copy".utf8)))
    }

    /// A descriptive tag in both IFD0s is edited and removed in both; XMP stays in the RW2's own IFD0
    func testRW2TagsInBothIFD0sAndXMP() throws {
        let rw2 = try buildRW2()
        var structure = try EXIFKit.read(from: rw2)
        structure.ifd0.set(tagID: Tag.artist, value: .ascii("Both Copies"))
        // Put Artist into the RW2's own IFD0 too, as GH6 bodies do
        var both = try TIFFParser.parse(rw2, magic: [0x0055])
        both.ifd0.set(tagID: Tag.artist, value: .ascii("Camera Owner"))
        let twoCopies = try TIFFFileContainer.writeEXIFInternal(both, to: rw2, originalStructure: TIFFParser.parse(rw2, magic: [0x0055]))
        let edited = try EXIFKit.write(structure, to: twoCopies)
        XCTAssertEqual(try jpgFromRawEXIF(in: edited).ifd0.value(for: Tag.artist)?.stringValue, "Both Copies")
        XCTAssertEqual(try TIFFParser.parse(edited, magic: [0x0055]).ifd0.value(for: Tag.artist)?.stringValue, "Both Copies")
        structure.ifd0.remove(tagID: Tag.artist)
        let removed = try EXIFKit.write(structure, to: twoCopies)
        XCTAssertNil(try EXIFKit.read(from: removed).ifd0.entry(for: Tag.artist))
        XCTAssertNil(try jpgFromRawEXIF(in: removed).ifd0.entry(for: Tag.artist))

        var xmp = try EXIFKit.read(from: rw2)
        xmp.ifd0.set(tagID: Tag.xmp, value: .undefined(Data("<x:xmpmeta/>".utf8)))
        let withXMP = try EXIFKit.write(xmp, to: rw2)
        XCTAssertNotNil(try TIFFParser.parse(withXMP, magic: [0x0055]).ifd0.entry(for: Tag.xmp))
        XCTAssertNil(try jpgFromRawEXIF(in: withXMP).ifd0.entry(for: Tag.xmp))
    }

    func testRW2ISORemovalRemovesPanasonicISO() throws {
        let rw2 = try buildRW2()
        var structure = try EXIFKit.read(from: rw2)
        structure.exifIFD!.remove(tagID: Tag.isoSpeedRatings)
        XCTAssertNil(try TIFFParser.parse(EXIFKit.write(structure, to: rw2), magic: [0x0055]).ifd0.entry(for: 0x0017))
    }

    func testRW2FallsBackOnMalformedJpgFromRaw() throws {
        // A zero-length segment before the APP1: the JpgFromRaw can't be walked, so the RW2's own EXIF is used
        let rw2 = try buildRW2(jpegPrefix: Data([0xFF, 0xE0, 0x00, 0x00]))
        let structure = try EXIFKit.read(from: rw2)
        XCTAssertEqual(structure.iso, 200)
        XCTAssertNil(structure.exifIFD?.entry(for: Tag.exposureTime))
    }

    func testForeignStructureIntoRW2KeepsItsMakeAndMakerNote() throws {
        let rw2 = try buildRW2()
        var foreign = TIFFStructure(byteOrder: .bigEndian)
        foreign.ifd0.set(tagID: Tag.make, value: .ascii("Canon"))
        foreign.ifd0.set(tagID: Tag.artist, value: .ascii("new-owner"))
        let reread = try EXIFKit.read(from: EXIFKit.write(foreign, to: rw2))
        XCTAssertEqual(reread.make, "Panasonic")
        XCTAssertEqual(reread.ifd0.value(for: Tag.artist)?.stringValue, "new-owner")
        XCTAssertNotNil(reread.exifIFD?.entry(for: Tag.makerNote))
        XCTAssertNil(reread.gpsIFD)
    }

    // MARK: - RAF raw-data header

    /// A minimal RAF: header, a preview JPEG whose EXIF has `artist` and a body serial, and a raw-data header
    /// with a dimensions record (0x100) and record 0xC000 holding `record`
    private func buildRAF(record: Data, artist: String = "Exif Artist") -> Data {
        var exif = TIFFStructure(byteOrder: .bigEndian)
        exif.ifd0.set(tagID: Tag.artist, value: .ascii(artist))
        exif.exifIFD = IFD()
        exif.exifIFD!.set(tagID: 0xA431, value: .ascii("BODY1234"))
        let jpeg = buildJPEG(exif: TIFFSerializer.serialize(exif))
        var header = ByteWriter(byteOrder: .bigEndian)
        header.writeUInt32(2)
        header.writeUInt16(0x100); header.writeUInt16(4); header.writeUInt32(0x0FA0_0BB8)
        header.writeUInt16(0xC000); header.writeUInt16(UInt16(record.count)); header.writeBytes(record)
        let headerSize = 160
        var offsets = ByteWriter(byteOrder: .bigEndian)
        for value in [headerSize, jpeg.count, headerSize + jpeg.count, header.data.count, headerSize + jpeg.count + header.data.count, 16] {
            offsets.writeUInt32(UInt32(value))
        }
        var raf = Data("FUJIFILMCCD-RAW ".utf8) + Data(count: 84 - 16) + offsets.data
        raf += Data(count: headerSize - raf.count)
        return raf + jpeg + header.data + Data(repeating: 0x55, count: 16)
    }

    func testRAFStripScrubsRawDataHeader() throws {
        func text(_ s: String) -> Data { Data(s.utf8) }
        let parts: [Data] = [
            text("WRTS"), Data([1, 2, 3, 0x64, 0]), text("WRNE"),
            text("DCTS"), Data([0, 0x64, 0, 0x23, 0, 0x38, 0x27, 0, 0]), text("DSCF"), Data([0, 0, 0]), text("Changed Artist"), Data(count: 8), text("DCNE"),
            text("RDTS"), Data([1]), text("2024:05:06 07:08:09"), Data([0, 2]), text("+09:00"), Data([0, 3]),
            text("BODY1234"), Data([0, 4]), text("Exif Artist"), Data([0]), text("RDNE"),
        ]
        let record = parts.reduce(Data(), +)
        let raf = buildRAF(record: record)
        let stripped = try EXIFKit.strip(from: raf)

        for leak in ["Changed Artist", "2024:05:06", "+09:00", "BODY1234", "Exif Artist", "DSCF"] {
            XCTAssertNil(stripped.range(of: text(leak)), leak)
        }
        // Single bytes in DC are binary settings; markers, the WR section and other records stay
        for kept in [Data([0, 0x64, 0, 0x23, 0, 0x38, 0x27, 0, 0]), Data([1, 2, 3, 0x64, 0]), text("DCTS"), text("RDNE"),
                     Data([0x01, 0x00, 0x00, 0x04, 0x0F, 0xA0, 0x0B, 0xB8])] {
            XCTAssertNotNil(stripped.range(of: kept), "\(Array(kept))")
        }
        XCTAssertEqual(stripped.count, raf.count)

        // A header length past EOF (truncated file): scrubbed as far as the file goes
        var truncated = raf
        truncated.replaceSubrange(96..<100, with: [0x7F, 0xFF, 0xFF, 0xFF])
        RAFContainer.scrubRawDataHeader(in: &truncated, values: ["BODY1234"])
        let header = Int(raf[92]) << 24 | Int(raf[93]) << 16 | Int(raf[94]) << 8 | Int(raf[95])
        for leak in ["Changed Artist", "2024:05:06", "BODY1234"] {
            XCTAssertNil(truncated.range(of: text(leak), in: header..<truncated.endIndex), leak)
        }
        // Cut inside the DC section (no DCNE): its text is still scrubbed
        var cut = raf.prefix(upTo: raf.range(of: text("DCNE"))!.lowerBound)
        cut.replaceSubrange(96..<100, with: [0x7F, 0xFF, 0xFF, 0xFF])
        RAFContainer.scrubRawDataHeader(in: &cut, values: [])
        XCTAssertNil(cut.range(of: text("Changed Artist"), in: header..<cut.endIndex))
    }

    func testRAFRawDataHeaderScrubSurvivesMalformedHeaders() {
        let raf = buildRAF(record: Data("DCTS\0ab\0DCNE".utf8))
        // Header fields at 92/96: offset past EOF, length past EOF, length shorter than the records
        for patch: (at: Int, bytes: [UInt8]) in [(92, [0xFF, 0xFF, 0xFF, 0xF0]), (96, [0xFF, 0xFF, 0xFF, 0xFF]), (96, [0, 0, 0, 2])] {
            var data = raf
            data.replaceSubrange(patch.at..<patch.at + 4, with: patch.bytes)
            RAFContainer.scrubRawDataHeader(in: &data, values: ["abcd"])
        }
        var data = raf
        // A record count and record size far past the header's end
        let headerOffset = Int(raf[92]) << 24 | Int(raf[93]) << 16 | Int(raf[94]) << 8 | Int(raf[95])
        data.replaceSubrange(headerOffset..<headerOffset + 4, with: [0xFF, 0xFF, 0xFF, 0xFF])
        data.replaceSubrange(headerOffset + 14..<headerOffset + 16, with: [0xFF, 0xFF])
        RAFContainer.scrubRawDataHeader(in: &data, values: [])
        XCTAssertNotNil(data.range(of: Data("FUJIFILMCCD-RAW ".utf8)))
    }

    // MARK: - Damaged metadata must not cost image data

    private enum ImagePlace: CaseIterable { case ifd0Strip, subIFDTile, thirdIFDJPEG, chainedSubIFDStrip }
    private enum Damage { case none, exif, thirdIFD }

    /// IFD0 (EXIF IFD, SubIFD) → IFD1 (SubIFD) → IFD2, then 4096 bytes of image recorded in `place`. The damaged IFD
    /// has an ASCII entry whose 200-byte value lies in the image.
    private func buildTIFF(imageIn place: ImagePlace, damage: Damage, magic: UInt16 = 42) -> Data {
        let byteOrder = ByteOrder.littleEndian
        let image = Data(repeating: 0xAB, count: 4096)
        func build(imageAt start: Int, offsets: [Int]) -> [Data] {
            var ifds = Array(repeating: IFD(), count: 6) // IFD0, IFD1, IFD2, EXIF, SubIFD of IFD0, SubIFD of IFD1
            for i in ifds.indices { ifds[i].set(tagID: 0x0100, value: .long(640)) }
            ifds[0].set(tagID: Tag.artist, value: .ascii("Jane Photographer"))
            ifds[0].set(tagID: Tag.exifIFDPointer, value: .long(UInt32(offsets[3])))
            ifds[0].set(tagID: 0x014A, value: .long(UInt32(offsets[4])))
            ifds[1].set(tagID: 0x014A, value: .long(UInt32(offsets[5])))
            ifds[0].nextIFDOffset = UInt32(offsets[1])
            ifds[1].nextIFDOffset = UInt32(offsets[2])
            let (index, tags): (Int, (UInt16, UInt16)) = switch place {
            case .ifd0Strip: (0, (0x0111, 0x0117))
            case .subIFDTile: (4, (0x0144, 0x0145))
            case .thirdIFDJPEG: (2, (0x0201, 0x0202))
            case .chainedSubIFDStrip: (5, (0x0111, 0x0117))
            }
            ifds[index].set(tagID: tags.0, value: .long(UInt32(start)))
            ifds[index].set(tagID: tags.1, value: .long(UInt32(image.count)))
            ifds[3].set(tagID: Tag.dateTimeOriginal, value: damage == .exif ? .long(0xDEAD_BEEF) : .ascii("2024:01:01 00:00:00"))
            ifds[2].set(tagID: Tag.artist, value: damage == .thirdIFD ? .long(0xDEAD_BEEF) : .ascii("page3-owner"))
            return ifds.enumerated().map { IFDWriter.writeIFD($1, baseOffset: UInt32(offsets[$0]), byteOrder: byteOrder) }
        }
        var offsets = [8]
        for block in build(imageAt: 0, offsets: Array(repeating: 0, count: 6)) { offsets.append(offsets.last! + block.count) }
        var writer = ByteWriter(byteOrder: byteOrder)
        writer.writeBytes([0x49, 0x49]); writer.writeUInt16(magic); writer.writeUInt32(8)
        build(imageAt: offsets[6], offsets: offsets).forEach { writer.writeBytes($0) }
        var data = writer.data + image
        if let marker = data.range(of: Data([4, 0, 1, 0, 0, 0, 0xEF, 0xBE, 0xAD, 0xDE])) { // the damaged entry, after its tag
            var entry = ByteWriter(byteOrder: byteOrder)
            entry.writeUInt16(2); entry.writeUInt32(200); entry.writeUInt32(UInt32(offsets[6] + 1000))
            data.replaceSubrange(marker, with: entry.data)
        }
        return data
    }

    func testDamagedIFDKeepsImageData() throws {
        for place in ImagePlace.allCases {
            for (format, magic) in [(ImageFormat.tiff, UInt16(42)), (.nef, 42), (.orf, 0x4F52)] {
                let label = "\(place) \(format)"
                func image(_ data: Data, in original: Data) -> Data { data.dropFirst(original.count - 4096).prefix(4096) }
                func dated(_ data: Data) throws -> Data { // replaces the EXIF IFD's date, and grows the file
                    var structure = try EXIFKit.read(from: data, format: format)
                    structure.exifIFD!.set(tagID: Tag.dateTimeOriginal, value: .ascii("2025:02:02 00:00:00 and more"))
                    return try EXIFKit.write(structure, to: data, format: format)
                }

                let healthy = buildTIFF(imageIn: place, damage: .none, magic: magic)
                XCTAssertEqual(try image(dated(healthy), in: healthy), healthy.suffix(4096), label)
                XCTAssertEqual(try image(EXIFKit.strip(from: healthy, format: format), in: healthy), healthy.suffix(4096), label)

                let damaged = buildTIFF(imageIn: place, damage: .exif, magic: magic)
                XCTAssertThrowsError(try dated(damaged), label)
                XCTAssertThrowsError(try EXIFKit.strip(from: damaged, format: format), label)
                // Edits that leave the damaged value alone go through
                var structure = try EXIFKit.read(from: damaged, format: format)
                XCTAssertEqual(try EXIFKit.write(structure, to: damaged, format: format), damaged, label)
                try structure.setGPSCoordinates(latitude: 1, longitude: 2)
                XCTAssertEqual(try image(EXIFKit.write(structure, to: damaged, format: format), in: damaged), damaged.suffix(4096), label)

                // Only strip touches the third IFD
                let page = buildTIFF(imageIn: place, damage: .thirdIFD, magic: magic)
                XCTAssertEqual(try image(dated(page), in: page), page.suffix(4096), label)
                XCTAssertThrowsError(try EXIFKit.strip(from: page, format: format), label)
            }
        }
    }

    /// A header pointing into the image data: the bytes there aren't an IFD, though they read as an empty one
    func testHeaderPointingIntoImageDataIsRefused() throws {
        var tiff = buildPixelTIFF(fill: 0)
        let start = tiff.count - (1 << 16)
        tiff.replaceSubrange(start..., with: Data(repeating: 3, count: 1 << 16)) // 771 entries of type 0x0303
        XCTAssertNoThrow(try EXIFKit.strip(from: tiff))
        tiff.replaceSubrange(4..<8, with: withUnsafeBytes(of: UInt32(start).littleEndian) { Data($0) })
        XCTAssertThrowsError(try EXIFKit.write(EXIFKit.read(from: tiff), to: tiff))
        XCTAssertThrowsError(try EXIFKit.strip(from: tiff))
    }

    /// A damaged strip range that covers the metadata itself isn't image data: edits still work
    func testStripRangeOverMetadataDoesNotBlockEdits() throws {
        var tiff = buildPixelTIFF(fill: 3) { $0.ifd0.set(tagID: Tag.orientation, value: .short(1)) }
        let entry = tiff.range(of: Data([0x11, 0x01, 4, 0, 1, 0, 0, 0]))!.upperBound
        tiff.replaceSubrange(entry..<entry + 4, with: Data(count: 4)) // the strip now starts at 0
        var structure = try EXIFKit.read(from: tiff)
        structure.ifd0.set(tagID: Tag.orientation, value: .short(6))
        XCTAssertEqual(try EXIFKit.read(from: EXIFKit.write(structure, to: tiff)).ifd0.value(for: Tag.orientation), .short(6))
    }

    func testRAFWithDamagedLengthsKeepsItsRawData() throws {
        func setField(_ at: Int, _ value: Int, in raf: inout Data) {
            raf.replaceSubrange(at..<at + 4, with: withUnsafeBytes(of: UInt32(value).bigEndian) { Data($0) })
        }
        func grown(_ raf: Data) throws -> Data {
            var structure = try EXIFKit.read(from: raf)
            structure.ifd0.set(tagID: Tag.artist, value: .ascii(String(repeating: "x", count: 300)))
            return try EXIFKit.write(structure, to: raf)
        }
        let record = Data("BODY1234".utf8)
        let raf = buildRAF(record: record)
        let jpegLength = Int(raf[90]) << 8 | Int(raf[91]), headerLength = Int(raf[99])
        XCTAssertEqual(try grown(raf).suffix(16), raf.suffix(16))
        for reach in [4, headerLength + 8] { // into the raw data's header; into the raw data
            var damaged = raf
            setField(88, jpegLength + reach, in: &damaged)
            XCTAssertThrowsError(try grown(damaged), "\(reach)")
        }

        // The scrubbed header reaches into the raw data, which happens to hold the serial number
        var damaged = Data(raf.dropLast(16)) + Data(count: 4) + record + Data(count: 4)
        XCTAssertEqual(try EXIFKit.strip(from: damaged).suffix(16), damaged.suffix(16))
        setField(96, headerLength + 16, in: &damaged)
        XCTAssertThrowsError(try EXIFKit.strip(from: damaged))
    }

    func testCR3WithDamagedBoxSizeKeepsItsImageData() throws {
        func full(_ type: String, _ values: [UInt32]) -> Data {
            var writer = ByteWriter(byteOrder: .bigEndian)
            ([0] + values).forEach { writer.writeUInt32($0) }
            return box(type, writer.data)
        }
        func track(_ offset: Int) -> Data { // one 7-byte sample
            box("trak", box("mdia", box("minf", box("stbl", full("stsz", [0, 1, 7]) + full("stsc", [1, 1, 1, 1]) + full("co64", [1, 0, UInt32(offset)])))))
        }
        var ifd0 = IFD(), exif = IFD()
        ifd0.set(tagID: Tag.make, value: .ascii("Canon"))
        exif.set(tagID: Tag.isoSpeedRatings, value: .short(100))
        let xmp = box("uuid", CR3Container.xmpUUID + Data(repeating: 0x20, count: 200))
        func build(_ offset: Int) -> Data {
            let cr3 = buildMinimalCR3(ifd0: ifd0, exif: exif, moovExtra: track(offset))
            return cr3.dropLast(15) + xmp + cr3.suffix(15) // the 15-byte mdat box
        }
        let cr3 = build(build(0).count - 7)
        XCTAssertEqual(try EXIFKit.strip(from: cr3).suffix(7), Data("RAWDATA".utf8))

        func damaged(_ type: Data, by growth: Int) -> Data { // the size field just before `type`
            var data = cr3
            let at = data.range(of: type)!.lowerBound - 4
            let size = Int(data[at + 2]) << 8 | Int(data[at + 3])
            data.replaceSubrange(at..<at + 4, with: withUnsafeBytes(of: UInt32(size + growth).bigEndian) { Data($0) })
            return data
        }
        for growth in [100, 1 << 24] { // into the track, whose tables locate the image; to the end of the file
            let data = damaged(Data("CMT2".utf8), by: growth)
            var structure = try EXIFKit.read(from: data)
            XCTAssertEqual(try EXIFKit.write(structure, to: data), data)
            structure.exifIFD!.set(tagID: Tag.userComment, value: .undefined(Data(count: 60)))
            XCTAssertThrowsError(try EXIFKit.write(structure, to: data), "\(growth)")
        }
        XCTAssertThrowsError(try EXIFKit.strip(from: damaged(Data("uuid".utf8) + CR3Container.xmpUUID, by: 12)))
    }

    func testHEIFWithDamagedItemKeepsItsImageData() throws {
        var structure = TIFFStructure(byteOrder: .bigEndian)
        structure.ifd0.set(tagID: Tag.make, value: .ascii("Apple"))
        let item = exifItem(TIFFSerializer.serialize(structure))
        let image = Data(repeating: 0xAB, count: 4096)
        /// Item 1: Exif, item 2: the image. `exifID` is the ID the Exif item is declared with, `exifOffset` where iloc puts item 1
        func build(exifID: UInt8 = 1, exifOffset: Int? = nil, imageID: Int = 2, exifLength: Int? = nil, inIdat: Bool = false, track: Bool = false, imageInIdat: Bool = false) -> Data {
            func infe(_ id: UInt8, _ type: String) -> Data { box("infe", Data([2, 0, 0, 0, 0, id, 0, 0]) + Data(type.utf8) + [0]) }
            func head(_ start: Int) -> Data {
                var iloc = ByteWriter(byteOrder: .bigEndian)
                iloc.writeBytes([imageInIdat ? 1 : 0, 0, 0, 0, 0x44, 0, 0, 2])
                let imageStart = start + (inIdat ? 0 : item.count)
                let exifStart = exifOffset ?? (inIdat ? start - 8 - moov(start).count - item.count : start)
                for (id, offset, length) in [(1, exifStart, exifLength ?? item.count), (imageID, imageStart, track ? 0 : image.count)] {
                    let relative = imageInIdat && id == 2
                    iloc.writeUInt16(UInt16(id))
                    if imageInIdat { iloc.writeUInt16(relative ? 1 : 0) } // construction method: 1 = offset into idat
                    iloc.writeUInt16(0); iloc.writeUInt16(1)
                    iloc.writeUInt32(UInt32(relative ? 0 : max(offset, 0))); iloc.writeUInt32(UInt32(length)) // negative while only measuring
                }
                return box("ftyp", Data("heic".utf8) + Data(count: 4) + Data("mif1heic".utf8))
                    + box("meta", Data(count: 4) + box("iinf", Data([0, 0, 0, 0, 0, 2]) + infe(exifID, "Exif") + infe(2, "hvc1")) + box("iloc", iloc.data) + (inIdat ? box("idat", item) : Data()) + (imageInIdat ? box("idat", image) : Data()))
                    + moov(start)
            }
            func moov(_ start: Int) -> Data { // the image as a track's only sample
                func full(_ type: String, _ values: [UInt32]) -> Data {
                    var writer = ByteWriter(byteOrder: .bigEndian)
                    ([0] + values).forEach { writer.writeUInt32($0) }
                    return box(type, writer.data)
                }
                let tables = full("stsz", [UInt32(image.count), 1]) + full("stsc", [1, 1, 1, 1]) + full("stco", [1, UInt32(start + item.count)])
                return track ? box("moov", box("trak", box("mdia", box("minf", box("stbl", tables))))) : Data()
            }
            return head(head(0).count + 8) + box("mdat", (inIdat ? Data() : item) + image)
        }
        func writes(_ heif: Data) -> [() throws -> Data] {
            var longer = structure
            longer.ifd0.set(tagID: Tag.model, value: .ascii(String(repeating: "x", count: 300)))
            return [{ try EXIFKit.write(structure, to: heif) }, { try EXIFKit.write(longer, to: heif) }, { try EXIFKit.strip(from: heif) }]
        }
        let healthy = build()
        for heif in [healthy, build(inIdat: true), build(track: true)] {
            for write in writes(heif) { XCTAssertEqual(try write()[(heif.count - image.count)..<heif.count], image) }
        }
        let gridInIdat = build(imageInIdat: true)
        XCTAssertNotNil(try EXIFKit.strip(from: gridInIdat).range(of: Data("idat".utf8) + image))
        let idat = try XCTUnwrap(gridInIdat.range(of: Data("idat".utf8))).upperBound
        // iloc places the Exif item in the image (in mdat or idat), or in the meta box; its entry has the image's ID; the image's iloc
        // entry has the Exif item's ID; the Exif item reaches into a track's sample
        for damaged in [build(exifOffset: healthy.count - 2000), build(exifOffset: idat, imageInIdat: true), build(exifOffset: 40), build(exifID: 2), build(imageID: 1),
                        build(exifLength: item.count + 1000, track: true)] {
            for (i, write) in writes(damaged).enumerated() {
                if i == 0, let same = try? write() { XCTAssertEqual(same, damaged) } else { XCTAssertThrowsError(try write(), "\(i)") }
            }
        }
    }

    /// The image bytes survive, but not the entry or IFD that locates them
    func testDamageThatHidesTheImageIsRefused() throws {
        func patch(_ data: Data, _ find: [UInt8], _ replacement: [UInt8]) throws -> Data {
            var data = data
            data.replaceSubrange(try XCTUnwrap(data.range(of: Data(find))), with: replacement)
            return data
        }
        // SubIFDs entry with an unknown type (decoders ignore it): a rewritten IFD0 would lose the entry
        let tile = buildTIFF(imageIn: .subIFDTile, damage: .none)
        let type = try patch(tile, [0x4A, 0x01, 4, 0], [0x4A, 0x01, 0x84, 0])
        XCTAssertThrowsError(try EXIFKit.write(EXIFKit.read(from: type), to: type))
        XCTAssertThrowsError(try EXIFKit.strip(from: type))
        // IFD0's Artist claims 256 bytes more, over the IFDs after it
        for place in [ImagePlace.subIFDTile, .thirdIFDJPEG, .chainedSubIFDStrip] {
            let healthy = buildTIFF(imageIn: place, damage: .none)
            let count = try patch(healthy, [0x3B, 0x01, 2, 0, 18, 0], [0x3B, 0x01, 2, 0, 18, 1])
            XCTAssertThrowsError(try EXIFKit.strip(from: count), "\(place)")
        }
        // An Artist whose value lies in the file's header: all of it, or IFD0's offset
        for offset in [UInt32(0), 4] {
            var header = buildPixelTIFF(fill: 3) { $0.ifd0.set(tagID: Tag.artist, value: .long(offset)) }
            header = try patch(header, [0x3B, 0x01, 4, 0, 1, 0], [0x3B, 0x01, 2, 0, 5, 0])
            XCTAssertThrowsError(try EXIFKit.strip(from: header), "\(offset)")
            var structure = try EXIFKit.read(from: header)
            structure.ifd0.set(tagID: Tag.artist, value: .ascii("Someone Else"))
            XCTAssertThrowsError(try EXIFKit.write(structure, to: header), "\(offset)")
        }
        // Big-endian: IFD0's offset starts with a zero, so only the byte order mark and magic number are lost
        var big = TIFFStructure(byteOrder: .bigEndian)
        big.ifd0.set(tagID: Tag.artist, value: .long(0))
        var bigTIFF = try patch(TIFFSerializer.serialize(big), [0x01, 0x3B, 0, 4, 0, 0, 0, 1], [0x01, 0x3B, 0, 2, 0, 0, 0, 5])
        big = try EXIFKit.read(from: bigTIFF)
        big.ifd0.set(tagID: Tag.artist, value: .ascii("Someone Else"))
        XCTAssertThrowsError(try EXIFKit.write(big, to: bigTIFF))
        // The third IFD's Artist lies on the second's link to it
        bigTIFF = buildTIFF(imageIn: .ifd0Strip, damage: .none)
        let ifd1 = Int(try EXIFKit.read(from: bigTIFF).ifd0.nextIFDOffset)
        let link = try patch(bigTIFF, [0x3B, 0x01, 2, 0, 12, 0, 0, 0], [0x3B, 0x01, 2, 0, 5, 0, 0, 0])
        let value = try XCTUnwrap(link.range(of: Data([0x3B, 0x01, 2, 0, 5, 0, 0, 0]))).upperBound
        bigTIFF = link
        bigTIFF.replaceSubrange(value..<value + 4, with: withUnsafeBytes(of: UInt32(ifd1 + 2 + 2 * 12 - 1).littleEndian) { Data($0) })
        XCTAssertThrowsError(try EXIFKit.strip(from: bigTIFF))
        // A value that uses up the reader's budget, so StripOffsets itself isn't read
        var tiff = buildPixelTIFF(fill: 3) {
            $0.ifd0.set(tagID: Tag.imageDescription, value: .ascii("description"))
            $0.ifd0.set(tagID: Tag.stripByteCounts, value: .long(1 << 16))
        }
        let strip = try XCTUnwrap(tiff.range(of: Data([0x11, 0x01, 4, 0, 1, 0, 0, 0])))
        let start = tiff[strip.upperBound..<strip.upperBound + 4]
        let table = (0..<64).reduce(into: Data()) { list, _ in list += start }, counts = (0..<64).reduce(into: Data()) { list, _ in list += [0, 0, 1, 0] }
        for (tag, list) in [(UInt8(0x11), table), (0x17, counts)] {
            let entry = try XCTUnwrap(tiff.range(of: Data([tag, 0x01, 4, 0, 1, 0, 0, 0]))).lowerBound
            tiff.replaceSubrange(entry + 4..<entry + 12, with: [64, 0, 0, 0] + withUnsafeBytes(of: UInt32(tiff.count).littleEndian) { Data($0) })
            tiff += list
        }
        XCTAssertNoThrow(try EXIFKit.strip(from: tiff))
        let description = try XCTUnwrap(tiff.range(of: Data([0x0E, 0x01, 2, 0]))).upperBound
        let offset = (0..<4).reduce(0) { $0 | Int(tiff[description + 4 + $1]) << (8 * $1) }
        tiff.replaceSubrange(description..<description + 4, with: withUnsafeBytes(of: UInt32(tiff.count - offset).littleEndian) { Data($0) })
        XCTAssertThrowsError(try EXIFKit.strip(from: tiff))
        // The same in the third IFD, which a write doesn't replace
        for next in [8, UInt32(tiff.count)] {
            var ifd = IFD()
            ifd.set(tagID: 0x0100, value: .long(640))
            ifd.nextIFDOffset = next
            tiff.replaceSubrange(4..<8, with: withUnsafeBytes(of: UInt32(tiff.count).littleEndian) { Data($0) })
            tiff += IFDWriter.writeIFD(ifd, baseOffset: UInt32(tiff.count), byteOrder: .littleEndian)
        }
        XCTAssertThrowsError(try EXIFKit.strip(from: tiff))
    }

    /// Valid or decodable files whose layout looks unusual must stay editable
    func testUnusualTIFFsStayEditable() throws {
        func editThreeTimes(_ start: Data, _ label: String) throws {
            var data = start
            for length in [600, 700, 5] {
                var structure = try EXIFKit.read(from: data)
                structure.ifd0.set(tagID: Tag.artist, value: .ascii(String(repeating: "x", count: length)))
                data = try EXIFKit.write(structure, to: data)
                XCTAssertEqual(data.prefix(start.count).suffix(1 << 16), start.suffix(1 << 16), label)
            }
            XCTAssertEqual(try EXIFKit.strip(from: data).prefix(start.count).suffix(1 << 16), start.suffix(1 << 16), label)
        }
        // The strip's count is 400 too high, so what the first edit appends lies in its range
        var tiff = buildPixelTIFF(fill: 3) { $0.ifd0.set(tagID: Tag.artist, value: .ascii("Jane Photographer")) }
        try editThreeTimes(tiff, "exact")
        let count = try XCTUnwrap(tiff.range(of: Data([0x17, 0x01, 4, 0, 1, 0, 0, 0]))).upperBound
        tiff.replaceSubrange(count..<count + 4, with: [0x90, 0x01, 1, 0])
        try editThreeTimes(tiff, "overstated")

        // Most IFD0 entries are EXIF 3.0 UTF-8 (type 129)
        var utf8 = buildPixelTIFF(fill: 3) { for tag in UInt16(0x9C9B)...0x9C9F { $0.ifd0.set(tagID: tag, value: .ascii("abc")) } }
        for tag in UInt8(0x9B)...0x9F { utf8.replaceSubrange(try XCTUnwrap(utf8.range(of: Data([tag, 0x9C, 2, 0]))), with: [tag, 0x9C, 129, 0]) }
        XCTAssertNoThrow(try EXIFKit.strip(from: utf8))
    }

    /// Little-endian TIFF from pieces placed at fixed offsets; IFD entries are (tag, type, count, value)
    private func assemble(_ size: Int, ifds: [(at: Int, entries: [(Int, Int, Int, Int)], next: Int)], bytes: [(at: Int, Data)] = []) -> Data {
        var data = Data([0x49, 0x49, 42, 0, 8, 0, 0, 0]) + Data(count: size - 8)
        for (at, entries, next) in ifds {
            var writer = ByteWriter(byteOrder: .littleEndian)
            writer.writeUInt16(UInt16(entries.count))
            for (tag, type, count, value) in entries {
                writer.writeUInt16(UInt16(tag)); writer.writeUInt16(UInt16(type)); writer.writeUInt32(UInt32(count)); writer.writeUInt32(UInt32(value))
            }
            writer.writeUInt32(UInt32(next))
            data.replaceSubrange(at..<at + writer.data.count, with: writer.data)
        }
        for (at, piece) in bytes { data.replaceSubrange(at..<at + piece.count, with: piece) }
        return data
    }

    /// The strip's count reaches into metadata after the image: allowed, whatever kind of metadata. Damage isn't.
    func testMetadataAfterAnOverstatedStrip() throws {
        let image = Data(repeating: 0xAB, count: 1000), date = Data("2024:01:02 03:04:05\0".utf8)
        func build(counts: [Int], exif: [(Int, Int, Int, Int)], bytes: [(at: Int, Data)] = [], size: Int = 3000) -> Data {
            // Strips share the image at 200; the EXIF IFD follows it at 1200
            let list = counts.map { UInt32($0) }.reduce(into: ByteWriter(byteOrder: .littleEndian)) { $0.writeUInt32($1) }.data
            let offsets = counts.reduce(into: ByteWriter(byteOrder: .littleEndian)) { writer, _ in writer.writeUInt32(200) }.data
            let n = counts.count
            return assemble(size, ifds: [
                (8, [(0x0100, 4, 1, 10), (0x0111, 4, n, n == 1 ? 200 : 120), (0x0117, 4, n, n == 1 ? counts[0] : 140), (0x8769, 4, 1, 1200)], 0),
                (1200, exif, 0),
            ], bytes: [(200, image)] + (n == 1 ? [] : [(120, offsets), (140, list)]) + bytes)
        }
        func edit(_ tiff: Data) throws -> Data {
            var structure = try EXIFKit.read(from: tiff)
            structure.exifIFD?.set(tagID: Tag.dateTimeOriginal, value: .ascii("2025:01:02 03:04:05"))
            structure.exifIFD?.set(tagID: Tag.userComment, value: .undefined(Data(count: 300))) // the IFD moves
            return try EXIFKit.strip(from: EXIFKit.write(structure, to: tiff))
        }
        let dateEntry = (0x9003, 2, 20, 1300)
        // Two strips share the image, one count is too high
        var tiff = build(counts: [1000, 1004], exif: [dateEntry], bytes: [(1300, date)])
        XCTAssertEqual(try edit(tiff)[200..<1200], image)
        // The excess ends inside a UTF-8 (type 129) value, or the InteropIFD
        tiff = build(counts: [1140], exif: [dateEntry, (0xA437, 129, 40, 1320)], bytes: [(1300, date), (1320, Data(repeating: 0x41, count: 40))])
        XCTAssertEqual(try edit(tiff)[200..<1200], image)
        XCTAssertNil(try edit(tiff).range(of: Data(repeating: 0x41, count: 40)), "the dropped value's bytes are zeroed")
        var interop = Data([1, 0, 1, 0, 2, 0, 4, 0, 0, 0]) + Data("R98\0".utf8) + Data(count: 4)
        tiff = build(counts: [1125], exif: [dateEntry, (0xA005, 4, 1, 1320)], bytes: [(1300, date), (1320, interop)])
        XCTAssertEqual(try edit(tiff)[200..<1200], image)
        // An IFD the reader rejects (1000 entries or more) isn't metadata
        interop[0] = 0xE8; interop[1] = 3
        tiff = build(counts: [1125], exif: [dateEntry, (0xA005, 4, 1, 1320)], bytes: [(1300, date), (1320, interop)], size: 20_000)
        XCTAssertThrowsError(try edit(tiff))
        // A damaged value covers the end of the image and runs on: up to 64 KB passes for metadata after it
        tiff = build(counts: [100_000], exif: [(0x9003, 2, 150_000, 1300)], size: 200_000)
        for at in 1300..<151_300 { tiff[at] = 0x55 }
        XCTAssertThrowsError(try edit(tiff))
    }

    /// Images that overlap: all their bytes are protected, and one's excess ends where the next image starts
    func testOverlappingImagesAreProtected() throws {
        func longs(_ values: [Int]) -> Data { values.reduce(into: ByteWriter(byteOrder: .littleEndian)) { $0.writeUInt32(UInt32($1)) }.data }
        func build(offsets: [Int], counts: [Int], artist: Int) -> Data {
            assemble(2000, ifds: [(8, [(0x0100, 4, 1, 10), (0x0111, 4, 2, 100), (0x0117, 4, 2, 110), (0x013B, 2, 20, artist)], 0)],
                     bytes: [(200, Data(repeating: 0xAB, count: 1800)), (100, longs(offsets)), (110, longs(counts))])
        }
        // The damaged Artist lies in the longer strip, after the end of the shorter one
        XCTAssertThrowsError(try EXIFKit.strip(from: build(offsets: [200, 200], counts: [100, 1000], artist: 600)))
        XCTAssertThrowsError(try EXIFKit.strip(from: build(offsets: [200, 300], counts: [1000, 10], artist: 600)))
        XCTAssertNoThrow(try EXIFKit.strip(from: build(offsets: [200, 300], counts: [100, 100], artist: 600)))
        // Image, Artist, image: the first strip's count reaches into the second image
        let result = try EXIFKit.strip(from: build(offsets: [200, 620], counts: [500, 500], artist: 600))
        XCTAssertEqual(result[620..<1120], Data(repeating: 0xAB, count: 500))
        XCTAssertEqual(result[600..<620], Data(count: 20))
    }

    /// 40 pages, each strip's count reaching into the page's own Artist
    func testManyPagesWithOverstatedStrips() throws {
        let pages = 40, size = 300
        var ifds: [(at: Int, entries: [(Int, Int, Int, Int)], next: Int)] = [], bytes: [(at: Int, Data)] = []
        for i in 0..<pages {
            let at = 8 + i * size
            ifds.append((at, [(0x0100, 4, 1, 10), (0x0111, 4, 1, at + 80), (0x0117, 4, 1, 104), (0x013B, 2, 20, at + 180)], i + 1 < pages ? at + size : 0))
            bytes += [(at + 80, Data(repeating: UInt8(i + 1), count: 100)), (at + 180, Data("Jane Photographer 12".utf8))]
        }
        let tiff = assemble(8 + pages * size, ifds: ifds, bytes: bytes)
        let stripped = try EXIFKit.strip(from: tiff)
        XCTAssertNil(stripped.range(of: Data("Jane".utf8)))
        for i in 0..<pages { XCTAssertEqual(stripped[(88 + i * size)..<(188 + i * size)], Data(repeating: UInt8(i + 1), count: 100)) }
    }

    /// Pages with hundreds of EXIF pointers to one 65535-entry table, and a changed strip: the table isn't read each time
    func testCraftedPointersDoNotMultiplyWork() throws {
        let pointers = 990, page = 2 + 12 * (pointers + 2) + 4, artist = 100, table = 200 + 3 * page
        var ifds: [(at: Int, entries: [(Int, Int, Int, Int)], next: Int)] = [(8, [(0x0100, 4, 1, 10), (0x013B, 2, 40, artist)], 200)]
        for i in 0..<3 {
            let strip = [(0x0111, 4, 1, artist - 2), (0x0117, 4, 1, 60)]
            ifds.append((200 + i * page, strip + Array(repeating: (0x8769, 4, 1, table), count: pointers), i < 2 ? 200 + (i + 1) * page : 0))
        }
        let tiff = assemble(table + 2 + 65535 * 12 + 4, ifds: ifds, bytes: [(artist, Data(repeating: 0x41, count: 40)), (table, Data([0xFF, 0xFF]))])
        let start = Date()
        _ = try? EXIFKit.strip(from: tiff)
        XCTAssertLessThan(Date().timeIntervalSince(start), 5)
    }

    /// 1000 SubIFDs sharing one long strip table: refused quickly, not read 1000 times. An IFD chain back to IFD0 ends.
    func testCraftedIFDsDoNotMultiplyWork() throws {
        let count = 100_000, subIFDs = 900
        var writer = ByteWriter(byteOrder: .littleEndian)
        writer.writeBytes([0x49, 0x49]); writer.writeUInt16(42); writer.writeUInt32(8)
        let list = 8 + 2 + 2 * 12 + 4, first = list + 4 * subIFDs, table = first + 30 * subIFDs
        writer.writeUInt16(2)
        for (tag, type, n, value) in [(0x0100, 4, 1, 640), (0x014A, 4, subIFDs, list)] {
            writer.writeUInt16(UInt16(tag)); writer.writeUInt16(UInt16(type)); writer.writeUInt32(UInt32(n)); writer.writeUInt32(UInt32(value))
        }
        writer.writeUInt32(8) // the next IFD is IFD0
        for i in 0..<subIFDs { writer.writeUInt32(UInt32(first + 30 * i)) }
        for _ in 0..<subIFDs {
            writer.writeUInt16(2)
            for tag in [0x0111, 0x0117] {
                writer.writeUInt16(UInt16(tag)); writer.writeUInt16(4); writer.writeUInt32(UInt32(count)); writer.writeUInt32(UInt32(table))
            }
            writer.writeUInt32(0)
        }
        let tiff = writer.data + Data(count: 4 * count)
        let start = Date()
        XCTAssertThrowsError(try EXIFKit.write(EXIFKit.read(from: tiff), to: tiff))
        XCTAssertLessThan(Date().timeIntervalSince(start), 5)
    }

    func testRAFBlockOrderAndOffsetLimits() throws {
        func field(_ at: Int, of raf: Data) -> Int { (0..<4).reduce(0) { $0 << 8 | Int(raf[at + $1]) } }
        func set(_ at: Int, _ value: UInt32, in raf: inout Data) { raf.replaceSubrange(at..<at + 4, with: withUnsafeBytes(of: value.bigEndian) { Data($0) }) }
        let raf = buildRAF(record: Data("BODY1234".utf8) + [0])
        let (jpeg, jpegLength, header, headerLength, data) = (field(84, of: raf), field(88, of: raf), field(92, of: raf), field(96, of: raf), field(100, of: raf))
        var structure = try EXIFKit.read(from: raf)
        structure.ifd0.set(tagID: Tag.artist, value: .ascii(String(repeating: "x", count: 300)))

        // Raw data first, then its header, then the preview
        var reordered = raf.prefix(jpeg) + raf.suffix(16) + raf[header..<header + headerLength] + raf[jpeg..<jpeg + jpegLength]
        set(84, UInt32(jpeg + 16 + headerLength), in: &reordered)
        set(92, UInt32(jpeg + 16), in: &reordered)
        set(100, UInt32(jpeg), in: &reordered)
        for result in try [EXIFKit.write(structure, to: reordered), EXIFKit.strip(from: reordered)] {
            XCTAssertEqual(result[jpeg..<jpeg + 16], raf.suffix(16))
        }
        XCTAssertEqual(data, raf.count - 16)

        var overflowing = raf // moving this offset can't be stored
        set(100, .max, in: &overflowing)
        XCTAssertThrowsError(try EXIFKit.write(structure, to: overflowing))
    }

    func testCR3ChunksAndPreviewAreProtected() throws {
        func full(_ type: String, _ values: [UInt32]) -> Data {
            var writer = ByteWriter(byteOrder: .bigEndian)
            ([0] + values).forEach { writer.writeUInt32($0) }
            return box(type, writer.data)
        }
        var ifd0 = IFD()
        ifd0.set(tagID: Tag.make, value: .ascii("Canon"))
        let samples = Data(repeating: 0xAB, count: 600), preview = Data(repeating: 0xCD, count: 300)
        let xmp = box("uuid", CR3Container.xmpUUID + Data(repeating: 0x20, count: 200))
        // Two chunks: samples of 100 and 100 bytes, then one of 400. XMP follows the samples
        func build(_ start: Int) -> Data {
            let tables = full("stsz", [0, 3, 100, 100, 400]) + full("stsc", [2, 1, 2, 1, 2, 1, 1]) + full("stco", [2, UInt32(start), UInt32(start + 200)])
            let cr3 = buildMinimalCR3(ifd0: ifd0, exif: IFD(), moovExtra: box("trak", box("mdia", box("minf", box("stbl", tables)))))
            return cr3.dropLast(15) + box("mdat", samples) + xmp + box("uuid", CR3Container.previewUUID + preview)
        }
        let start = try XCTUnwrap(build(0).range(of: samples)).lowerBound
        let cr3 = build(start)
        let moov = try XCTUnwrap(ISOBMFFParser.parse(cr3).first { $0.type == "moov" })
        XCTAssertEqual(ISOBMFFParser.chunkRanges(in: moov, fileSize: cr3.count), [start..<start + 200, start + 200..<start + 600])
        XCTAssertNotNil(try EXIFKit.strip(from: cr3).range(of: preview))

        // CMT2 claims the thumbnail box after it
        let uuid = CR3Container.canonUUID + box("CMT1", TIFFSerializer.serialize(TIFFStructure(byteOrder: .littleEndian, ifd0: ifd0)))
        var cmt2 = box("CMT2", TIFFSerializer.serialize(TIFFStructure(byteOrder: .littleEndian, ifd0: IFD())))
        cmt2[2] += 1
        let withThumbnail = box("ftyp", Data("crx ".utf8) + Data(count: 4) + Data("crx isom".utf8))
            + box("moov", box("uuid", uuid + cmt2 + box("THMB", preview))) + box("mdat", samples)
        var edited = try EXIFKit.read(from: withThumbnail)
        edited.exifIFD = IFD()
        edited.exifIFD!.set(tagID: Tag.userComment, value: .undefined(Data(count: 150)))
        XCTAssertThrowsError(try EXIFKit.write(edited, to: withThumbnail))

        // The XMP box claims 200 bytes more: into the preview
        var damaged = cr3
        damaged[try XCTUnwrap(cr3.range(of: xmp)).lowerBound + 2] += 1
        XCTAssertThrowsError(try EXIFKit.strip(from: damaged))
    }

    /// Hostile sample tables: huge counts, sizes and 64-bit offsets
    func testCraftedSampleTables() throws {
        func full(_ type: String, _ values: [UInt32]) -> Data {
            var writer = ByteWriter(byteOrder: .bigEndian)
            ([0] + values).forEach { writer.writeUInt32($0) }
            return box(type, writer.data)
        }
        for tables in [full("stsz", [.max, .max]) + full("stsc", [1, 1, .max, 1]) + full("co64", [.max, .max, .max, 0, 8]),
                       full("stsz", [0, .max, 5]) + full("stsc", [.max, 0, .max, 1]) + full("stco", [0]),
                       full("stsz", [1, 1]) + full("stsc", []) + full("stco", [1, 0])] {
            let moov = try XCTUnwrap(ISOBMFFParser.parse(box("moov", box("trak", box("mdia", box("minf", box("stbl", tables)))))).first)
            XCTAssertTrue(ISOBMFFParser.chunkRanges(in: moov, fileSize: 1000).allSatisfy { $0.lowerBound >= 0 && $0.upperBound <= 1000 })
        }
    }
}
