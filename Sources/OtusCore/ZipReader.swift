import Compression
import Foundation

/// Pure-Swift, zero-dependency ZIP archive reader using Apple's built-in `Compression` framework.
/// Safe inside macOS App Sandbox without spawning subprocesses.
public enum ZipReader {
  public struct Entry: Sendable {
    public let path: String
    public let data: Data
    public let modifiedDate: Date?
  }

  private struct CentralEntry {
    let path: String
    let compressionMethod: UInt16
    let compressedSize: UInt32
    let uncompressedSize: UInt32
    let localHeaderOffset: UInt32
    let dosTime: UInt16
    let dosDate: UInt16
  }

  /// Reads all entries matching `filter` from a ZIP file on disk.
  public static func readEntries(
    from url: URL,
    filter: (String) -> Bool = { _ in true }
  ) throws -> [Entry] {
    let data = try Data(contentsOf: url, options: [.mappedIfSafe])
    return try readEntries(from: data, filter: filter)
  }

  /// Reads all entries matching `filter` from raw ZIP data.
  public static func readEntries(
    from data: Data,
    filter: (String) -> Bool = { _ in true }
  ) throws -> [Entry] {
    guard data.count >= 22 else {
      throw OtusError.invalidZip("File is smaller than a ZIP header.")
    }

    guard let eocdOffset = findEOCD(in: data) else {
      throw OtusError.invalidZip("Missing End of Central Directory signature.")
    }

    let entryCount = Int(readUInt16(data, at: eocdOffset + 10))
    let centralDirSize = Int(readUInt32(data, at: eocdOffset + 12))
    let centralDirOffset = Int(readUInt32(data, at: eocdOffset + 16))

    guard centralDirOffset >= 0,
          centralDirSize >= 0,
          centralDirOffset + centralDirSize <= data.count else {
      throw OtusError.invalidZip("Central directory bounds exceed archive size.")
    }

    var cursor = centralDirOffset
    let centralEnd = centralDirOffset + centralDirSize
    var headers: [CentralEntry] = []
    headers.reserveCapacity(entryCount)

    while cursor + 46 <= centralEnd {
      let sig = readUInt32(data, at: cursor)
      guard sig == 0x02014b50 else { break }

      let method = readUInt16(data, at: cursor + 10)
      let dosTime = readUInt16(data, at: cursor + 12)
      let dosDate = readUInt16(data, at: cursor + 14)
      let compSize = readUInt32(data, at: cursor + 20)
      let uncompSize = readUInt32(data, at: cursor + 24)
      let nameLen = Int(readUInt16(data, at: cursor + 28))
      let extraLen = Int(readUInt16(data, at: cursor + 30))
      let commentLen = Int(readUInt16(data, at: cursor + 32))
      let localOffset = readUInt32(data, at: cursor + 42)

      let nameStart = cursor + 46
      let nextCursor = nameStart + nameLen + extraLen + commentLen
      guard nextCursor <= centralEnd else {
        throw OtusError.invalidZip("Truncated central directory entry.")
      }

      let nameData = data.subdata(in: nameStart..<(nameStart + nameLen))
      let path = String(data: nameData, encoding: .utf8)
        ?? String(data: nameData, encoding: .macOSRoman)
        ?? ""

      cursor = nextCursor

      guard !path.isEmpty,
            !path.hasSuffix("/"),
            !path.hasPrefix("__MACOSX/"),
            !path.contains("/.DS_Store"),
            path != ".DS_Store",
            !isUnsafePath(path),
            filter(path) else {
        continue
      }

      headers.append(CentralEntry(
        path: path,
        compressionMethod: method,
        compressedSize: compSize,
        uncompressedSize: uncompSize,
        localHeaderOffset: localOffset,
        dosTime: dosTime,
        dosDate: dosDate
      ))
    }

    var results: [Entry] = []
    results.reserveCapacity(headers.count)

    for header in headers {
      let lhOffset = Int(header.localHeaderOffset)
      guard lhOffset + 30 <= data.count,
            readUInt32(data, at: lhOffset) == 0x04034b50 else {
        continue
      }
      let localNameLen = Int(readUInt16(data, at: lhOffset + 26))
      let localExtraLen = Int(readUInt16(data, at: lhOffset + 28))
      let payloadStart = lhOffset + 30 + localNameLen + localExtraLen
      let payloadEnd = payloadStart + Int(header.compressedSize)
      guard payloadStart >= 0, payloadEnd <= data.count else { continue }

      let payload = data.subdata(in: payloadStart..<payloadEnd)
      let decoded: Data
      switch header.compressionMethod {
      case 0:
        decoded = payload
      case 8:
        decoded = try inflateRawDeflate(payload, expectedSize: Int(header.uncompressedSize))
      default:
        continue
      }

      results.append(Entry(
        path: header.path,
        data: decoded,
        modifiedDate: dosDateTimeToDate(date: header.dosDate, time: header.dosTime)
      ))
    }

    return results
  }

  /// Creates an uncompressed (method 0) ZIP archive from `(path, data)` pairs — handy for unit tests.
  public static func createStoredArchive(entries: [(path: String, data: Data)]) -> Data {
    var out = Data()
    var central = Data()

    for entry in entries {
      let nameBytes = Data(entry.path.utf8)
      let localOffset = UInt32(out.count)
      let crc = crc32(entry.data)
      let size = UInt32(entry.data.count)

      // Local File Header
      appendUInt32(&out, 0x04034b50)
      appendUInt16(&out, 20)
      appendUInt16(&out, 0x0800) // UTF-8
      appendUInt16(&out, 0)      // Stored
      appendUInt16(&out, 0)
      appendUInt16(&out, 0)
      appendUInt32(&out, crc)
      appendUInt32(&out, size)
      appendUInt32(&out, size)
      appendUInt16(&out, UInt16(nameBytes.count))
      appendUInt16(&out, 0)
      out.append(nameBytes)
      out.append(entry.data)

      // Central Directory Header
      appendUInt32(&central, 0x02014b50)
      appendUInt16(&central, 20)
      appendUInt16(&central, 20)
      appendUInt16(&central, 0x0800)
      appendUInt16(&central, 0)
      appendUInt16(&central, 0)
      appendUInt16(&central, 0)
      appendUInt32(&central, crc)
      appendUInt32(&central, size)
      appendUInt32(&central, size)
      appendUInt16(&central, UInt16(nameBytes.count))
      appendUInt16(&central, 0)
      appendUInt16(&central, 0)
      appendUInt16(&central, 0)
      appendUInt16(&central, 0)
      appendUInt32(&central, 0)
      appendUInt32(&central, localOffset)
      central.append(nameBytes)
    }

    let centralOffset = UInt32(out.count)
    let centralSize = UInt32(central.count)
    out.append(central)

    // EOCD
    appendUInt32(&out, 0x06054b50)
    appendUInt16(&out, 0)
    appendUInt16(&out, 0)
    appendUInt16(&out, UInt16(entries.count))
    appendUInt16(&out, UInt16(entries.count))
    appendUInt32(&out, centralSize)
    appendUInt32(&out, centralOffset)
    appendUInt16(&out, 0)

    return out
  }

  // MARK: - Private Helpers

  private static func findEOCD(in data: Data) -> Int? {
    let minOffset = max(0, data.count - 65557)
    var idx = data.count - 22
    while idx >= minOffset {
      if readUInt32(data, at: idx) == 0x06054b50 {
        let commentLen = Int(readUInt16(data, at: idx + 20))
        if idx + 22 + commentLen == data.count {
          return idx
        }
      }
      idx -= 1
    }
    return nil
  }

  private static func inflateRawDeflate(_ compressed: Data, expectedSize: Int) throws -> Data {
    if compressed.isEmpty { return Data() }

    let dummyDst = UnsafeMutablePointer<UInt8>.allocate(capacity: 1)
    let dummySrc = UnsafeMutablePointer<UInt8>.allocate(capacity: 1)
    defer {
      dummyDst.deallocate()
      dummySrc.deallocate()
    }

    var stream = compression_stream(
      dst_ptr: dummyDst,
      dst_size: 0,
      src_ptr: UnsafePointer(dummySrc),
      src_size: 0,
      state: nil
    )

    guard compression_stream_init(&stream, COMPRESSION_STREAM_DECODE, COMPRESSION_ZLIB) == COMPRESSION_STATUS_OK else {
      throw OtusError.invalidZip("Failed to initialize deflate decoder.")
    }
    defer { compression_stream_destroy(&stream) }

    let chunkSize = max(4096, min(65536, expectedSize > 0 ? expectedSize + 64 : 16384))
    let dstBuffer = UnsafeMutablePointer<UInt8>.allocate(capacity: chunkSize)
    defer { dstBuffer.deallocate() }

    var output = Data()
    if expectedSize > 0 && expectedSize < 64 * 1024 * 1024 {
      output.reserveCapacity(expectedSize)
    }

    try compressed.withUnsafeBytes { rawBuf in
      guard let basePtr = rawBuf.baseAddress?.assumingMemoryBound(to: UInt8.self) else { return }
      stream.src_ptr = basePtr
      stream.src_size = compressed.count

      while true {
        stream.dst_ptr = dstBuffer
        stream.dst_size = chunkSize
        let status = compression_stream_process(&stream, Int32(COMPRESSION_STREAM_FINALIZE.rawValue))
        let produced = chunkSize - stream.dst_size
        if produced > 0 {
          output.append(dstBuffer, count: produced)
        }
        if status == COMPRESSION_STATUS_END {
          break
        }
        if status == COMPRESSION_STATUS_ERROR {
          throw OtusError.invalidZip("Corrupt deflate stream.")
        }
        if produced == 0 && stream.src_size == 0 {
          break
        }
      }
    }

    return output
  }

  private static func isUnsafePath(_ path: String) -> Bool {
    if path.hasPrefix("/") || path.hasPrefix("\\") { return true }
    let components = path.split(separator: "/")
    return components.contains("..")
  }

  private static func readUInt16(_ data: Data, at offset: Int) -> UInt16 {
    UInt16(data[offset]) | (UInt16(data[offset + 1]) << 8)
  }

  private static func readUInt32(_ data: Data, at offset: Int) -> UInt32 {
    UInt32(data[offset])
      | (UInt32(data[offset + 1]) << 8)
      | (UInt32(data[offset + 2]) << 16)
      | (UInt32(data[offset + 3]) << 24)
  }

  private static func appendUInt16(_ data: inout Data, _ v: UInt16) {
    data.append(UInt8(v & 0xFF))
    data.append(UInt8((v >> 8) & 0xFF))
  }

  private static func appendUInt32(_ data: inout Data, _ v: UInt32) {
    data.append(UInt8(v & 0xFF))
    data.append(UInt8((v >> 8) & 0xFF))
    data.append(UInt8((v >> 16) & 0xFF))
    data.append(UInt8((v >> 24) & 0xFF))
  }

  private static func dosDateTimeToDate(date: UInt16, time: UInt16) -> Date? {
    guard date != 0 else { return nil }
    let year = Int((date >> 9) & 0x7F) + 1980
    let month = Int((date >> 5) & 0x0F)
    let day = Int(date & 0x1F)
    let hour = Int((time >> 11) & 0x1F)
    let minute = Int((time >> 5) & 0x3F)
    let second = Int(time & 0x1F) * 2
    var comps = DateComponents()
    comps.calendar = Calendar(identifier: .gregorian)
    comps.year = year
    comps.month = month
    comps.day = day
    comps.hour = hour
    comps.minute = minute
    comps.second = second
    return comps.date
  }

  private static func crc32(_ data: Data) -> UInt32 {
    var crc: UInt32 = 0xFFFFFFFF
    for byte in data {
      crc ^= UInt32(byte)
      for _ in 0..<8 {
        if (crc & 1) != 0 {
          crc = (crc >> 1) ^ 0xEDB88320
        } else {
          crc >>= 1
        }
      }
    }
    return ~crc
  }
}
