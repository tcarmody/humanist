import CoreGraphics

/// Tells whether a page carries an invisible text layer, the mark of
/// scan-to-searchable-PDF tools (this app's own output included).
///
/// Such a layer stretches a made-up font to fit each printed word, so
/// its character spacing says nothing about the type on the page.
enum InvisibleTextProbe {
    static func hasInvisibleText(_ page: CGPDFPage) -> Bool {
        guard let table = CGPDFOperatorTableCreate() else { return false }
        defer { CGPDFOperatorTableRelease(table) }
        CGPDFOperatorTableSetCallback(table, "Tr", renderModeCallback)
        CGPDFOperatorTableSetCallback(table, "Do", formCallback)

        let state = ProbeState(table: table)
        let stream = CGPDFContentStreamCreateWithPage(page)
        defer { CGPDFContentStreamRelease(stream) }
        state.scan(stream)
        return state.found
    }
}

private final class ProbeState {
    let table: CGPDFOperatorTableRef
    var found = false
    /// Forms can nest, and a broken file can nest them in a loop.
    var depth = 0

    init(table: CGPDFOperatorTableRef) { self.table = table }

    func scan(_ stream: CGPDFContentStreamRef) {
        let scanner = CGPDFScannerCreate(
            stream, table, Unmanaged.passUnretained(self).toOpaque()
        )
        CGPDFScannerScan(scanner)
        CGPDFScannerRelease(scanner)
    }
}

private let renderModeCallback: CGPDFOperatorCallback = { scanner, info in
    guard let info else { return }
    var mode: CGPDFInteger = 0
    guard CGPDFScannerPopInteger(scanner, &mode), mode == 3 else { return }
    Unmanaged<ProbeState>.fromOpaque(info).takeUnretainedValue().found = true
}

/// Some tools put the text layer in a form the page draws.
private let formCallback: CGPDFOperatorCallback = { scanner, info in
    guard let info else { return }
    let state = Unmanaged<ProbeState>.fromOpaque(info).takeUnretainedValue()
    var name: UnsafePointer<CChar>?
    guard !state.found, state.depth < 4,
          CGPDFScannerPopName(scanner, &name), let name else { return }
    let parent = CGPDFScannerGetContentStream(scanner)
    guard let object = CGPDFContentStreamGetResource(parent, "XObject", name)
    else { return }
    var form: CGPDFStreamRef?
    guard CGPDFObjectGetValue(object, .stream, &form), let form,
          let dictionary = CGPDFStreamGetDictionary(form) else { return }
    var subtype: UnsafePointer<CChar>?
    guard CGPDFDictionaryGetName(dictionary, "Subtype", &subtype), let subtype,
          String(cString: subtype) == "Form" else { return }
    var resources: CGPDFDictionaryRef?
    _ = CGPDFDictionaryGetDictionary(dictionary, "Resources", &resources)
    // A form may lean on the page's resources instead of its own.
    let content = CGPDFContentStreamCreateWithStream(
        form, resources ?? dictionary, parent
    )
    defer { CGPDFContentStreamRelease(content) }
    state.depth += 1
    state.scan(content)
    state.depth -= 1
}
