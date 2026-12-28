import Foundation

extension MediaDownloader {
    static let noAudioExit: Int32 = 44
    static let noAudioMessage = "This video has no playable audio. Choose Video to save it without audio."
    static let missingSubtitleExit: Int32 = 45
    static let missingSubtitleMessage = "The selected subtitles are no longer available"
    static let missingResolutionExit: Int32 = 46
    static let missingResolutionMessage = "The selected resolution is no longer available"
    static let partialVideoExit: Int32 = 47
    static let partialVideoMessage = "Use the full video link and select the section to keep in MacEase."
    static let changedPageExit: Int32 = 48
    static let missingMediaMessage = "The selected media is no longer available"

    /// Select once per entry, including redirected posts.
    static let formatPolicy = """
        if sys.argv[1:2] == ['yt_dlp']:
            import os, yt_dlp
            from yt_dlp.postprocessor.ffmpeg import FFmpegMergerPP
            from yt_dlp.utils.networking import normalize_url
            from urllib.parse import urlsplit
            def _page_key(url):
                parts = urlsplit(normalize_url(url))
                return parts._replace(netloc=parts.netloc.lower())
            _expected_page = None
            if sys.argv[2:3] == ['macease-page']:
                _expected_page = _page_key(sys.argv[3])
                del sys.argv[2:4]
            # Swift inventories both inputs before merging.
            def _stage_pair(self, entry):
                paths = entry['__files_to_merge']
                entry['macease_components'] = [os.path.basename(path) for path in paths]
                entry['filepath'] = paths[0]
                return [], entry
            FFmpegMergerPP.run = _stage_pair
            _native = {\(fetchableProtocols.sorted().map { "'\($0)'" }.joined(separator: ", "))}
            def _fetchable(f):
                return ((f.get('has_drm') is None or f.get('has_drm') is False) and f.get('protocol') in _native
                        and not (f.get('vcodec') == f.get('acodec') == 'none'))
            def _renditions(formats, extractor):
                playable = [f for f in formats if f.get('__working') is not False
                            and 'bytevc2' not in (f.get('vcodec') or '').lower()
                            and 'UNPLAYABLE' not in (f.get('format_note') or '').upper()
                            and (f.get('preference') or 0) > -100]
                if (extractor or '').lower() in ('tiktok', 'douyin') and any(
                        _fetchable(f) and f.get('vcodec') != 'none' for f in playable):
                    def catalog(f):
                        key = (f.get('format_id') or '').lower()
                        return f.get('vcodec') == 'none' and (key == 'audio' or key.startswith('music')
                            or (f.get('format_note') or '').lower() == 'music track')
                    playable = [f for f in playable if not catalog(f)]
                return playable
            def _language(f):
                note = (f.get('format_note') or '').lower()
                descriptive = (f.get('language') or '').lower().endswith('-desc') or any(
                    word in note for word in ('descriptive', 'audio description', 'audio-description'))
                return (not descriptive, 'dub' not in note, f.get('language_preference') or 0,
                        'original' in note, 'default' in note, f.get('source_preference') or 0)
            def _healthy(f):
                return 'DAMAGED' not in (f.get('format_note') or '').upper() and (f.get('preference') or 0) > -10
            def _video_rank(f):
                hdr = (f.get('dynamic_range') or '').upper().startswith(('HDR', 'HLG', 'DV'))
                depth = str(f.get('video_bit_depth') or f.get('bit_depth') or '')
                note = (f.get('format_note') or '').lower().replace('-', '').replace(' ', '')
                deep = any(depth == bit or bit in (f.get('pix_fmt') or '') or bit+'bit' in note for bit in ('10', '12'))
                return (_healthy(f), f.get('height') or 0, f.get('fps') or 0, hdr or deep,
                        f.get('quality') or 0, f.get('vbr') or f.get('tbr') or 0, _language(f))
            def _choose(tool, formats, entry, mode, limit):
                # Different pages can share an extractor ID.
                if _expected_page and _page_key(entry.get('webpage_url') or '') != _expected_page:
                    raise SystemExit(\(changedPageExit))
                if mode != 'analysis' and (
                        (entry.get('section_start') or 0) > 0 or entry.get('section_end') is not None):
                    raise SystemExit(\(partialVideoExit))
                candidates = [f for f in _renditions(formats, entry.get('extractor_key')) if _fetchable(f)]
                def best(choices, rank, spec):
                    ranked = sorted(choices, key=rank)
                    if not ranked:
                        return None
                    checked = tool._select_formats(ranked, tool.build_format_selector(spec))
                    return checked[0] if checked else None
                videos = [f for f in candidates if f.get('vcodec') != 'none']
                subtitles = tool.params.get('subtitleslangs')
                if subtitles:
                    tracks = entry.get('requested_subtitles') or {}
                    if len(tracks) != 1 or next(iter(tracks.values())).get('ext') not in ('vtt', 'srt'):
                        raise SystemExit(\(missingSubtitleExit))
                primary = best(videos, _video_rank, 'bv*')
                def audio_rank(f):
                    standalone = f.get('vcodec') == 'none'
                    quality = (f.get('abr') or f.get('tbr') or 0) if standalone else _video_rank(f)
                    return (_healthy(f), _language(f), f is primary, standalone, quality)
                audio = best((f for f in candidates if f.get('acodec') != 'none'
                              and f.get('__working') is not False), audio_rank, 'ba*')
                if mode == 'audio':
                    if primary and not audio:
                        raise SystemExit(\(noAudioExit))
                    return [audio] if audio else []
                video = primary
                if limit:
                    video = best((f for f in videos if 0 < (f.get('height') or 0) <= limit
                                  and f.get('__working') is not False), _video_rank, 'bv*')
                    if not any(f.get('height') == limit and f.get('__working') is not False for f in videos):
                        raise SystemExit(\(missingResolutionExit))
                if not video and (limit or (videos and mode != 'analysis')):
                    return []
                if not video:
                    return [audio] if audio else ([{}] if mode == 'analysis' else [])
                if not audio or audio is video or (
                        video.get('acodec') != 'none' and video.get('language') not in (None, '', 'und')
                        and video['language'] == audio.get('language') and _language(video) == _language(audio)
                        and _healthy(video) == _healthy(audio)):
                    return [video]
                # Role hints only, not a stream inventory.
                pair = [dict(video, acodec='none'), dict(audio, vcodec='none')]
                return tool._select_formats(pair, tool.build_format_selector('bv+ba'))
            _video_result = yt_dlp.YoutubeDL.process_video_result
            def _macease_video_result(self, entry, *args, **kwargs):
                spec = self.params.get('format')
                if isinstance(spec, str) and spec.startswith('macease-'):
                    _, mode, limit = spec.split('-')
                    self.format_selector = lambda ctx: _choose(self, ctx['formats'], entry, mode, int(limit))
                return _video_result(self, entry, *args, **kwargs)
            yt_dlp.YoutubeDL.process_video_result = _macease_video_result

        """

    static let compactMetadata = """
        if sys.argv[1:3] == ['yt_dlp', 'macease-nested']:
            from yt_dlp.utils import PlaylistEntries
            _macease_parents = tuple(map(int, sys.argv[3].split(',')))
            del sys.argv[2:4]
            _macease_requested_items = PlaylistEntries.get_requested_items
            def _macease_nested_items(self):
                level = self.ydl._playlist_level
                if 1 <= level <= len(_macease_parents):
                    yield from self[_macease_parents[level - 1]]
                else:
                    yield from _macease_requested_items(self)
            PlaylistEntries.get_requested_items = _macease_nested_items
        if sys.argv[1:3] == ['yt_dlp', 'macease-metadata']:
            import functools, itertools, json, yt_dlp
            from yt_dlp.utils import DownloadCancelled, PlaylistEntries
            options = yt_dlp.parse_options(sys.argv[3:])
            options.ydl_opts.update(quiet=False, logtostderr=True, extract_flat=False)
            fields = ('_type,id,title,webpage_url,duration,playlist_count,playlist_index,section_start,section_end,'
                      'height,width,ext,thumbnail,is_live,live_status,has_drm,macease_page_drm,vcodec,acodec,protocol').split(',')
            formats = 'height,width,ext,has_drm,vcodec,acodec,protocol'.split(',')
            def project(source, keys):
                return {key:source[key] for key in keys if source.get(key) is not None}
            class PlaylistLimit(DownloadCancelled): pass
            budget = \(selectionLimit)
            _macease_entries_items = PlaylistEntries.get_requested_items
            def _macease_bounded_items(self):
                global budget
                for pair in _macease_entries_items(self):
                    budget -= 1
                    if budget < 0: raise PlaylistLimit
                    yield pair
            PlaylistEntries.get_requested_items = _macease_bounded_items
            with yt_dlp.YoutubeDL(options.ydl_opts) as tool:
                try:
                    # Reuse selectors, never their selected formats.
                    tool.build_format_selector = functools.lru_cache(3)(tool.build_format_selector)
                    root = tool.extract_info(options.urls[0], download=False)
                    remaining = \(selectionLimit)
                    def compact(node, depth):
                        global remaining
                        if node is None: return None
                        raw = node.get('entries')
                        if node.get('__post_extractor'): tool.post_extract(node)
                        record = project(node, fields)
                        for key in ('id', 'title'):
                            if type(record.get(key)) is int: record[key] = str(record[key])
                        if raw is not None:
                            entries = raw if isinstance(raw, list) else list(itertools.islice(raw, remaining + 1))
                            remaining -= len(entries)
                            if remaining < 0: raise PlaylistLimit
                            record['entries'] = [compact(child, depth + 1) for child in entries] if depth < \(Limits.playlistDepth) else []
                        else:
                            offered = _renditions(node.get('formats') or [node], node.get('extractor_key'))
                            if node.get('formats') or not offered:
                                record['formats'] = [project(f, formats) for f in offered]
                            for key in ('subtitles', 'automatic_captions'):
                                if isinstance(tracks := node.get(key), dict):
                                    filtered = {lang:[{'ext':ext} for ext in sorted(
                                        {(t.get('ext') or '').lower() for t in (versions or ()) if isinstance(t, dict)}
                                        & {'srt','vtt'})] for lang,versions in tracks.items() if isinstance(lang, str)}
                                    filtered = {lang:versions for lang,versions in filtered.items() if versions}
                                    if filtered: record[key] = filtered
                        return record
                    record = compact(root, 0) if root is not None else ({} if tool._download_retcode == 0 else None)
                    retcode = tool._download_retcode
                except PlaylistLimit:
                    record = {'macease_playlist_limit': True}
                    retcode = 0
                print(json.dumps(record, separators=(',', ':')))
                sys.exit(retcode)

        """
}
