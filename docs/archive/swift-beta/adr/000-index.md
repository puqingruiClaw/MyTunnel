# Architecture Decision Records

This directory records MyTunnel's architecture decisions in [MADR](https://adr.github.io/madr/) format.

## Index

| # | Title | Status | Date |
| --- | --- | --- | --- |
| [001](001-ssh-wrapper.md) | Swift integration for SSH engine A | Accepted (historical Swift Beta decision) | 2026-07-29 |
| 002 | ProxyJump engine fallback policy | Planned (S4) | — |

## Status definitions

- **Proposed** means the decision is under discussion.
- **Accepted** means the decision is in effect.
- **Superseded by ADR-XXX** identifies a later decision that replaced this one.
- **Deprecated** marks an obsolete decision retained for audit purposes.

## Naming conventions

- Use the filename `NNN-kebab-case-topic.md`.
- Assign consecutive numbers and never reuse them. Keep superseded records and mark them `Superseded by ADR-XXX` at the top.
- Each ADR must include Context, Decision Drivers, Options, Decision, Consequences, and Rollback.
