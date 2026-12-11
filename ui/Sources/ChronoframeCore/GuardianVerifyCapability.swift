import Foundation

/// Switch for the Verify workspace (scrub-only Guardian). On in release builds
/// (D-GVF-01); `isEnabledOverride` exists only so tests can hide the workspace.
/// `GuardianCapability` is unrelated and stays off.
public enum GuardianVerifyCapability {
    #if DEBUG
    public nonisolated(unsafe) static var isEnabledOverride: Bool?
    #endif

    public static var isEnabled: Bool {
        #if DEBUG
        if let isEnabledOverride { return isEnabledOverride }
        #endif
        return true
    }
}
