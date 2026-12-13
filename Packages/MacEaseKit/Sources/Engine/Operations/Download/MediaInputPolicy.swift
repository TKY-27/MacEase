import Foundation

/// Downloaded media opens as self-contained files only.
enum MediaInputPolicy {
    static let restrictions = [
        "-protocol_whitelist", "file", "-format_whitelist", StagedMediaFallback.formatWhitelist + ",webvtt,srt",
    ]

    static func input(_ file: URL) -> [String] {
        restrictions + ["-i", StagedMediaFallback.fileURI(for: file)]
    }

    private static let ffmpegOnlyHLS = "m3u8_ffmpeg"

    /// Same restrictions for yt-dlp's own FFmpeg runs.
    /// FFmpeg never fetches, so HLS decrypts natively.
    /// FFmpeg-only HLS gets an unfetchable protocol.
    static let pythonHook = """
        import os, subprocess, sys
        if sys.argv[1:2] == ['yt_dlp']:
            from yt_dlp.downloader.external import FFmpegFD
            from yt_dlp.downloader.hls import HlsFD
            from yt_dlp.extractor.common import InfoExtractor
            from yt_dlp.utils import parse_m3u8_attributes
            FFmpegFD.available = classmethod(lambda cls, path=None: False)
            def _macease_no_fetch(self, filename, info_dict):
                self.report_error('MacEase never lets FFmpeg fetch media')
                return False
            FFmpegFD.real_download = _macease_no_fetch
            def _macease_unsupported_hls_key(document):
                for raw in document.splitlines():
                    stripped = raw.strip()
                    if stripped.startswith(('#EXT-X-KEY:', '#EXT-X-SESSION-KEY:')):
                        method = parse_m3u8_attributes(stripped.partition(':')[2]).get('METHOD')
                        if method not in (None, 'NONE', 'AES-128'):
                            return True
                return False
            _macease_parse_m3u8 = InfoExtractor._parse_m3u8_formats_and_subtitles
            def _macease_mark_m3u8(self, document, *rest, **named):
                formats, subtitles = _macease_parse_m3u8(self, document, *rest, **named)
                unsupported = not HlsFD.can_download(document, {}) or _macease_unsupported_hls_key(document)
                if unsupported and not HlsFD._has_drm(document):
                    for found in formats:
                        if found.get('protocol') in ('m3u8', 'm3u8_native', None):
                            found['protocol'] = '\(ffmpegOnlyHLS)'
                return formats, subtitles
            InfoExtractor._parse_m3u8_formats_and_subtitles = _macease_mark_m3u8
        _MACEASE_INPUTS = [\(restrictions.map { "'" + $0 + "'" }.joined(separator: ", "))]
        _macease_popen = subprocess.Popen.__init__
        def _macease_restricted(self, args, *rest, **named):
            if isinstance(args, (list, tuple)) and args:
                tool = os.path.basename(str(args[0]))
                if tool == 'ffprobe':
                    args = [args[0], *_MACEASE_INPUTS, *args[1:]]
                elif tool == 'ffmpeg':
                    args = [args[0]] + [part for argument in args[1:]
                                        for part in ([*_MACEASE_INPUTS, argument] if argument == '-i' else [argument])]
            _macease_popen(self, args, *rest, **named)
        subprocess.Popen.__init__ = _macease_restricted

        """
}
