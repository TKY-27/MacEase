import Foundation

/// Downloaded media opens as self-contained files only.
enum MediaInputPolicy {
    static let restrictions = [
        "-protocol_whitelist", "file", "-format_whitelist", StagedMediaFallback.formatWhitelist + ",webvtt,srt",
    ]

    static func input(_ file: URL) -> [String] {
        restrictions + ["-i", StagedMediaFallback.fileURI(for: file)]
    }

    /// Same restrictions for yt-dlp's own FFmpeg runs.
    /// FFmpeg never fetches, so HLS decrypts natively.
    static let pythonHook = """
        import os, subprocess, sys
        if sys.argv[1:2] == ['yt_dlp']:
            from yt_dlp.downloader.external import FFmpegFD
            FFmpegFD.available = classmethod(lambda cls, path=None: False)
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
