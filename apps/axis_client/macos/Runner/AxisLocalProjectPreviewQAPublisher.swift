// The production source ships zero trust. The isolated unsigned build
// preparation substitutes a new explicit public key in its private copy only.
enum AxisLocalPreviewQAPublisher {
    static let bundleIdentifier = "com.axis.qa.localProjectPreview.unconfigured"
    static let publicKeyHex = "0000000000000000000000000000000000000000000000000000000000000000"
}
