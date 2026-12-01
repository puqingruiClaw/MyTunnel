# Architecture Decision Records

本目录用 [MADR](https://adr.github.io/madr/) 风格记录 MyTunnel 的关键架构决策。

## 索引

| # | 标题 | 状态 | 日期 |
| --- | --- | --- | --- |
| [001](001-ssh-wrapper.md) | 选择 SSH 引擎 A 的 Swift 集成方式 | Accepted（Swift Beta 历史决策） | 2026-07-29 |
| 002 | ProxyJump 引擎兜底策略 | Planned (S4) | — |

## 状态语义

- **Proposed** — 起草中，尚未决策
- **Accepted** — 已决策，正在生效
- **Superseded by ADR-XXX** — 被后续 ADR 替换
- **Deprecated** — 决策已过时但保留以供审计

## 命名规范

- 文件名：`NNN-kebab-case-topic.md`
- ADR 编号连续、不复用；被替换的 ADR 保留原文档并在头部标注 `Superseded by ADR-XXX`
- 每份 ADR 必须包含：Context / Decision Drivers / Options / Decision / Consequences / Rollback
