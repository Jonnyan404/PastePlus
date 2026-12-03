#!/usr/bin/env python3
"""把 docs/release-notes/windows/<版本>.html 转成 GitHub Release 用的 Markdown。

版本说明只用 <h2> 标题、<h3> 分类和 <ul><li> 条目（见仓库根目录 AGENTS.md）。
<h2> 是版本标题，GitHub Release 已有标题，所以去掉；<h3> 变成 ###，<li> 变成 “- ”。
用法：release-notes-to-markdown.py <html 文件>，结果输出到标准输出。
"""
import html
import re
import sys


def convert(source: str) -> str:
    lines = []
    for tag, text in re.findall(r"<(h2|h3|li)>(.*?)</\1>", source, flags=re.S):
        text = html.unescape(re.sub(r"<[^>]+>", "", text)).strip()
        if tag == "h3":
            if lines:
                lines.append("")
            lines.extend([f"### {text}", ""])
        elif tag == "li":
            lines.append(f"- {text}")
    if not lines:
        raise SystemExit("版本说明里没有分类或条目")
    return "\n".join(lines) + "\n"


if __name__ == "__main__":
    with open(sys.argv[1], encoding="utf-8") as file:
        sys.stdout.write(convert(file.read()))
