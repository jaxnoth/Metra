# Station updates

Metra installs and updates **Stations** (capability destinations) under the work root. Metra is the conductor; a Station is where the conversation train stops (TicketTracker, Codex today).

Surveyor is not a station. Metra product self-update (`MetraSetup.exe`) stays on GitHub Releases and is not this channel.

## Operator path (coworker)

1. Install Metra (Ops).
2. Open **Settings → About → Station Updates**.
3. Click **Check for updates** (same button as Metra/Ollama).
4. **Install** *TicketTracker Station* / *Codex Station* when shown, or **Update** when a newer release exists.
5. Optional: enable **Auto-update installed Stations** (default Off). Never overwrites a folder that contains `.git`.

CLI check (after client lands):

```powershell
cd C:\Projects\_meta
.\metra.ps1 station check
```

Cursor marketplace skills are optional procedure helpers. They are **not** the ship vehicle for TicketTracker or Codex.

## Identity agreement

Before publish / apply, these must agree (no optional leading `v` on the Universal Package version):

| Piece | Example |
|-------|---------|
| `station.package.json` `id` + `version` | `tickettracker` / `0.1.0` |
| Zip (+ `.sha256`) | `TicketTracker-0.1.0.zip` |
| Azure Artifacts Universal Package version | `0.1.0` |

Metra discovery refuses zip names that do not end with `-{version}.zip`. Apply refuses when staged `station.package.json` id/version disagree with the manifest station id or package version. Prerelease versions are ignored unless the manifest sets `includePrerelease: true`.

Manifest file names (locked): `config/stations.example.json` / `config/stations.json` - not companions.

## Credentials

| Role | Scope | Where |
|------|-------|-------|
| Consumer (Ops Station Updates) | Packaging **Read** only | Process `METRA_STATION_READ_PAT`, then User env, then `%LOCALAPPDATA%\Metra\station-read.local.json` |
| Publisher (maintainer pack) | Packaging **Read and Write** | Process `METRA_STATION_PUBLISH_PAT` only for the publish command |

Do not reuse `METRA_AZDO_PAT` (Code Read for `azdo` evidence). The publisher refuses when its token equals the consumer token. Never commit either token. Never put tokens in package contents, logs, or release records.

## Maintainer: publish a station release

Run this from the **station** repo after a ship coworkers should receive (also documented in that project's `AGENTS.md` / `README` / `docs/Station-Release.md`):

1. Bump `version` in the station's `station.package.json` (single version authority).
2. Pack:

```powershell
# TicketTracker
pwsh -File C:\Projects\TicketTracker\build\Pack-Release.ps1

# Codex
pwsh -File C:\Projects\Codex\build\Pack-Release.ps1
```

3. Publish the zip + `.sha256` as one immutable Universal Package version (refuses if the version already exists):

```powershell
$env:METRA_STATION_PUBLISH_PAT = '<packaging-read-write-pat>'
pwsh -File C:\Projects\_meta\packaging\Publish-MetraStationRelease.ps1 `
  -StationRoot C:\Projects\TicketTracker `
  -Organization <your-azdo-org> `
  -Project Sandbox `
  -Feed stations
```

Shared packer: [`packaging/Pack-MetraStationRelease.ps1`](../../packaging/Pack-MetraStationRelease.ps1). Publisher: [`packaging/Publish-MetraStationRelease.ps1`](../../packaging/Publish-MetraStationRelease.ps1).

## Manifest

- Example: `config/stations.example.json`
- Override: `config/stations.json` (gitignored if machine-local; copy from example when needed)

Discriminated `sourceType`:

| `sourceType` | Required fields |
|--------------|-----------------|
| `azdoUniversalPackage` | `azdoOrganization`, `azdoProject`, `feed`, `package` |
| `githubRelease` | `githubRepo` (`owner/name`) - legacy fail-closed only |

Also keep `id`, `registryName`, `assetNamePattern`, `enabled`. Optional: `includePrerelease` (default false).

## Preserve / machine state

Stations declare `preservePaths` in `station.package.json`. TicketTracker today preserves `config/settings.json` + `data` (matches current gitignore). Codex also preserves cache, edits, and `data/kb-sync/ledger.json`.

Preserve is **copy-forward only**. Metra never migrates preserved file schemas during Install/Update. If a station ledger or settings format evolves, that station owns migration at its own startup - not the updater.

**Roadmap (not this sprint):** migrate machine secrets to `config/settings.local.json` (shipped defaults stay in example/`settings.json`), then preserve `*.local.json` + `data` so updates never merge secrets into shipped defaults.

## Apply contract

| Step | Behavior |
|------|----------|
| Discovery | Azure Artifacts Universal Package versions + asset pattern + `.sha256` sidecar |
| Dev checkout | `.git` present => `dev_checkout` => installer refuses |
| Staging | `{Name}.__staging` under work root |
| Preserve | Paths from package `preservePaths` only (update path) |
| Swap | Active -> `{Name}.__previous`, staging -> active |
| Receipt | `station.version` + `station.install.json` |
| Rollback | On failure after swap, restore `__previous` when possible; active station stays if update fails before activation |

## Rollback window (cutover)

After moving station git and Ops to Azure DevOps: keep the former private GitHub repos read-only for **30 days**. Archive only after clean-clone evidence and a successful Ops resolve. Deletion is a later, separate confirm. Keep the previous stations manifest and Metra client commit id so a revert is a checkout of that commit plus the old manifest. An installed station keeps working when Azure DevOps is unreachable.

## Troubleshooting

| Symptom | Likely cause |
|---------|--------------|
| `authentication_required` / `package_unavailable` | Set `METRA_STATION_READ_PAT` or `station-read.local.json` (Packaging Read). Do not put tokens in `stations.json`. |
| Folder named `TicketTracker.__previous` left behind | Ops interrupted mid-swap. Prefer renaming `__previous` back to `TicketTracker` if the live folder is missing or corrupt. Delete `__staging` leftovers. |
| `dev_checkout` | Station folder has `.git`. Use git pull on a maintainer checkout; installer will not overwrite. |
| `checksum_failed` / `invalid_release` | Re-publish; do not reuse a broken version number (publish refuses existing versions). |

## Language

| Prefer | Avoid |
|--------|-------|
| Station | Portfolio station, companion product, satellite |
| Install TicketTracker Station | Install TicketTracker plugin |
| Station Updates | Companion updates |

## Accepted risk: archive link entries

Station apply extracts zips with `Expand-MetraStationZipSafe`. It checks every entry path for traversal before extraction, but it does not reject zip link or reparse-point entries. The .NET zip API used here does not expose entry attributes, so a link check would need a separate zip-header reader.

Accepted for now (operator decision, 2026-12-08): Windows zip extraction does not create symbolic links, and the staging folder is freshly created and removed on each apply. Revisit if station archives ever come from outside the publisher, or if extraction moves to a tool that materializes links.

## Related

- Decision 2026-11-30 Stations use Azure Artifacts Universal Packages
- [SECURITY.md](../../SECURITY.md) work stations note
- Station `docs/Station-Release.md` under TicketTracker / Codex
