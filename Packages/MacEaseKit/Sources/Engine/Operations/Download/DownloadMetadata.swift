import Foundation

extension MediaDownloader {
    static let compactMetadata = """
        if sys.argv[1:3] == ['yt_dlp', 'macease-metadata']:
            import json, yt_dlp
            options = yt_dlp.parse_options(sys.argv[3:])
            options.ydl_opts.update(quiet=False, logtostderr=True)
            fields = ('_type,id,title,webpage_url,duration,playlist_count,playlist_index,section_start,section_end,'
                      'height,width,ext,thumbnail,is_live,live_status,has_drm,macease_page_drm,vcodec,acodec,protocol')
            formats = 'height,width,ext,has_drm,vcodec,acodec,protocol'
            class PlaylistLimit(Exception): pass
            with yt_dlp.YoutubeDL(options.ydl_opts) as tool:
                root = tool.extract_info(options.urls[0])
                remaining = \(selectionLimit)
                def compact(node, depth):
                    global remaining
                    if node is None: return None
                    record = json.loads(tool.evaluate_outtmpl('%(.{' + fields + '})j', node))
                    if 'entries' in node:
                        entries = node['entries']
                        remaining -= len(entries)
                        if remaining < 0: raise PlaylistLimit
                        record['entries'] = [compact(child, depth + 1) for child in entries] if depth < \(Limits.playlistDepth) else []
                    else:
                        tool.post_extract(node)
                        if node.get('formats'):
                            record['formats'] = json.loads(tool.evaluate_outtmpl('%(formats.:.{' + formats + '})j', node))
                        for key in ('subtitles', 'automatic_captions'):
                            if tracks := node.get(key):
                                record[key] = {lang:[{'ext':ext} for ext in sorted({t.get('ext') for t in versions}
                                               & {'srt','vtt'})] for lang,versions in tracks.items()}
                    return record
                try: record = compact(root, 0)
                except PlaylistLimit: record = {'macease_playlist_limit': True}
                print(json.dumps(record, separators=(',', ':')))
                sys.exit(tool._download_retcode)

        """
}
