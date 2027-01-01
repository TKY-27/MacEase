# ADR 0129. Four interface languages and plainer Japanese

Date: 2027-01-01

Status: Accepted

## Context

The interface shipped in English and Japanese. The owner asked for complete
Simplified Chinese and Korean, and for Japanese labels that say what a
control is for. ADR 0106 had chosen 墨消し for redaction because macOS
uses it, and a test required it. The owner found the word unnatural and
hard to understand.

## Decision

Add `zh-Hans` and `ko` to the String Catalogs of the app and the Finder
extension and to the language setting. Foundation chooses the language for
System. Languages without a translation, including Traditional Chinese,
show English.

Store the two preset names beside `en` and `ja`. Presets saved earlier lack
them. They show the bundled name while the English name is unedited and the
edited English name otherwise. Missing names stay missing on disk until the
person saves the preset, so a fallback is never mistaken for an edit.

Keep macOS terms as the default for Japanese. Use plain wording where the
macOS term does not explain the control:

| English | Before | Now |
|---|---|---|
| Redact (tool) | 墨消し | 一部を隠す |
| Redaction (item) | 墨消し | 隠す部分 |
| Redaction style | 墨消しのスタイル | 隠し方 |
| Prefix, Suffix | 接頭辞, 接尾辞 | 先頭に付ける文字, 末尾に付ける文字 |
| Finder extension | Finder拡張機能 | Finder機能拡張, as in System Settings |

The terms test now forbids 墨消し as well as マスク and requires the new
redaction wording. The audio and colour rules of ADR 0106 stay.

## Consequences

Every new string needs three translations before the completeness test
passes. The test also rejects values not marked as translated, placeholder
mismatches and Japanese kana in Chinese or Korean. The tests cannot judge
wording, so translations still need a fluent reader.

An app older than this change cannot import settings exported with Chinese
or Korean selected.
