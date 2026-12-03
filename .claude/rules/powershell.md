---
paths:
  - "env-setup/**"
  - "**/*.ps1"
---
# PowerShell rules

- Passwords are **mandatory `[SecureString]` parameters with no default** (`[Parameter(Mandatory)][SecureString]$Password`); convert to plain text only at the point a cmdlet/API needs it, and never print it. No hardcoded passwords, tokens or keys, even for test users.
- No hardcoded domains: take `-Domain` (and derive DN/NetBIOS from it). `montanifarms.com` may appear only as the documented reference-lab default in parameter help text.
- Use `[CmdletBinding()]` and comment-based help with at least one example; add `-WhatIf`/`ShouldProcess` for destructive actions. Use `Set-StrictMode`/`$ErrorActionPreference = 'Stop'` the way neighboring scripts do.
- These scripts target Windows PowerShell on DC01/TOOL01/build01 and are **not runnable on this Linux workstation** (`pwsh` is not installed): review them carefully and say they were not executed.
- Test AD objects use the `Praxova*` naming (`PraxovaTest` OU, `svc-praxova-agent`). Update `env-setup/README.md` when parameters change.
