# 诊断日志与导出

**Date:** 2026-08-13  
**Status:** Approved for implementation  
**Depends on:** 设置面板、Carbon 全局热键、截图 `start`

## Summary

默认开启一份有上限的本地诊断日志，记录启动、热键注册/按下、截图唤起和权限状态。设置里新增「诊断」页，用户可以导出一份纯文本发给开发者。

**这是排查工具，不是热键修复。** 不记剪贴板正文、待办、OCR 文本或截图像素。

## Product decisions

| Item | Choice |
|---|---|
| 开关 | 默认开；体积靠轮转兜住 |
| 入口 | 设置侧栏「诊断」，不塞进通用 |
| 导出 | 一份 `.txt`（头部快照 + 日志），`NSSavePanel` |
| 远程 | 不上报 |

## Storage

`~/Library/Application Support/PastePlus/Logs/app.log`，超过 512 KiB 轮转为 `app.log.1`，只留一份备份。旧 `launch.log` 不再写入，导出时若仍在则附在末尾。

## Events

只记闭环列表：session 头、每条 Carbon 注册结果、每次热键按下（含是否被 suppress）、`applyHotKeys` 结果、截图 start / 权限拒绝 / 采集失败、权限刷新、持久化 load / settings save 失败。

## Privacy

日志 API 只接受结构化字段。禁止把剪贴板、链接、待办标题、OCR 结果插进 message。
