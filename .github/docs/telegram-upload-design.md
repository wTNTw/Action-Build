# Telegram RichMessage upload

## Scope

Move Telegram publishing in the OnePlus, LG V60, and Release & Publish workflows from inline `curl` to one Python entry point using `pyTelegramBotAPI`. Follow [BakaSU #685](https://github.com/Baka-SU/BakaSU/pull/685) for the RichMessage format, not its APK build or local Bot API server setup.

## Interface and behavior

- Workflows continue to choose the release ZIP and, where applicable, package and name the optional ZRAM ZIP as before. The publisher receives those paths and existing build metadata; it does not decide which artifacts to publish.
- Send one RichMessage with document blocks for the kernel and optional ZRAM package, along with the existing build information, release link (where available), and backup warning. Use structured text blocks so build metadata is not interpreted as Markdown or HTML.
- Use the existing `TELEGRAM_BOT_TOKEN` and `TELEGRAM_CHAT_ID` with Telegram's hosted API. Attach ZIPs via multipart; do not add new secrets, a Bot API server, or an automatic fallback that could send duplicate posts. Hosted upload limits remain unchanged.
- Install a pinned RichMessage-capable SDK in an isolated environment. OnePlus can use its existing Action-Build checkout; LG V60 and Release & Publish use a separate checkout of only the uploader files at the workflow's revision.
- Skip publishing when a secret or the main asset is missing. Report upload or dependency failures without printing the token, request URL, or response body, and without failing an otherwise successful build or stopping OnePlus from triggering LG V60.

## Verification

Test the generated `sendRichMessage` request with the pinned SDK against a local fake Bot API: one document, two documents with correct names and bytes, metadata and release link, missing-secret skips, and sanitized failures. Validate all three workflow files and shell steps. Do not send to a real chat, push to a remote, or dispatch a workflow as part of verification.
