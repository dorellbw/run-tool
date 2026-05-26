import Foundation

var debugLoggingEnabled = false

func debugLog(_ message: @autoclosure () -> String) {
    guard debugLoggingEnabled else { return }
    print(message())
}
