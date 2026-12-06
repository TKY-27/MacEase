import AppKit
import Darwin
import Engine
import Foundation
import SwiftUI
import UniformTypeIdentifiers

enum PreviewKind: Equatable, Hashable, Sendable {
    case text, html, markdown, json, propertyList, svg, font, image, media, audio, pdf, archive, quickLook

    private static let htmlExtensions: Set<String> = ["html", "htm", "xhtml"]
    private static let markdownExtensions: Set<String> = ["md", "markdown", "mdx"]
    private static let fontExtensions: Set<String> = ["ttf", "otf", "ttc", "otc", "woff", "woff2"]
    private static let videoExtensions: Set<String> = [
        "mp4", "m4v", "webm", "mkv", "mov", "avi", "wmv", "asf", "flv", "ogv", "mpg", "mpeg", "vob", "m2ts", "3gp",
        "rm", "rmvb",
    ]
    private static let audioExtensions: Set<String> = [
        "mp3", "wav", "flac", "ogg", "oga", "opus", "m4a", "aac", "wma", "aif", "aiff", "aifc", "caf",
        "wv", "ape", "dts", "ac3",
    ]
    private static let typeScriptExtensions: Set<String> = ["ts", "mts", "cts"]
    private static let mpegTransportStreamExtensions: Set<String> = ["ts", "mts"]
    static let textExtensions: Set<String> = [
        "txt", "text", "log", "csv", "tsv", "nfo", "srt", "vtt", "ass", "lrc", "diff", "patch",
        "tex", "sty", "cls", "rst", "adoc", "asciidoc",
        "ini", "cfg", "conf", "properties", "toml", "reg", "inf", "env", "editorconfig", "gitignore",
        "gitattributes", "gitmodules",
        "jsonc", "json5", "yaml", "yml",
        "xml", "xaml", "csproj", "vcxproj", "fsproj", "vbproj", "props", "targets", "manifest", "sln",
        "css", "scss", "sass", "less",
        "js", "mjs", "cjs", "jsx", "ts", "mts", "cts", "tsx", "vue", "svelte", "astro",
        "py", "pyw", "pyi", "rb", "php", "java", "kt", "kts", "gradle", "groovy", "scala", "go", "rs",
        "c", "h", "cc", "cpp", "cxx", "hh", "hpp", "hxx", "inl",
        "cs", "csx", "fs", "fsx", "vb", "vbs", "swift", "m", "mm",
        "lua", "pl", "pm", "r", "jl", "dart", "ex", "exs", "clj", "sql",
        "sh", "bash", "zsh", "fish", "ps1", "psm1", "psd1", "bat", "cmd",
        "dockerfile", "cmake", "mk", "mak", "make", "proto", "graphql", "gql", "hcl", "tf", "tfvars", "sol",
    ]
    private static let archiveExtensions: Set<String> = [
        "zip", "tar", "tgz", "tbz", "tbz2", "txz", "gz", "bz2", "xz",
    ]
    static let textFileNames: Set<String> = [
        ".env", ".editorconfig", ".gitignore", ".gitattributes", ".gitmodules", ".dockerfile",
        ".bashrc", ".zshrc", ".bash_profile", ".zprofile", ".zshenv", ".profile", ".gitconfig", ".npmrc",
        "dockerfile", "containerfile", "makefile", "gnumakefile", "cmakelists.txt",
        "gemfile", "rakefile", "podfile", "brewfile", "fastfile", "vagrantfile", "jenkinsfile",
    ]

    static func matchesTextFileName(_ fileName: String) -> Bool {
        let lowered = fileName.lowercased()
        return textFileNames.contains(lowered)
            || lowered.hasPrefix(".env.")
            || lowered.hasPrefix("dockerfile.")
    }

    var fileType: FinderPreviewFileType? {
        switch self {
        case .text, .json, .propertyList: .text
        case .html: .html
        case .markdown: .markdown
        case .svg: .svg
        case .pdf: .pdf
        case .font: .font
        case .image: .image
        case .media: .video
        case .audio: .audio
        case .archive: .archive
        case .quickLook: nil
        }
    }

    static func resolve(
        type: UTType?, extension suffix: String, fileName: String? = nil,
        detected: DetectedContent? = nil, disabled: Set<FinderPreviewFileType> = []
    ) -> Self {
        let resolved = resolveUnfiltered(type: type, extension: suffix, fileName: fileName, detected: detected)
        if let fileType = resolved.fileType, disabled.contains(fileType) {
            return .quickLook
        }
        return resolved
    }

    private static func resolveUnfiltered(
        type: UTType?, extension suffix: String, fileName: String?, detected: DetectedContent?
    ) -> Self {
        let suffix = suffix.lowercased()
        if type?.conforms(to: .pdf) == true || suffix == "pdf" { return .pdf }
        if type?.conforms(to: .html) == true || htmlExtensions.contains(suffix) { return .html }
        if type?.conforms(to: .propertyList) == true || suffix == "plist" { return .propertyList }
        if type?.conforms(to: .json) == true || suffix == "json" { return .json }
        if let markdown = UTType("net.daringfireball.markdown"), type?.conforms(to: markdown) == true {
            return .markdown
        }
        if markdownExtensions.contains(suffix) { return .markdown }
        if type?.conforms(to: .svg) == true || suffix == "svg" { return .svg }
        if type?.conforms(to: .font) == true || fontExtensions.contains(suffix) { return .font }
        if type?.conforms(to: .image) == true { return .image }
        if mpegTransportStreamExtensions.contains(suffix), detected?.family == .video { return .media }
        // macOS maps .ts/.mts to MPEG-2 transport streams.
        if typeScriptExtensions.contains(suffix) { return .text }
        if type?.conforms(to: .audio) == true || audioExtensions.contains(suffix) { return .audio }
        if type?.conforms(to: .audiovisualContent) == true || videoExtensions.contains(suffix) { return .media }
        if type?.conforms(to: .sourceCode) == true || type?.conforms(to: .plainText) == true
            || type?.conforms(to: .xml) == true || textExtensions.contains(suffix)
            || fileName.map(matchesTextFileName) == true
        {
            return .text
        }
        if archiveExtensions.contains(suffix) { return .archive }
        return .quickLook
    }

    // Folders and packages use the system preview.
    static func inspect(_ url: URL, disabled: Set<FinderPreviewFileType> = []) throws -> Self {
        try inspectContent(url, disabled: disabled).kind
    }

    static func inspectContent(
        _ url: URL, disabled: Set<FinderPreviewFileType> = []
    ) throws -> (kind: Self, detected: DetectedContent?) {
        let values = try url.resourceValues(forKeys: [
            .isDirectoryKey, .isRegularFileKey, .isAliasFileKey, .contentTypeKey,
        ])
        // Aliases and links describe themselves, not targets.
        if values.isDirectory == true || values.isAliasFile == true { return (.quickLook, nil) }
        guard values.isRegularFile == true else { throw CocoaError(.fileReadUnsupportedScheme) }
        let suffix = url.pathExtension.lowercased()
        let ambiguousTS = mpegTransportStreamExtensions.contains(suffix)
        let initial = resolve(
            type: values.contentType, extension: suffix, fileName: url.lastPathComponent, disabled: disabled)
        let needsSniff =
            ambiguousTS
            ? !(disabled.contains(.text) && disabled.contains(.video))
            : initial != .quickLook
        let detected = needsSniff ? try ContentSniffer.identify(url) : nil
        let resolved =
            ambiguousTS
            ? resolve(
                type: values.contentType, extension: suffix, fileName: url.lastPathComponent,
                detected: detected, disabled: disabled)
            : initial
        if resolved == .archive, suffix == "tar", detected?.family == .binary, isAllZeroEmptyTAR(url) {
            return (.archive, DetectedContent(family: .archive, displayName: "TAR archive"))
        }
        return (resolved, resolved == .quickLook ? nil : detected)
    }

    private static let tarBlockBytes: Int64 = 512
    private static let minimumEmptyTARBytes: Int64 = 1_024
    private static let maximumEmptyTARBytes: Int64 = 1_048_576
    private static let zeroCheckChunkBytes = 8_192

    // Valid empty TARs are all-zero 512-byte blocks.
    private static func isAllZeroEmptyTAR(_ url: URL) -> Bool {
        let descriptor = open(url.path, O_RDONLY | O_NOFOLLOW | O_NONBLOCK | O_CLOEXEC)
        guard descriptor >= 0 else { return false }
        defer { close(descriptor) }
        var metadata = stat()
        guard fstat(descriptor, &metadata) == 0, metadata.st_mode & S_IFMT == S_IFREG,
            metadata.st_size >= minimumEmptyTARBytes, metadata.st_size <= maximumEmptyTARBytes,
            metadata.st_size % tarBlockBytes == 0
        else { return false }
        var buffer = [UInt8](repeating: 0, count: zeroCheckChunkBytes)
        var totalRead: Int64 = 0
        while totalRead < metadata.st_size {
            let count = buffer.withUnsafeMutableBytes { read(descriptor, $0.baseAddress, $0.count) }
            if count < 0 {
                if errno == EINTR { continue }
                return false
            }
            if count == 0 { return false }
            if buffer.prefix(count).contains(where: { $0 != 0 }) { return false }
            totalRead += Int64(count)
        }
        return totalRead == metadata.st_size
    }
}

enum PreviewLayout {
    static let margin: CGFloat = 16
    // Matches the height of Finder's toolbar.
    static let barHeight: CGFloat = 52
    static let noteHeight: CGFloat = 24
}

struct PreviewContent: View {
    let url: URL
    let kind: PreviewKind
    let trust: PreviewTrust
    let detected: DetectedContent?
    let settings: FinderPreviewSettings
    let staging: StagingArea
    @Binding var scriptConsent: Set<PreviewScriptConsentKey>

    var body: some View {
        switch detected.map({ PreviewContentMatch.evaluate(kind: kind, detected: $0) }) ?? .matches {
        case .empty:
            refused(Text("This file is empty."))
        case .binaryWithTextExtension(let name):
            refused(Text("This file doesn’t appear to be text."))
                .environment(\.previewMismatch, Self.localized(name))
        case .mismatch(let name):
            viewer.environment(\.previewMismatch, Self.localized(name))
        case .matches:
            viewer
        }
    }

    // Engine format names are English.
    private static func localized(_ name: String) -> String {
        Bundle.main.localizedString(forKey: name, value: name, table: nil)
    }

    private func refused(_ message: Text) -> some View {
        VStack(spacing: 0) {
            PreviewToolbar {}
            PreviewFailure(message: message)
        }
    }

    @ViewBuilder private var viewer: some View {
        switch kind {
        case .text, .html, .markdown, .json, .propertyList, .svg:
            PreviewTextViewer(url: url, kind: kind, trust: trust, settings: settings, scriptConsent: $scriptConsent)
        case .image: PreviewImageViewer(url: url)
        case .media, .audio:
            PreviewMediaViewer(
                url: url, audioOnly: kind == .audio, detected: detected, restricted: trust.restricted,
                staging: staging)
        case .pdf: PreviewPDFViewer(url: url)
        case .font: PreviewFontViewer(url: url, sample: settings.effectiveFontSampleText)
        case .archive: PreviewArchiveViewer(url: url)
        case .quickLook:
            VStack(spacing: 0) {
                PreviewToolbar {}
                QuickLookPreview(url: url)
            }
        }
    }
}

struct PreviewFailure: View {
    var message = Text("This preview could not be displayed.")

    var body: some View {
        message.font(.callout).foregroundStyle(.secondary)
            .multilineTextAlignment(.center).padding(PreviewLayout.margin)
            .frame(maxWidth: .infinity, maxHeight: .infinity)
    }
}

// Single line; full text in the tooltip.
struct PreviewNote: View {
    let symbol: String
    let text: Text
    var shortText: Text?
    var tint: Color = .secondary

    var body: some View {
        VStack(spacing: 0) {
            HStack(spacing: 6) {
                Image(systemName: symbol).foregroundStyle(tint).accessibilityHidden(true)
                ViewThatFits(in: .horizontal) {
                    text.fixedSize()
                    (shortText ?? text).lineLimit(1)
                }
            }
            .font(.caption)
            .foregroundStyle(.secondary)
            .padding(.horizontal, PreviewLayout.margin)
            .frame(maxWidth: .infinity, minHeight: PreviewLayout.noteHeight, alignment: .leading)
            .help(text)
            .accessibilityElement(children: .ignore)
            .accessibilityLabel(text)
            Divider()
        }
    }
}

extension EnvironmentValues {
    @Entry var previewBarTrailingInset: CGFloat = 0
    @Entry var previewMismatch: String?
}

// Leaves room for the panel's trailing controls.
struct PreviewToolbar<Content: View>: View {
    @ViewBuilder let content: Content
    @Environment(\.previewBarTrailingInset) private var trailingInset
    @Environment(\.previewMismatch) private var mismatch

    var body: some View {
        VStack(spacing: 0) {
            HStack(spacing: 8) {
                content
                Spacer(minLength: 0)
            }
            .controlSize(.small)
            .padding(.leading, PreviewLayout.margin)
            .padding(.trailing, PreviewLayout.margin + trailingInset)
            .frame(maxWidth: .infinity, minHeight: PreviewLayout.barHeight)
            Divider()
            if let mismatch {
                PreviewNote(
                    symbol: "exclamationmark.triangle.fill",
                    text: Text("The file name doesn’t match its content (\(mismatch))."),
                    shortText: Text("Name doesn’t match content (\(mismatch))"), tint: .yellow)
            }
        }
    }
}
