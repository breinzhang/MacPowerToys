#if !os(macOS) || !arch(arm64)
#error("MacPowerToys requires arm64 macOS")
#endif

public enum AppIdentity {
    public static let bundleIdentifier = "com.breinzhang.MacPowerToys"
    public static let minimumSystemVersion = "26.0"
    public static let architecture = "arm64"
}
