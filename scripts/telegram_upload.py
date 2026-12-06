"""Publish kernel build artifacts as one Telegram RichMessage."""

import argparse
from contextlib import ExitStack
from datetime import datetime, timedelta, timezone
import os
from pathlib import Path
import sys
from urllib.parse import quote

from telebot import TeleBot, apihelper, types


def build_summary(mode, kernel, env):
    if mode == "release":
        release = env.get("RELEASE_NAME") or kernel.stem
        branch = env.get("BRANCH_NAME") or env.get("GITHUB_REF_NAME", "")
        title = f"BakaSU — {branch} Branch"
        rows = [
            ("Release", release),
            ("Model", env.get("RELEASE_MODEL", "")),
            ("KSU version", env.get("KSUVER", "")),
            ("Kernel", env.get("TKERNEL_VERSION", "")),
            ("SUSFS Commit", env.get("SUSFS_COMMIT_HASH", "")),
            ("Build Date", env.get("RELEASE_BUILD_DATE", "")),
        ]
    else:
        title = f"BakaSU — LG V60 ({env.get('GITHUB_REF_NAME', '')})"
        beijing = timezone(timedelta(hours=8), "CST")
        rows = [
            ("Device", env.get("DEVICE", "")),
            ("KSU version", env.get("KSUVER") or "NoKernelSU"),
            ("Build Date", datetime.now(beijing).strftime("%a %b %d %H:%M:%S %Z %Y")),
            ("📦", kernel.name),
        ]

    blocks = [types.InputRichBlockSectionHeading(text=types.RichTextBold(title), size=1)]
    for label, value in rows:
        blocks.append(types.InputRichBlockParagraph(text=[types.RichTextBold(f"{label}: "), value or "—"]))

    if mode == "release" and env.get("GITHUB_REPOSITORY"):
        server = env.get("GITHUB_SERVER_URL", "https://github.com").rstrip("/")
        url = f"{server}/{env['GITHUB_REPOSITORY']}/releases/tag/{quote(release, safe='')}"
        blocks.append(types.InputRichBlockParagraph(text=[types.RichTextUrl("🔗 Release page on GitHub", url)]))

    blocks.append(types.InputRichBlockParagraph(
        text="⚠️ 提示：刷入前请务必备份 boot 等关键分区。遇到问题请在群内回复本消息并附上日志。"
    ))
    return blocks


def main(argv=None):
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("mode", choices=("release", "lgv60"))
    parser.add_argument("kernel", type=Path)
    parser.add_argument("--zram", type=Path)
    args = parser.parse_args(argv)

    token = os.environ.get("TELEGRAM_BOT_TOKEN", "").strip()
    chat_id = os.environ.get("TELEGRAM_CHAT_ID", "").strip()
    if not token or not chat_id:
        print("Telegram credentials not configured. Skipping publish.")
        return 0
    if not args.kernel.is_file():
        print("Kernel ZIP not found. Skipping Telegram publish.")
        return 0

    paths = [args.kernel]
    if args.zram:
        if args.zram.is_file():
            paths.append(args.zram)
        else:
            print("Optional ZRAM ZIP not found. Publishing kernel only.")

    try:
        apihelper.READ_TIMEOUT = 350
        bot = TeleBot(token, threaded=False)
        with ExitStack() as stack:
            documents = []
            for path in paths:
                file = stack.enter_context(path.open("rb"))
                documents.append(types.InputRichBlockDocument(
                    document=types.InputMediaDocument(types.InputFile(file, file_name=path.name)),
                    caption=types.RichBlockCaption(text=path.name),
                ))
            message = types.InputRichMessage(
                blocks=documents + build_summary(args.mode, args.kernel, os.environ),
                skip_entity_detection=True,
            )
            bot.send_rich_message(chat_id, message)
    except apihelper.ApiTelegramException as error:
        code = error.error_code if type(error.error_code) is int else "unknown"
        print(f"Telegram rejected the upload (API code: {code}).", file=sys.stderr)
        return 1
    except Exception as error:
        # A request exception can contain a Bot API URL with the token in its path.
        print(f"Telegram upload failed ({type(error).__name__}).", file=sys.stderr)
        return 1

    print("Telegram RichMessage sent.")
    return 0


if __name__ == "__main__":
    sys.exit(main())
