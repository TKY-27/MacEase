# Architecture Decision Records

Each ADR captures a significant architectural, security, licensing, or UX choice made in MacEase — its context, the chosen design, and its trade-offs.

When a product or engineering decision changes, update **[../SPEC.md](../SPEC.md)**, add a dated entry to its `## Changelog`, and add the next numbered ADR (`NNNN-short-slug.md`) here rather than rewriting historical ADRs.

> [!TIP]
> Later ADRs occasionally refine or supersede earlier ones (noted in the **Notes** column below). When in doubt about current behavior, **[../SPEC.md](../SPEC.md)** always wins.

## Index

| ADR | Date | Decision | Notes |
| --- | --- | --- | --- |
| [0001](0001-finder-sync-with-url-scheme-transport.md) | 2026-10-20 | Finder Sync extension with a URL scheme transport | |
| [0002](0002-menu-file-through-sandbox-read-only-exception.md) | 2026-10-20 | Menu file read through a sandbox read-only exception | |
| [0003](0003-self-signed-distribution-without-notarization.md) | 2026-10-20 | Self-signed distribution without notarization | Hardened Runtime added in [0069](0069-hardened-runtime.md); signed installer in [0090](0090-verified-fresh-install.md) |
| [0004](0004-mit-license-and-dependency-policy.md) | 2026-10-20 | MIT license and dependency policy | Source-study rule updated by [0013](0013-flect-style-menu-first-direction.md); isolated CLI exceptions in [0052](0052-media-downloads-and-measured-progress.md), [0053](0053-audio-preservation-and-editing-stability.md), [0057](0057-local-toolkit-and-release.md), [0082](0082-staged-ffmpeg-decode-fallback.md) |
| [0005](0005-replace-in-place-with-trash-and-undo.md) | 2026-10-20 | Replace in place with Trash and undo | Default switched to Save as new file in [0013](0013-flect-style-menu-first-direction.md) |
| [0006](0006-build-system-and-ci.md) | 2026-10-20 | Build system and CI | |
| [0007](0007-same-name-replace-clones-into-staging.md) | 2026-10-20 | Same-name replace clones the original into staging | |
| [0008](0008-in-house-codec-tuning.md) | 2026-10-20 | In-house codec tuning | |
| [0009](0009-mp3-encoder.md) | 2026-10-20 | In-house MP3 encoder | Superseded by isolated LAME in [0053](0053-audio-preservation-and-editing-stability.md) |
| [0010](0010-platform-driven-operation-adjustments.md) | 2026-10-21 | Platform-driven adjustments to operations | |
| [0011](0011-commit-and-undo-stamps.md) | 2026-10-21 | Commit and undo stamps | |
| [0012](0012-gain-map-calibration-and-raster-decoding.md) | 2026-10-21 | Gain-map calibration and raster decoding | |
| [0013](0013-flect-style-menu-first-direction.md) | 2026-10-21 | Flect-style menu-first direction | |
| [0014](0014-document-and-structured-conversions.md) | 2026-10-21 | Bounded document and structured conversions | TOMLKit replaced by toml++ in [0016](0016-owned-toml-conversion.md); DOCX pictures added in [0109](0109-docx-pictures.md) |
| [0015](0015-media-conversion-preservation.md) | 2026-10-21 | Native media conversions and sequence preservation | |
| [0016](0016-owned-toml-conversion.md) | 2026-10-21 | Owned TOML conversion | Updated to TOML 1.1 / toml++ 3.5.1 in [0093](0093-toml-1-1-input.md) |
| [0017](0017-staging-recovery-and-termination-cleanup.md) | 2026-10-22 | Staging recovery and termination cleanup | |
| [0018](0018-structured-conversion-expansion-and-key-validation.md) | 2026-10-22 | Structured conversion expansion and key validation | |
| [0019](0019-image-property-loss-and-collision-policy.md) | 2026-10-21 | Image property loss and occupied output names | Embedded descriptions superseded by [0118](0118-descriptive-media-tags.md) |
| [0020](0020-durable-history-journal.md) | 2026-10-22 | Durable history journal | |
| [0021](0021-streamed-text-transforms.md) | 2026-10-22 | Streamed text transforms | |
| [0022](0022-metadata-expansion-and-sdr-input-guards.md) | 2026-10-22 | Metadata, expansion, and SDR input guards | |
| [0023](0023-native-audio-copy-timing.md) | 2026-10-22 | Native audio copy timing | |
| [0024](0024-container-audio-copy-timing.md) | 2026-10-22 | Container audio copy timing | |
| [0025](0025-complete-folder-archive-names.md) | 2026-10-22 | Complete folder names for archives | |
| [0026](0026-video-property-preservation.md) | 2026-10-22 | Video property preservation | Embedded descriptions superseded by [0118](0118-descriptive-media-tags.md) |
| [0027](0027-context-page-icon-family.md) | 2026-10-22 | Context Page icon family | |
| [0028](0028-release-readiness-checks.md) | 2026-10-23 | Release readiness checks | |
| [0029](0029-json-streaming-sort.md) | 2026-10-23 | Streaming JSON formatting and external sorting | |
| [0030](0030-v1-acceptance-hardware.md) | 2026-10-23 | v1.0.0 acceptance hardware | |
| [0031](0031-kernel-memory-measurement.md) | 2026-10-23 | Kernel memory measurements | |
| [0032](0032-bounded-natural-json-comparison.md) | 2026-10-23 | Bounded natural JSON comparison | |
| [0033](0033-mounted-finder-volumes.md) | 2026-10-23 | Finder monitoring across mounted volumes | |
| [0034](0034-activity-success-warnings.md) | 2026-10-23 | Activity warnings on successful files | Refined in [0064](0064-success-first-results.md) |
| [0035](0035-svg-comparison-and-zip-browser.md) | 2026-10-26 | SVG comparison and ZIP browser | Standalone SVG window removed in [0094](0094-remove-standalone-actions.md); ZIP browser retained |
| [0036](0036-v1.1-acceptance-exclusions.md) | 2026-10-26 | v1.1 acceptance exclusions | |
| [0037](0037-video-editing-and-folder-access.md) | 2026-10-28 | Video editing and folder access | |
| [0038](0038-v1.2-acceptance-exclusions.md) | 2026-10-28 | v1.2 acceptance exclusions | |
| [0039](0039-photo-video-editor.md) | 2026-10-30 | Shared photo and video editor | |
| [0040](0040-hatchzip-durable-extraction.md) | 2026-10-30 | Durable in-place HatchZip extraction | Updated in [0059](0059-hatchzip-runtime-update.md) and [0083](0083-in-process-archive-filters-and-legacy-names.md) |
| [0041](0041-single-source-segment-editor.md) | 2026-10-30 | Single-source segment editing and prepared previews | Multi-source joining added in [0043](0043-v2-organization-editing-and-recipes.md) |
| [0042](0042-v1.4-acceptance-exclusions.md) | 2026-10-30 | v1.4 acceptance exclusions | |
| [0043](0043-v2-organization-editing-and-recipes.md) | 2026-11-01 | Version 2 organization, editing and recipes | Finishing recipes retired in [0094](0094-remove-standalone-actions.md) |
| [0044](0044-v2-voiceover-acceptance.md) | 2026-11-01 | Version 2.0.0 VoiceOver acceptance | Superseded for v2.1+ by [0047](0047-v2.1-voiceover-scope.md) and [0048](0048-compression-latency-priority.md) |
| [0045](0045-v2.1-compression-and-ui-stabilization.md) | 2026-11-02 | Version 2.1 compression and UI stabilization | |
| [0046](0046-png-work-reuse.md) | 2026-11-02 | Reuse PNG work without changing search priority | |
| [0047](0047-v2.1-voiceover-scope.md) | 2026-11-02 | Version 2.1 VoiceOver scope | Extended to future work in [0048](0048-compression-latency-priority.md) |
| [0048](0048-compression-latency-priority.md) | 2026-11-02 | Prioritize compression latency within accepted memory | |
| [0049](0049-balanced-png-target-compression.md) | 2026-11-02 | Balance PNG target quality, resolution and latency | |
| [0050](0050-sign-release-dmg-container.md) | 2026-11-02 | Sign the release DMG container | |
| [0051](0051-activity-on-demand-by-default.md) | 2026-11-02 | Keep Activity hidden by default | Superseded by 2-second auto-show in [0052](0052-media-downloads-and-measured-progress.md) |
| [0052](0052-media-downloads-and-measured-progress.md) | 2026-11-05 | Media downloads and measured progress | Node replaced by QuickJS-NG in [0074](0074-smaller-bundled-runtimes.md). Activity timer replaced and format selection revised by [0117](0117-finder-focus-exterior-glass-downloads-and-sequential-rename.md) |
| [0053](0053-audio-preservation-and-editing-stability.md) | 2026-11-05 | Audio preservation and editing stability | |
| [0054](0054-familiar-editor-layouts-and-he-aac-decoding.md) | 2026-11-05 | Familiar editor layouts and HE-AAC decoding | |
| [0055](0055-fades-waveforms-shuttle-and-download-conveniences.md) | 2026-11-05 | Fades, waveforms, shuttle playback and download conveniences | |
| [0056](0056-matroska-audio-codec-delay.md) | 2026-11-05 | Matroska audio codec delay | |
| [0057](0057-local-toolkit-and-release.md) | 2026-11-05 | Local toolkit and v3.0 release | |
| [0058](0058-activity-dismissal-and-update-attention.md) | 2026-11-14 | Activity dismissal and update attention | Pending decisions and dismissal refined by [0117](0117-finder-focus-exterior-glass-downloads-and-sequential-rename.md) |
| [0059](0059-hatchzip-runtime-update.md) | 2026-11-14 | HatchZip runtime update | |
| [0060](0060-sequential-package-acceptance.md) | 2026-11-14 | Sequential package acceptance | |
| [0061](0061-editor-save-choice.md) | 2026-11-17 | Per-save editor output mode | |
| [0062](0062-single-services-item.md) | 2026-11-17 | Single Services item | |
| [0063](0063-finder-menu-primary-and-more.md) | 2026-11-17 | Finder menu primary groups and More | Replaced by user-arranged scopes in [0079](0079-user-arranged-finder-menu.md) |
| [0064](0064-success-first-results.md) | 2026-11-17 | Success-first results | |
| [0065](0065-update-window-and-finder-item.md) | 2026-11-17 | Update window and Finder item | |
| [0066](0066-download-and-editor-ux.md) | 2026-11-17 | Download and editor feedback | |
| [0067](0067-finder-preview-panel.md) | 2026-11-17 | Finder Preview panel | Overhauled to content-only in [0072](0072-finder-preview-overhaul.md) |
| [0068](0068-finder-automation-consent.md) | 2026-11-17 | Finder Automation consent before selection reads | |
| [0069](0069-hardened-runtime.md) | 2026-11-24 | Hardened Runtime with isolated runtime exceptions | Node JIT exception removed in [0074](0074-smaller-bundled-runtimes.md) |
| [0070](0070-editor-markup-in-source-canvas.md) | 2026-11-24 | Editor markup in source-canvas coordinates | |
| [0071](0071-editor-frame-tools-and-staged-reverse.md) | 2026-11-24 | Editor frame tools and staged reverse | |
| [0072](0072-finder-preview-overhaul.md) | 2026-11-24 | Setting-driven, content-only Finder Preview | Placement refined by [0095](0095-never-resize-finder-windows.md); header & collapse tab in [0106](0106-editing-ux-batch-two.md) |
| [0073](0073-finder-preview-html-trust.md) | 2026-11-24 | Finder Preview HTML trust and permissions | |
| [0074](0074-smaller-bundled-runtimes.md) | 2026-11-24 | Smaller bundled runtimes | Shared OpenSSL & stdlib pruning in [0111](0111-copy-path-unification-and-apple-silicon-hot-paths.md) |
| [0075](0075-stream-omission-consent.md) | 2026-11-24 | Consent for omitted streams and native MOV timecode | |
| [0076](0076-finder-storage-bar.md) | 2026-11-24 | Finder storage bar over Finder's status bar | |
| [0077](0077-forbid-external-media-references.md) | 2026-11-24 | Forbid external media references | |
| [0078](0078-dmg-install-window.md) | 2026-11-24 | DMG install window without Finder scripting | |
| [0079](0079-user-arranged-finder-menu.md) | 2026-11-24 | User-arranged Finder menu and menu file schema 4 | |
| [0080](0080-finder-commands-and-cross-volume-moves.md) | 2026-11-24 | Finder commands and cross-volume moves | Cut and Move Here removed in [0087](0087-remove-cut-and-move-here.md); Copy Path unified in [0111](0111-copy-path-unification-and-apple-silicon-hot-paths.md); exclusive publication retained |
| [0081](0081-hideable-menu-bar-item-and-update-switch.md) | 2026-11-24 | Hideable menu-bar item and automatic update switch | |
| [0082](0082-staged-ffmpeg-decode-fallback.md) | 2026-11-25 | Staged FFmpeg decode fallback | |
| [0083](0083-in-process-archive-filters-and-legacy-names.md) | 2026-11-25 | In-process archive filters and legacy entry names | |
| [0084](0084-preview-highlighting-and-hidden-characters.md) | 2026-11-25 | Finder Preview highlighting and hidden characters | |
| [0085](0085-preview-archive-contents.md) | 2026-11-25 | Archive contents in Finder Preview | |
| [0086](0086-default-for-content-that-cannot-be-kept.md) | 2026-11-25 | Default for content that cannot be kept | |
| [0087](0087-remove-cut-and-move-here.md) | 2026-12-03 | Remove Cut and Move Here | |
| [0088](0088-pane-like-finder-preview.md) | 2026-12-03 | Reserve a pane in Finder's footprint | Finder window resizing superseded by [0095](0095-never-resize-finder-windows.md) |
| [0089](0089-file-operations-from-jellykit.md) | 2026-12-03 | File operations chosen from JellyKit | JAR decompilation removed in [0094](0094-remove-standalone-actions.md) |
| [0090](0090-verified-fresh-install.md) | 2026-12-03 | Sign the release-specific installer | |
| [0091](0091-turn-on-finder-extension-in-place.md) | 2026-12-03 | Turn on the Finder extension in place | |
| [0092](0092-media-download-latency.md) | 2026-12-03 | Media download latency | |
| [0093](0093-toml-1-1-input.md) | 2026-12-03 | TOML 1.1 input | |
| [0094](0094-remove-standalone-actions.md) | 2026-12-07 | Remove standalone actions | Create Icon removed in [0111](0111-copy-path-unification-and-apple-silicon-hot-paths.md) |
| [0095](0095-never-resize-finder-windows.md) | 2026-12-07 | Never resize Finder windows | |
| [0096](0096-public-only-download-network.md) | 2026-12-07 | Public-only download network | |
| [0097](0097-self-contained-download-inputs.md) | 2026-12-07 | Self-contained download inputs | |
| [0098](0098-markup-palette-and-ink.md) | 2026-12-07 | Markup palette and ink | |
| [0099](0099-join-images.md) | 2026-12-07 | Join still images in Finder | |
| [0100](0100-reviewed-gallery-routes.md) | 2026-12-07 | Reviewed gallery routes and download failure reasons | |
| [0101](0101-redacted-pixels-before-resampling.md) | 2026-12-07 | Redacted pixels before resampling | Export repeatability condition updated by [0107](0107-photo-render-repeatability.md) |
| [0102](0102-untagged-mpeg-audio.md) | 2026-12-07 | Untagged MPEG audio identification | |
| [0103](0103-masked-output.md) | 2026-12-07 | Masked output | Embedded descriptions superseded by [0118](0118-descriptive-media-tags.md) |
| [0104](0104-editor-window-conventions.md) | 2026-12-07 | Editor window conventions | |
| [0105](0105-download-stall-budgets.md) | 2026-12-07 | Inactivity limits for download helpers | |
| [0106](0106-editing-ux-batch-two.md) | 2026-12-07 | Editing UX, second batch | Redaction term superseded by [0129](0129-four-interface-languages.md). Preview collapse and focus refined by [0117](0117-finder-focus-exterior-glass-downloads-and-sequential-rename.md) |
| [0107](0107-photo-render-repeatability.md) | 2026-12-07 | Photo render repeatability | |
| [0108](0108-tint-direction.md) | 2026-12-07 | Tint direction | |
| [0109](0109-docx-pictures.md) | 2026-12-07 | Pictures in DOCX to PDF | |
| [0110](0110-verification-boundaries.md) | 2026-12-12 | Verification boundaries | |
| [0111](0111-copy-path-unification-and-apple-silicon-hot-paths.md) | 2026-12-12 | Copy Path unification, Create Icon removal, and Apple Silicon hot paths | |
| [0112](0112-download-queue-and-finder-preview.md) | 2026-12-14 | Independent download queues and Finder preview placement | Refines 0095 and 0106. Interior placement superseded by [0117](0117-finder-focus-exterior-glass-downloads-and-sequential-rename.md) |
| [0113](0113-video-color-and-prores.md) | 2026-12-14 | Video color and ProRes fallback | |
| [0114](0114-gain-map-compatibility.md) | 2026-12-14 | RGB gain maps and masked SDR photos | Refines 0012 and 0103 |
| [0115](0115-aac-priming.md) | 2026-12-14 | Signal encoder delay in native AAC output | |
| [0116](0116-matroska-aac-preroll.md) | 2026-12-14 | Preserve Matroska AAC-LC preroll in native output | Refines 0056 |
| [0117](0117-finder-focus-exterior-glass-downloads-and-sequential-rename.md) | 2026-12-26 | Finder focus, exterior preview, downloads and sequential rename | Preserves 0095 and the download queues in 0112 |
| [0118](0118-descriptive-media-tags.md) | 2026-12-27 | Omit descriptive media tags | Revises 0019, 0026, 0053, 0082 and 0103 |
| [0119](0119-trim-before-download.md) | 2026-12-29 | Select video sections before download | Extends 0117 |
| [0120](0120-finder-menu-gestures.md) | 2026-12-31 | Finder menu gestures and requested windows | Refines 0117 |
| [0121](0121-finder-search-and-saved-workflows.md) | 2026-12-31 | Finder search and saved workflows | Keeps the retirement in 0094 |
| [0122](0122-finder-selection-size.md) | 2026-12-31 | Combined file size in the Finder storage bar | Refines 0076 |
| [0123](0123-daily-and-device-checks.md) | 2026-12-31 | Daily checks and device acceptance | Preserves 0060 |
| [0124](0124-finder-preview-and-download-queue.md) | 2026-12-31 | Restoring Finder windows and keeping analyzed downloads | Refines 0112, 0117 and 0120 |
| [0125](0125-media-quality-and-repeated-work.md) | 2026-12-31 | Audio quality and repeated media work | Refines 0010, 0053 and 0117 |
| [0126](0126-bounded-preview-and-media-work.md) | 2026-12-31 | Finder selection, compression and download scheduling | Refines 0120–0122, 0124 and 0125 |
| [0127](0127-reusing-preview-and-selection-work.md) | 2027-01-01 | Reusing preview and selection work | Refines 0120–0122 and 0124–0126 |
| [0128](0128-office-exports.md) | 2027-01-01 | Offline Office exports | Extends 0014 and preserves 0109 |
| [0129](0129-four-interface-languages.md) | 2027-01-01 | Four interface languages and plainer Japanese | Revises the redaction term in 0106 |
