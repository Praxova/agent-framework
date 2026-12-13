# Documentation Index

One line per folder or document. Status is taken from each document's own status line where one exists.

## Top-level documents

- [ARCHITECTURE.md](ARCHITECTURE.md): system architecture overview.
- [DEPLOYMENT.md](DEPLOYMENT.md): deployment guide.
- [DEV-QUICKREF.md](DEV-QUICKREF.md): developer quick reference (last updated 2026-02-27).
- [AGENT_CONFIG_INTEGRATION.md](AGENT_CONFIG_INTEGRATION.md): agent configuration integration with the admin portal.
- [WORKFLOW_DESIGNER_ENTITIES.md](WORKFLOW_DESIGNER_ENTITIES.md): workflow designer entity model.
- [TECHNICAL_DEBT.md](TECHNICAL_DEBT.md): technical debt register.
- [WINDOWS_CONTAINERS_PRIMER.md](WINDOWS_CONTAINERS_PRIMER.md): primer on Windows containers.
- [MCP-INFRASTRUCTURE-ANALYSIS.md](MCP-INFRASTRUCTURE-ANALYSIS.md): MCP infrastructure research (research complete, 2026-02-16).
- [TEST-DATA-STRATEGY.md](TEST-DATA-STRATEGY.md): test data strategy (planning, 2026-02-15).
- [../env-setup/seed-tickets/README.md](../env-setup/seed-tickets/README.md): seed tickets, the fixed ServiceNow regression set (seed, verify, cleanup; added 2026-12-13).
- [archive/PROXMOX-LAB-LAYOUT.md](archive/PROXMOX-LAB-LAYOUT.md): archived Feb 2026 LXC/Ollama lab plan (superseded).
- [archive/PROXMOX-SETUP-RUNBOOK.md](archive/PROXMOX-SETUP-RUNBOOK.md): archived Proxmox GPU-passthrough setup notes (Ollama LXC era).

## Architecture Decision Records ([adr/](adr/))

- [ADR-005](adr/ADR-005-windows-native-tool-server.md): Windows-native tool server. Accepted.
- [ADR-006](adr/ADR-006-admin-portal-config-service.md): Admin portal as config service. Accepted.
- [ADR-009](adr/ADR-009-llm-reasons-tools-execute.md): LLM reasons, tools execute. Accepted.
- [ADR-010](adr/ADR-010-visual-workflow-designer.md): Visual workflow designer. Accepted.
- [ADR-011](adr/ADR-011-composable-workflows-pluggable-triggers.md): Composable workflows and pluggable triggers. Accepted, implemented.
- [ADR-012](adr/ADR-012-dynamic-classification-training.md): Dynamic classification training. Accepted, implemented.
- [ADR-013](adr/ADR-013-human-in-the-loop-approval.md): Human-in-the-loop approval. Accepted, implemented.
- [ADR-014](adr/ADR-014-certificate-management-agent.md): Certificate management agent and internal PKI. Accepted; Part A implemented, Parts B and C post-launch.
- [ADR-015](adr/ADR-015-secrets-management-credentials.md): Secrets management and credentials. Accepted; Part A implemented, Parts B and C post-launch.
- [ADR-016](adr/ADR-016-tool-server-api-key-removal.md): Tool server API key removal. Accepted.
- [ADR-018](adr/adr-018-log-anomaly-agent.md): Log anomaly agent. Proposed.
- [ADR-019](adr/ADR-019-agent-quality-evaluation-loop.md): Agent quality evaluation loop. Proposed.
- [ADR-020](adr/ADR-020-asymmetric-operation-token-signing.md): Asymmetric operation-token signing, separate from the session JWT key. Proposed.
- [ADR-021](adr/ADR-021-protected-principals-and-action-approvals.md): Protected principals at the tool server (by directory attributes), and explicit action approvals for group and file changes (TD-020/021/022). Proposed; implemented, awaiting lab run.

## Folders

- [user-guide/](user-guide/): end-user and operator guide (getting started, installation, configuration, operations, reference, security).
- [security-phases/](security-phases/): phased security hardening plans (phases 1 to 5B).
- [security/](security/): security configuration notes (unseal configuration).
- [infra/](infra/): lab infrastructure runbooks (dev environment, Windows infra, AD CS integration).
- [testing/](testing/): test plans and backlogs (E2E security, TD-007, test automation).
- [test-scenarios/](test-scenarios/): demo and test scenarios.
- [demo/](demo/): demo environment hand-build runbook.
- [brand/](brand/): brand color palette.
- [prompts/](prompts/): historical build prompts; kept as a record, not maintained.
- [archive/](archive/): superseded documents (DEV-INFRASTRUCTURE, SPRINT_BACKLOG, DOC_TRIAGE).
