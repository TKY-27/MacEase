import Foundation

extension MediaDownloader {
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
            import itertools, json, yt_dlp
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
                    root = tool.extract_info(options.urls[0])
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
                            if node.get('formats'):
                                record['formats'] = [project(f, formats) for f in node['formats'] if isinstance(f, dict)]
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
