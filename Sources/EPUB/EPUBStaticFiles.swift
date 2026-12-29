import Foundation

/// Static files whose contents never depend on the book — included once.
enum EPUBStaticFiles {
    /// `mimetype` MUST be the first entry in the ZIP, MUST be stored
    /// uncompressed, and MUST contain exactly the bytes below — no BOM,
    /// no trailing newline.
    static let mimetype = "application/epub+zip"

    /// `META-INF/container.xml` points readers at the OPF.
    static let containerXML = """
        <?xml version="1.0" encoding="UTF-8"?>
        <container version="1.0" xmlns="urn:oasis:names:tc:opendocument:xmlns:container">
        <rootfiles>
        <rootfile full-path="OEBPS/content.opf" media-type="application/oebps-package+xml"/>
        </rootfiles>
        </container>
        """

    /// Default stylesheet. Phase 1 keeps this minimal — typography pass
    /// happens later.
    static let bookCSS = """
        body { font-family: Georgia, "Times New Roman", serif; line-height: 1.5; margin: 1em; }
        h1, h2, h3, h4, h5, h6 { font-family: -apple-system, "Helvetica Neue", sans-serif; line-height: 1.2; }
        p { margin: 0 0 0.6em 0; text-indent: 1.2em; }
        p:first-of-type { text-indent: 0; }
        a[epub|type~="noteref"] { vertical-align: super; font-size: 0.75em; }
        aside[epub|type~="footnote"] { display: none; }
        aside.hu-figure-metadata { display: none; }
        figure { margin: 1em 0; text-align: center; }
        figure img { max-width: 100%; height: auto; }
        figcaption { font-size: 0.85em; font-style: italic; margin-top: 0.4em; }
        table { border-collapse: collapse; margin: 1em auto; }
        th, td { border: 1px solid #ccc; padding: 0.3em 0.5em; text-align: left; vertical-align: top; }
        th { background: #f5f5f5; font-weight: bold; }
        caption { font-size: 0.85em; font-style: italic; margin-bottom: 0.4em; }
        code, pre { font-family: Menlo, Consolas, monospace; hyphens: none; }
        code { font-size: 0.9em; }
        pre { margin: 1em 0; padding: 0.6em 0.8em; font-size: 0.85em; line-height: 1.35; text-align: left; white-space: pre-wrap; overflow-wrap: break-word; background: rgba(127, 127, 127, 0.12); }
        pre code { font-size: inherit; }
        aside.callout { margin: 1em 0; padding: 0.6em 0.9em; border-left: 0.25em solid #4a78b5; background: rgba(127, 127, 127, 0.1); }
        aside.callout-tip { border-left-color: #2e8b57; }
        aside.callout-warning { border-left-color: #c0562b; }
        aside.callout-sidebar { border-left-color: #888; }
        aside.callout p { text-indent: 0; }
        .verse { margin: 1em 0; }
        .verse .line { margin: 0; text-indent: 0; padding-left: 0; }
        .verse .line.indent-1 { padding-left: 1em; }
        .verse .line.indent-2 { padding-left: 2em; }
        .verse .line.indent-3 { padding-left: 3em; }
        .verse .line.indent-4 { padding-left: 4em; }
        .verse .line.indent-5 { padding-left: 5em; }
        .verse .line.indent-6 { padding-left: 6em; }
        .verse .line.indent-7 { padding-left: 7em; }
        .verse .line.indent-8 { padding-left: 8em; }
        math { font-family: "STIX Two Math", "Cambria Math", "Latin Modern Math", "DejaVu Math TeX Gyre", serif; line-height: 1.2; }
        math[display="block"] { display: block; margin: 0.8em auto; text-align: center; }
        p math[display="block"] { margin: 0.6em 0; }
        """
}
