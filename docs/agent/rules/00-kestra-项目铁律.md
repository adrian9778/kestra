# 铁律（kestra 项目级）

> **来源**：`.workbuddy-ai/memory/MEMORY.md` 的 `## 0. 项目级铁律` 一节（会话自动注入）
> **性质**：快照，**非源**。改规则改源文件，改完重拍本文件。
> **适用范围**：仅 `90_PROJECTS/crsc/resource/kestra`

---

- 🚨🚨 **铁律：upstream 同步不得破坏既有定制，影响必入台账并提醒**（2026-12-30 定）：
  设计与开发时**优先用 override / 扩展点承载定制、少动 upstream 源文件**，并预先评估「将来同步 upstream 时是否会覆盖或破坏本功能」，列出冲突点与回归检查项。
  每次同步 upstream（merge / rebase / cherry-pick）后**必须逐项核查既有定制功能是否仍生效**；凡有影响或潜在影响，必须在**独立台账** `docs/agent/memory/YYYY-MM/YYYY-MM-DD-<主题>.md` 中写明「受影响功能 / 冲突文件 / 影响方式 / 处理或回归结论」，并在回复里主动提醒老板，**不许静默通过**。
  样板：`docs/agent/memory/2026-12/2026-12-30-crsc-menu-upstream同步影响台账.md`。
