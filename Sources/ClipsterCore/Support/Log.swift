import Foundation
import os

public enum Log {
    public static let subsystem = AppPaths.defaultBundleIdentifier

    public static let app = Logger(subsystem: subsystem, category: "app")
    public static let updates = Logger(subsystem: subsystem, category: "updates")
    public static let ui = Logger(subsystem: subsystem, category: "ui")
}
