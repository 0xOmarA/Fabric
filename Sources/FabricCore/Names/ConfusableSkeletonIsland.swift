internal import Foundation

/// The unsafe island of BB 1.6 for UTS #39's confusable skeleton: the system's ICU (`libicucore`, part of macOS)
/// computes it in `uspoof_getSkeletonUTF8`, which the library exports and the SDK declares in no header, and neither
/// Foundation nor any other framework offers it; so the three functions are found by name with `dlsym` and called
/// through C function pointers of the signatures ICU's `uspoof.h` gives them.
///
/// The skeleton maps every character to the prototype of its confusable class (Cyrillic "А" and Latin "A" to "A",
/// "l" and "I" and "1" to "l"), so two strings that look alike have the same skeleton (`DisplayNames.key`).
///
/// Safety: each symbol is looked up in the system's own ICU, opened by its fixed path, and cast to the C signature ICU
/// declares for it (`USpoofChecker *uspoof_open(UErrorCode *)`, `void uspoof_close(USpoofChecker *)`, `int32_t
/// uspoof_getSkeletonUTF8(const USpoofChecker *, uint32_t, const char *, int32_t, char *, int32_t, UErrorCode *)`); the
/// input is a Swift array lent for the call with its own count, the output a Swift array allocated at the capacity the
/// call is told, ICU answers a buffer too small with the length it needs and the call is repeated once with that
/// capacity, and the checker is opened and closed within one call, so no pointer outlives it.
enum ConfusableSkeletonIsland {
    /// `uspoof_open`.
    private typealias Open = @convention(c) (UnsafeMutablePointer<Int32>) -> OpaquePointer?
    /// `uspoof_close`.
    private typealias Close = @convention(c) (OpaquePointer?) -> Void
    /// `uspoof_getSkeletonUTF8`.
    private typealias Skeleton = @convention(c) (
        OpaquePointer?, UInt32, UnsafePointer<CChar>?, Int32, UnsafeMutablePointer<CChar>?, Int32, UnsafeMutablePointer<Int32>
    ) -> Int32

    /// ICU's `U_BUFFER_OVERFLOW_ERROR`.
    private static let bufferOverflow: Int32 = 15

    /// The name the skeleton function has in ICU.
    static let skeletonSymbol = "uspoof_getSkeletonUTF8"

    /// Whether this Mac's ICU exports the three functions, looked up once; a Mac whose ICU does not (the SDK declares
    /// them in no header, so a later macOS may drop them) is said once in the log, and names compare by the fallback
    /// key of `DisplayNames`.
    static let systemHasSkeleton = announced(resolves(skeletonSymbol))

    /// `found`, said in the log when it is false.
    private static func announced(_ found: Bool) -> Bool {
        if !found {
            Log.ui.notice("this Mac's ICU offers no confusable skeleton: display names are compared without it")
        }
        return found
    }

    /// Whether the system's ICU exports `uspoof_open`, `uspoof_close` and `symbol`.
    static func resolves(_ symbol: String) -> Bool {
        guard let library = unsafe dlopen("/usr/lib/libicucore.A.dylib", RTLD_LAZY | RTLD_LOCAL) else {
            return false
        }
        let open = unsafe dlsym(library, "uspoof_open")
        let close = unsafe dlsym(library, "uspoof_close")
        let skeleton = unsafe dlsym(library, symbol)
        return unsafe open != nil && close != nil && skeleton != nil
    }

    /// The skeleton of `text` computed by the ICU function named `symbol` (`skeletonSymbol` unless a test names one the
    /// library lacks), nil when the system's ICU has no such function or refuses the text.
    static func skeleton(of text: String, symbol: String = skeletonSymbol) -> String? {
        guard !text.isEmpty else {
            return ""
        }
        guard let library = unsafe dlopen("/usr/lib/libicucore.A.dylib", RTLD_LAZY | RTLD_LOCAL),
            let openSymbol = unsafe dlsym(library, "uspoof_open"), let closeSymbol = unsafe dlsym(library, "uspoof_close"),
            let skeletonSymbol = unsafe dlsym(library, symbol)
        else {
            return nil
        }
        let open = unsafe unsafeBitCast(openSymbol, to: Open.self)
        let close = unsafe unsafeBitCast(closeSymbol, to: Close.self)
        let skeleton = unsafe unsafeBitCast(skeletonSymbol, to: Skeleton.self)
        var status: Int32 = 0
        guard let checker = unsafe open(&status), status <= 0 else {
            return nil
        }
        defer { unsafe close(checker) }
        let input = Array(text.utf8).map { CChar(bitPattern: $0) }
        var capacity = Int32(clamping: input.count * 4 + 16)
        for _ in 0..<2 {
            var output = [CChar](repeating: 0, count: Int(capacity))
            status = 0
            let told = capacity
            let length = input.withUnsafeBufferPointer { source in
                output.withUnsafeMutableBufferPointer { target in
                    unsafe skeleton(checker, 0, source.baseAddress, Int32(clamping: source.count), target.baseAddress, told, &status)
                }
            }
            if status == bufferOverflow, length >= capacity {
                capacity = length + 1
                continue
            }
            guard status <= 0, length >= 0, length <= told else {
                return nil
            }
            return String(decoding: output.prefix(Int(length)).map { UInt8(bitPattern: $0) }, as: UTF8.self)
        }
        return nil
    }
}
