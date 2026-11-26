# nopCommerce development: VS Code, native PostgreSQL, low RAM

How a nopCommerce checkout is set up on both machines: C# Dev Kit instead of Visual Studio, the
native PostgreSQL from [SETUP.md](SETUP.md) instead of SQL Server or a container, and the Visual
Studio buttons (Build, Rebuild, Clean, Run) as VS Code tasks. Written against nopCommerce 4.90 on
.NET 9; nothing here depends on which plugins or themes a checkout carries.

Every number below was measured on the laptop (i5-8365U, 16 GB) with a checkout of **115
projects, 106 of them plugins**.

| What | Where it comes from |
|---|---|
| .NET SDK, VS Code Insiders, Git | [SETUP.md](SETUP.md) stage 2 |
| PostgreSQL on port **5434**, data on the Dev Drive, Manual start, `tuning.sql` | [SETUP.md](SETUP.md) stage 2, *PostgreSQL (for nopCommerce)*, parts A and B |
| `DOTNET_gcServer=0`, NuGet cache on the Dev Drive | `install.ps1 -DevDrive D:` ([SETUP.md](SETUP.md) stage 3) |
| `pgstart` / `pgstop` | The PowerShell profile |
| The checkout's `.vscode\` folder | **This guide.** `config\shared\nopcommerce\vscode\`, copied by `install.ps1` |

## Why the `.vscode` folder lives in this repo

VS Code's Settings Sync carries *user* settings, not a workspace's `.vscode\` folder, and
nopCommerce's own `.gitignore` excludes `.vscode/`. Without this repo, nothing would move those
files to the other machine.

`config\shared\targets.ps1` doesn't name the checkout. It looks for every folder in `D:\Code` that
holds `src\NopCommerce.sln`, and gives each one the six files below. That keeps project names out
of this public repo, and it means a checkout cloned later is picked up by the next `install.ps1`
run.

| File | What it does |
|---|---|
| `settings.json` | Points C# Dev Kit at the solution, limits analysis to open files, keeps the file watcher out of `bin`, `obj`, `node_modules`, built plugins and `App_Data` |
| `tasks.json` | Build (Ctrl+Shift+B), Rebuild, Clean, Clean: deep, Run, Free RAM, PostgreSQL start/stop/status |
| `launch.json` | F5 and Ctrl+F5: build, then start `Nop.Web` on `http://localhost:5000` |
| `extensions.json` | Recommends C# Dev Kit, the PostgreSQL extension and the Tasks extension; marks IntelliCode for C# and Ionide as unwanted |
| `New-DevSlnf.ps1` | Writes a solution filter with only the plugins you name (see *Full solution or a filter*) |
| `Clean-Deep.ps1` | Deletes every `bin\`, `obj\` and built plugin — what Clean leaves behind |

`doctor.ps1` checks the four JSON files **semantically**, like the Terminal settings: extensions
write keys of their own into a workspace's `settings.json` (Ionide added
`FSharp.suggestGitignore` within minutes), and that isn't drift. `dotnet.defaultSolution` is
ignored entirely, because switching to a filter for a while is a normal local choice.
`install.ps1` still replaces the whole file when it differs, with a `.bak-<timestamp>` copy next to
it, as it does everywhere else.

## Setting up a checkout

### 1. Before you start

- [SETUP.md](SETUP.md) stages 2 and 3 are done, including **both** parts of the PostgreSQL section.
  In particular `postgresql.conf` says `port = 5434`, and `SHOW shared_buffers;` prints `256MB`.
- The .NET SDK the checkout's `global.json` asks for is installed. nopCommerce 4.90 targets
  `net9.0`; `dotnet --list-sdks` should show a 9.0 SDK.

### 2. Clone into `D:\Code`

Clone the nopCommerce repository into `D:\Code\<name>`, on the Dev Drive, with GitHub Desktop or
`git clone`. On the Dev Drive, Defender scans the checkout, the NuGet cache and the PostgreSQL data
in performance mode instead of real time, and a full build writes a lot of files.

### 3. Install the workspace files

```powershell
pwsh -File .\install.ps1 -WhatIf     # from this repo; should list six files under <checkout>\.vscode
pwsh -File .\install.ps1
```

`install.ps1` only finds a checkout that already exists, so run it after the clone. Re-running it
is how later changes to these files reach both machines.

### 4. Open it in VS Code

```powershell
code-insiders D:\Code\<name>
```

- Install the three extensions it recommends. **Tasks** (`actboy168.tasks`) is the one that puts
  Build / Rebuild / Clean / Run / Free RAM / PG start in the status bar.
- Settings Sync installs your extensions everywhere, so `unwantedRecommendations` can't switch
  anything off. If **Ionide for F#** or **IntelliCode for C# Dev Kit** is installed, use the gear
  icon → **Disable (Workspace)**. Ionide's language server measured **845 MB** in this checkout,
  which contains no F#.
- The status bar should say **Solution: NopCommerce.sln** and the project count. C# Dev Kit takes a
  while to load a solution of this size the first time.

### 5. Start PostgreSQL

**PG start** in the status bar, the **postgres: start** task, or `pgstart` in a terminal: one UAC
prompt. If the service stays stopped, `pgstart` prints the process holding the port. Stop it again
with `pgstop` when you're done; on the desktop `gameprep` does that too.

### 6. First build

**Build** (Ctrl+Shift+B). Every plugin builds straight into `src\Presentation\Nop.Web\Plugins\`,
and nopCommerce only finds plugins there, not in `src\Plugins\`.

- Measured: **5 min 54 s** for the full solution, **0 errors, 1,183 warnings**. The warnings are
  normal for nopCommerce plus a large set of plugins. An incremental build after changing one plugin
  file took **1 min 43 s**.
- Then press **Free RAM**. The Roslyn compiler server stays resident after a build: **526 MB**
  before, **15 MB** after `dotnet build-server shutdown`.

### 7. Install the store

Press **F5**. With no `App_Data\appsettings.json` yet, nopCommerce opens its install page.

1. Admin email and password: your choice.
2. **Database:** PostgreSQL. Tick **Enter raw connection string** and use:

   ```
   Host=localhost;Port=5434;Database=nop_dev;Username=postgres;Password=<postgres password>;Maximum Pool Size=20
   ```

   The form's own server-name fields assume port 5432. 5432 belongs to a project's Postgres
   container here (SETUP.md explains why), so without the raw string the installer connects to the
   container, or fails. `Maximum Pool Size=20` keeps the app well below `tuning.sql`'s
   `max_connections = 50`.
3. Tick **Create database if it doesn't exist**. Sample data is optional.
4. **Install.** The installer creates the schema, writes `App_Data\appsettings.json` and
   `App_Data\plugins.json`, and then **stops the site on purpose**: it asks the host to restart it,
   and when running from VS Code there is no host to do that.
5. Press **F5** again. Every built plugin is queued in `plugins.json` → `PluginNamesToInstall`, and
   they install during this start. Measured: **101 plugins, 66 s** to the first page. Check
   **Admin → Configuration → Local plugins**.

**Carrying the laptop's store over instead of installing fresh.** `appsettings.json` and
`plugins.json` are gitignored, so copy both from the laptop's `src\Presentation\Nop.Web\App_Data\`
along with a dump of the database. Restore the dump with the commands in [SETUP.md](SETUP.md)
stage 4, *nopCommerce database*. `appsettings.json` holds the connection string, password included,
so move it by USB or over the LAN, not through a repo. If the store keeps pictures on disk rather
than in the database, copy `wwwroot\images\` too.

## Day to day

| Visual Studio | VS Code |
|---|---|
| Build Solution | **Ctrl+Shift+B**, **Build** in the status bar, or right-click the solution in Solution Explorer → Build |
| Rebuild Solution | **Rebuild**, or right-click → Rebuild |
| Clean Solution | **Clean**, or right-click → Clean. **Clean: deep** (Run Task) also removes stale plugins |
| Start Debugging (F5) | **F5** — builds, starts, opens the browser |
| Start Without Debugging | **Ctrl+F5**, or **Run** in the status bar — no debugger attached, less RAM |
| Stop | **Shift+F5**, or the trash icon on the Run terminal |

- **Stop the site before building.** A running site locks the plugin DLLs in `Nop.Web\Plugins`,
  and the build fails with "file in use" errors.
- **Admin → Restart application stops the site, and it stays stopped.** Under IIS the host starts
  it again; from VS Code nothing does. The same goes for installing or uninstalling a plugin, which
  only takes effect at the next start. Start it again yourself.
- **Build the solution, not one plugin's `.csproj`.** Building a single plugin project on its own
  failed here with 559 errors from a shared plugin it references, while the solution built
  cleanly. **build: Nop.Web only** is fine for changes in the core projects.
- `-m:4` in the build tasks suits the laptop's 4 cores. The desktop's Ryzen 5 3600 has 6; change it
  in `config\shared\nopcommerce\vscode\tasks.json` if you want it faster there, at the cost of more
  MSBuild processes during the build.

## Full solution or a filter

C# Dev Kit loads every project in the solution it's given, and the site loads every *installed*
plugin, so both the editor's and the site's memory grow with the number of plugins. The default here
is the **full solution**, because it's the only way every plugin is built and installable.

When you only work on a few plugins, a solution filter makes the editor lighter:

```powershell
.\.vscode\New-DevSlnf.ps1 -Plugins Payments.Manual,FixedByWeightByTotal   # folder-name patterns
.\.vscode\New-DevSlnf.ps1 -Theme <name>        # everything App_Data\plugins_<name>.json lists
.\.vscode\New-DevSlnf.ps1                      # the five core projects only
```

Then set `dotnet.defaultSolution` to `src/NopCommerce.Dev.slnf` in `.vscode\settings.json` and
reload the window. Build, Rebuild and Clean read that setting, so they follow.

- Plugins the named ones reference are added on their own. A shared plugin that most others build
  against never needs naming.
- The filter goes into the checkout's `.git\info\exclude`, so it never shows in `git status`.
- **Plugins you don't build aren't on disk, so nopCommerce doesn't show them.** A plugin needs two
  things: its DLL in `Nop.Web\Plugins` (the build), and its name in `App_Data\plugins.json` as
  installed (the Install button, or the install page for a fresh store). A store installed from a
  filter only has the filter's plugins; building more later lists them as *not installed*.
- Dropping a plugin from the filter doesn't delete its old build from `Nop.Web\Plugins`.
  Uninstall it in the admin first, then **Clean: deep**.
- `install.ps1` puts `dotnet.defaultSolution` back to the full solution the next time it replaces
  `settings.json`.

## When something goes wrong

**The site stops during startup with `42P01: relation "public.<table>" does not exist`, right after
a fresh install or after clicking Install on a plugin.** The stack trace goes through
`MigrationManager.ApplyUpSchemaMigrations` and `NopDbStartup.ConfigureServices`. This is a plugin
bug, not a setup problem:

- A migration marked `[NopSchemaMigration]` runs at **every** startup, for every plugin that is
  loaded — including plugins only *queued* for install (`PluginNamesToInstall`).
- Queued plugins are installed *after* the schema migrations, so a plugin's own tables don't exist
  yet when its schema migration runs.
- A migration that checks only `Schema.Table("X").Column("Y").Exists()` sees "column missing" on a
  table that doesn't exist, runs `ALTER TABLE`, and PostgreSQL refuses. The error stops the process.

The fix belongs in the plugin: return early when `!Schema.Table("X").Exists()`. This is safe
because the plugin's install step creates the table with every column. A plain
`[NopMigration(..., MigrationProcessType.Update)]` only runs for plugins that are already
installed, so it doesn't need the check. Nothing needs cleaning up in the database: the failed
migration rolls back and isn't recorded, so it runs again at the next start.

**The install page can't connect, or `password authentication failed` for a password you know is
right.** It reached port 5432, which is a container's. Use the raw connection string with
`Port=5434`.

**Starting over with an empty store.** Stop the site, delete `App_Data\appsettings.json` and
`App_Data\plugins.json`, and press F5. Give the install page a **new** database name, or drop the
old database first. The PostgreSQL extension's context menu has no Drop, so right-click the server
→ **New Query**, connected to the `postgres` database, and run:

```sql
DROP DATABASE nop_dev WITH (FORCE);
```

PostgreSQL won't drop the database a session is connected to, which is why this runs from
`postgres`.

**The editor is slow or uses a lot of memory.** In order: disable Ionide and IntelliCode for the
workspace (step 4), press **Free RAM** after building, then consider a solution filter.
`doctor.ps1` shows where the RAM is going.

## Measurements

| What | Measured |
|---|---|
| Full solution build (115 projects) | 5 min 54 s, 0 errors, 1,183 warnings |
| Incremental build after one plugin file changed | 1 min 43 s |
| Compiler server (`VBCSCompiler`) left after a build | 526 MB → 15 MB with **Free RAM** |
| Ionide F# language server, in a repo with no F# | 845 MB |
| First start with 101 plugins queued for install | 66 s to the first page |
