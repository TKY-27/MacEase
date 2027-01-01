import Foundation
import Testing

@testable import Engine

@Suite(TestTemporaryFolders()) struct DownloadDiagnosticTests {
    @Test func pinnedMediaToolReasons() async throws {
        let tools = try MediaDownloadPolicyTests.pinnedTools()
        let listing = try await MediaDownloadPolicyTests.python(
            """
            import ast, errno, json, os, socket
            from pathlib import Path
            import yt_dlp
            from yt_dlp.extractor.common import InfoExtractor
            from yt_dlp.networking.exceptions import HTTPError
            from yt_dlp.utils import RetryManager, UnsupportedError
            from types import SimpleNamespace
            root = Path(yt_dlp.__file__).parent
            def literal(module, needle):
                values = (node.value for node in ast.walk(ast.parse((root/module).read_text()))
                          if isinstance(node, ast.Constant) and isinstance(node.value,str))
                return next(value for value in values if needle in value.lower() and chr(10) not in value)
            rows = {}
            for code in (401,403,404,410,429):
                rows[str(code)] = str(HTTPError(SimpleNamespace(status=code,reason='status')))
            try: InfoExtractor(yt_dlp.YoutubeDL({})).report_drm('123')
            except yt_dlp.utils.ExtractorError as exc: rows['drm'] = str(exc)
            rows['unsupported'] = str(UnsupportedError('https://fixture.invalid'))
            for module, word in [('extractor/common.py','geo restrict'),('extractor/common.py','from your location'),
                                 ('extractor/rudovideo.py','geo-restricted'),('extractor/mixcloud.py','available in your country'),
                                 ('extractor/iwara.py','private video'),('extractor/iwara.py','login'),
                                 ('extractor/youtube/_video.py','sign in'),('YoutubeDL.py','requested format is not available'),
                                 ('extractor/common.py','unable to download')]:
                rows[word] = literal(module, word)
            retries = []
            RetryManager.report_retry('fragment', 2, 1, sleep_func=None, info=None, warn=None, error=retries.append)
            with open(os.devnull, 'wb') as output: pass
            try: output.write(b'x')
            except ValueError as exc: rows['closed fragment'] = retries[0] + chr(10) + 'ERROR: ' + str(exc)
            rows['timed out'] = os.strerror(errno.ETIMEDOUT)
            rows['short disk full'] = literal('utils/_utils.py', 'no space left')
            for code in (errno.ENOSPC,errno.EACCES,errno.EPERM):
                rows[errno.errorcode[code]] = str(OSError(code,os.strerror(code),'/fixture'))
            print(json.dumps(rows))
            """, tools: tools)
        let rows = try JSONDecoder().decode([String: String].self, from: Data(listing.utf8))
        for (key, diagnostic) in rows {
            let reason: MediaToolProcess.Failure
            switch key {
            case "ENOSPC", "short disk full": reason = .diskFull("There is not enough disk space for this operation")
            case "EACCES", "EPERM": reason = .permissionDenied("The destination or media tool is not accessible")
            default:
                let message: String =
                    switch key {
                    case "closed fragment": MediaToolProcess.missingFragmentMessage
                    case "drm": "DRM-protected media is unsupported"
                    case "401", "private video", "login", "sign in": MediaToolProcess.loginMessage
                    case "404", "410": "The media was not found; it may have been removed"
                    case "403": MediaToolProcess.refusedMessage
                    case "429": MediaToolProcess.rateLimitMessage
                    case "unsupported": "This website or URL is unsupported"
                    case "requested format is not available": "The selected format or resolution is unavailable"
                    case "timed out", "unable to download": MediaToolProcess.networkMessage
                    default: MediaToolProcess.regionMessage
                    }
                reason = .exited(status: 1, reason: message)
            }
            #expect(
                MediaToolProcess.classifyExitFailure(diagnostics: "ERROR: " + diagnostic, status: 1) == reason,
                "\(key): \(diagnostic)")
        }
    }

    @Test func galleryTransferKeepsHTTPAuthenticationFailure() async throws {
        let tools = try MediaDownloadPolicyTests.pinnedTools()
        let folder = try TestVolume.makeFolder()
        let loopback = try MediaDownloadPolicyTests.loopbackTools(tools, in: folder)
        try await DownloadedMediaRepairTests.serving(
            folder, tools: tools, methods: "def do_GET(self): self.send_error(401)"
        ) { port in
            let page = try #require(URL(string: "http://127.1:\(port)/picture.jpg"))
            let downloader = try MediaDownloader(tools: loopback)
            let gallery = try #require(try await downloader.analyze(urls: [page], images: true).sources.first)
            let engine = try JobEngine(supportDirectory: folder.appending(path: "support"), concurrency: 1)
            let batch = try downloader.makeBatch(.init(destination: folder, selections: [.init(source: gallery)]))
            let outcome = await engine.run(batch, settings: Settings()) { _ in }
            #expect(outcome.outcomes.first == .failed(.decodeFailed(MediaToolProcess.loginMessage)))
        }
    }

    @Test func pinnedGalleryExceptionsKeepTheirReasons() async throws {
        let listing = try await MediaDownloadPolicyTests.python(
            """
            from gallery_dl import exception as exc
            from types import SimpleNamespace
            import http, json
            response = lambda code: SimpleNamespace(status_code=code, reason=http.HTTPStatus(code).phrase, url='https://example.com')
            failures = [exc.AuthenticationError(),exc.AuthorizationError(),exc.AuthRequired(),exc.NotFoundError(),
                        exc.ChallengeError('challenge',response(403))]
            failures.extend(exc.HttpError(response=response(code)) for code in (401,403,404,410,429))
            print(json.dumps([json.dumps([[-1,{'error':type(e).__name__,'message':str(e)}]]) for e in failures]))
            """, tools: try MediaDownloadPolicyTests.pinnedTools())
        let records = try JSONDecoder().decode([String].self, from: Data(listing.utf8))
        let login = MediaToolProcess.loginMessage
        let refused = MediaToolProcess.refusedMessage
        let missing = GalleryDownloader.missingGalleryMessage
        let reasons = [
            login, login, login, missing, refused, login, refused, missing, missing, MediaToolProcess.rateLimitMessage,
        ]
        let page = try #require(URL(string: "https://example.com/gallery"))
        try #require(records.count == reasons.count)
        for (record, reason) in zip(records, reasons) {
            #expect(throws: EngineError.decodeFailed(reason)) {
                try GalleryDownloader.source(from: Data(record.utf8), page: page)
            }
        }
    }
}
