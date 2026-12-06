# ADR 0096: Public-only download network

Date: 2026-12-07
Status: Accepted

## Context

Downloads accepted any HTTP(S) URL with a host and no credentials. The check
was syntactic: a page, redirect, API call, fragment, subtitle or thumbnail could
reach a loopback, private, link-local or other special-purpose address. The
Python helpers and FFmpeg open their own sockets, so a URL check in Swift
cannot see secondary requests or the address DNS actually returned. macOS
system proxies would also hide the real destination behind the proxy address.

## Decision

Launch yt-dlp and gallery-dl through one Python prefix (`PublicNetwork.launcher`)
that wraps `socket.connect`, `connect_ex` and `sendto` before the module runs.
Each call checks the numeric address being connected against one table
(`PublicNetwork.Ranges`) taken from the IANA IPv4 and IPv6 special-purpose
address registries: blocks that are not globally reachable are refused, as
are multicast, site-local and IPv4-compatible IPv6. The Python guard is
generated from the table the Swift checks use. IPv4-mapped and NAT64
(`64:ff9b::/96`) addresses are judged by their embedded IPv4 address. Other
socket families are refused. The refusal maps to one English and Japanese
explanation.

Helpers connect directly: yt-dlp gets `--proxy ""` and gallery-dl
`extractor.proxy-env=false`.

`validateURL` also rejects literal non-public addresses and `localhost`, so the
user sees the reason at once. Thumbnails are fetched by URLSession without
proxies, only after every address the host resolves to is public, on the first
request and on each redirect.

## Consequences

Redirects, embedded players, CDN hops and dual-stack answers keep working
when every connection goes to a public address. Sources on a LAN, an intranet
or behind a mandatory proxy are refused. The separately authorized local
sharing feature is unaffected. Thumbnails check resolution rather than the
connected address; a DNS answer that changes between check and connect is
limited by TLS hostname validation. Both guards read one table; a test checks
both against registry examples written separately from it, so a registry
addition needs a table and test update.
