---
metraMemory: procedural
defaultContext: false
loadWhen:
  - ntfy
  - notify
  - phone push
  - operator reach
  - push notification
ceiling:
  - Topic is a secret; never commit ntfy.local.json or paste topic into tickets
  - Personal operator reach only; not coworker redistrib
---

# ntfy operator reach

Personal push channel so Metra (and agents on this desk) can ping the operator's phone. Portfolio-wide; not tied to one project.

## Setup

1. Install the ntfy app and stay on public `ntfy.sh` for v1 (Homelab self-host later: change `server` only).
2. Mint/config:

```powershell
cd C:\Projects\_meta
.\metra.ps1 notify init
.\metra.ps1 notify status
```

3. In the phone app, **Subscribe** to the topic (topic ≈ password). `init` prints the full topic and subscribe URL once; `status` and send results show a masked topic only. If you lost it, read `server` and `topic` from `%LOCALAPPDATA%\Metra\ntfy.local.json`.
4. Prove it:

```powershell
.\metra.ps1 notify test
```

Config lives at `%LOCALAPPDATA%\Metra\ntfy.local.json` (machine-local; never commit). Example shape: [docs/examples/ntfy.local.example.json](../examples/ntfy.local.example.json).

## Commands

```powershell
.\metra.ps1 notify status
.\metra.ps1 notify init                 # mint Metra-ops-* topic if missing
.\metra.ps1 notify init -Force          # remint (re-subscribe on phone)
.\metra.ps1 notify send "Need your eyes" -Project Colleague -Priority high
.\metra.ps1 notify test
```

## When agents may ping

Allowed (sparingly):

- Operator asked to be notified
- Blocked waiting on operator input
- Long job finished / approval needed

Not allowed:

- Routine chatter or every tool result
- Ticket `post` / `recommend` / `resolve` content
- Secrets, PATs, full dumps, or the topic URL in shared sinks

Prefer `Send-MetraNtfy -FailOpen` from automation so a down phone path does not fail the job.

## Homelab later

Self-host on a house box when ready: set `"server": "https://ntfy.<your-host>"` in the same local JSON; keep the topic. Homelab owns the server install; Metra owns the desk client.
