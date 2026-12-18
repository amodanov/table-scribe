import Foundation

/// WAV-контейнер для одного канала PCM16 с частотой 16 кГц.
enum PCM16Wave {
    static func wav(pcm: Data) -> Data {
        var result = Data()
        func ascii(_ value: String) { result.append(Data(value.utf8)) }
        func u16(_ value: UInt16) {
            var value = value.littleEndian
            withUnsafeBytes(of: &value) { result.append(contentsOf: $0) }
        }
        func u32(_ value: UInt32) {
            var value = value.littleEndian
            withUnsafeBytes(of: &value) { result.append(contentsOf: $0) }
        }
        ascii("RIFF"); u32(UInt32(pcm.count) + 36); ascii("WAVEfmt ")
        u32(16); u16(1); u16(1); u32(16_000); u32(32_000); u16(2); u16(16)
        ascii("data"); u32(UInt32(pcm.count)); result.append(pcm)
        return result
    }
}
