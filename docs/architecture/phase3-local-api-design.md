# Phase 3 设计说明：Python Local API 与 Agent Infrastructure

> 状态：设计稿（2026-12-30）。启动实现前需 Ryan 确认本设计，
> 尤其是 Local Bridge 的通道形态。红线不变：Flutter 是核心数据
> 唯一写入者；Python 绝不直连 SQLite；默认只读、最小权限、
> 笔记单独授权、无删除工具。

## 目标

在 Windows 端建立可测试、受认证的 Python 基础设施层，让外部
Agent（Phase 4 MCP）与内置 Reading Agent（Phase 5）通过统一
只读接口访问本地阅读数据。

## 组件与数据流

```
External Agent / MCP (Phase 4)
        │  stdio / localhost
Python Local API (FastAPI, /v1/*)
        │  Local Bridge（本机通道 + 随机 Token）
Flutter App（唯一写入者）
        │  ReadApiFacade（6 个只读工具，已实现）
SQLite (reading_tracker.db)
```

## Local Bridge 通道形态（待决策）

Flutter 侧需要暴露一个本机服务供 Python 调用。候选：

1. **Flutter 内嵌 HTTP server（dart:io HttpServer）**：仅绑
   127.0.0.1 + 随机端口，端口与 Token 写入 app support 目录的
   运行时文件（0600 等价权限），Python 启动时读取。
   优点：无新依赖、跨平台一致；缺点：App 未运行时不可用
   （这是预期行为——明确返回不可用，绝不回退读 .db）。
2. **命名管道 / Unix socket**：Windows 命名管道在 Dart 侧无
   现成支持，需 FFI，复杂度高，不推荐首期。

推荐方案 1。Flutter 未运行或 Token 不匹配时，Python API 返回
503 `bridge_unavailable`，不做任何降级读库。

## 安全基线

- 仅绑定 127.0.0.1；校验 Host 头与 Origin（拒绝浏览器跨站调用）。
- 每次 Flutter 启动生成高熵随机 Token；Python→Flutter 与
  外部→Python 两段分别认证，Token 不落日志。
- 请求超时（默认 10s）、错误码标准化（沿用 Facade 的
  `invalid_argument / not_found / permission_denied` 信封）。
- `notes_access` 独立授权由 Flutter 侧 PermissionService 强制，
  Python 层不缓存笔记正文。
- 日志只记 Request/Workflow ID、工具名、耗时、错误分类；
  严禁写入笔记正文、密钥、Token、书名以外的私人内容。

## API 形状（/v1）

- `GET /v1/health`：Bridge 可达性 + Flutter 版本，不需 Token。
- `POST /v1/tools/{name}`：透传 Facade 6 个只读工具
  （search_books / get_book_details / get_reading_history /
  get_reading_stats / search_notes / get_reading_plans），
  参数与返回与 Facade JSON 契约一致。
- 写操作首期不提供。Phase 5 的计划写入走单独的确认流设计，
  不在本阶段预埋后门。

## 工程结构（实现时）

```
agent/
  pyproject.toml        # FastAPI + Pydantic + pytest，版本锁定
  src/readnest_agent/
    api.py              # FastAPI 路由
    bridge.py           # Flutter Bridge 客户端（Token/超时/错误映射）
    auth.py             # 本机认证与 Origin/Host 校验
    logging_.py         # 结构化日志（脱敏）
  tests/                # pytest：假 Bridge 注入，未授权/非法来源拒绝
```

服务启停与状态指示集成到 Windows 设置页（Phase 3 后半）：
显示 Bridge 端口、Python 服务状态、一键启停。Python 运行时
打包方式（嵌入式解释器 vs 要求用户自装）需单独决策，
影响发行包体积与签名，列入待决策清单。

## 验收要点（实现阶段）

- pytest 全绿：未带 Token / 非法 Origin / Host 被拒绝；
  Flutter 关闭时返回 503 且不读 .db（测试断言无 sqlite 打开）。
- 6 个工具端到端（Python → 真 Flutter）各跑通一次并留记录。
- 日志抽查无笔记正文/密钥/Token。

## 待 Ryan 决策

1. Bridge 通道形态（推荐 Flutter 内嵌 HTTP，见上）。
2. Python 运行时打包方式（嵌入式 vs 用户自装 vs 仅源码）。
3. 是否首期就做设置页启停 UI，还是先命令行 + 状态只读展示。
