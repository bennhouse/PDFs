import AppKit
import Foundation

// Headless verification mode: `Folio --self-test`
if CommandLine.arguments.contains("--self-test") {
    let code = MainActor.assumeIsolated { SelfTest.run() }
    exit(code)
}

// Standard SwiftUI macOS launch; if PDF path(s) are passed via CLI, open them after launch.
let launchPDFs = CommandLine.arguments.dropFirst()
    .filter { !$0.hasPrefix("-") && $0.lowercased().hasSuffix(".pdf") }
    .map { URL(fileURLWithPath: $0) }

if let first = launchPDFs.first {
    DispatchQueue.main.async {
        DocumentStore.shared.open(url: first)
        if launchPDFs.count > 1 {
            DocumentStore.shared.mergePDFs(urls: Array(launchPDFs.dropFirst()))
        }
    }
}

FolioApp.main()
