# DDIDB

**DDIDB** is a server-side database library for [Garry's Mod](https://store.steampowered.com/app/4000/Garrys_Mod/). It provides a shared callback-based API for SQLite and MySQL, with support for `mysqloo` and `tmysql4`.

<blockquote>
  <strong>Current version: 1.2.0</strong><br>
  This documentation describes the 1.2.0 implementation in <code>ddidb.lua</code>.
</blockquote>

## Features

- SQLite support built into Garry's Mod.
- Optional MySQL support through `mysqloo` or `tmysql4`.
- Multiple independent database connections.
- Callback-based queries and CRUD helpers.
- `?` parameter placeholders for query values.
- Transactions with sequential query execution and automatic rollback on failure.
- Automatic MySQL reconnection with bounded exponential backoff and jitter.
- Connection health checks and query/connection timeouts.
- Optional table prefixes and strict identifier/WHERE validation.
- Connection state and diagnostic information.
- Compatibility facade for the default connection.

## Requirements

- A Garry's Mod dedicated server.
- Server-side Lua execution.
- For MySQL only: a compatible `mysqloo` or `tmysql4` binary for the server OS and architecture.

SQLite does not require an additional binary.

### MySQL modules

Install one compatible module in:

```text
garrysmod/lua/bin/
```

DDIDB checks for the platform-specific files:

| Platform | MySQLOO | TMySQL4 |
|---|---|---|
| Windows 64-bit | `gmsv_mysqloo_win64.dll` | `gmsv_tmysql4_win64.dll` |
| Windows 32-bit | `gmsv_mysqloo_win32.dll` | `gmsv_tmysql4_win32.dll` |
| Linux 64-bit | `gmsv_mysqloo_linux64.dll` | `gmsv_tmysql4_linux64.dll` |
| Linux 32-bit | `gmsv_mysqloo_linux.dll` | `gmsv_tmysql4_linux.dll` |

Downloads:

- [MySQLOO releases](https://github.com/FredyH/MySQLOO/releases)
- [TMySQL4 releases](https://github.com/SuperiorServers/gm_tmysql4/releases)

The preferred driver can be selected with `PreferredModule = 'mysqloo'` or `PreferredModule = 'tmysql4'`. DDIDB tries the preferred driver first and then the other available driver.

## Installation

1. Download `ddidb.lua` from this repository.
2. Place it in a server-side Lua location that your addon can include.
3. Include it on the server before calling the DDIDB API.
4. Initialize the default connection, or create a named connection with `DDIDB:Connect`.

Example include:

```lua
if (not DDIDB) then
    include('path/to/ddidb.lua')
end
```

The exact include path depends on where you install the file. Do not include the library on the client.

## Quick start: SQLite

SQLite is selected when `Enable` is `false` or omitted.

```lua
local initialized = DDIDB:Initialize({
    Enable = false,
    Debug = false
})

if (not initialized) then
    ErrorNoHalt('[MyAddon] DDIDB initialization failed\n')
    return
end

DDIDB:WaitForConnection(function(connected)
    if (not connected) then
        ErrorNoHalt('[MyAddon] Database is unavailable\n')
        return
    end

    DDIDB:CreateTable('players', [[
        id INTEGER PRIMARY KEY AUTO_INCREMENT,
        steamid VARCHAR(32) NOT NULL UNIQUE,
        name VARCHAR(64) NOT NULL,
        credits INTEGER NOT NULL DEFAULT 0
    ]], function(created)
        if (not created) then
            ErrorNoHalt('[MyAddon] Could not create players table\n')
            return
        end

        local steamID = 'STEAM_0:1:123456'

        DDIDB:Insert('players', {
            steamid = steamID,
            name = 'Example Player',
            credits = 100
        }, function(result)
            print('[MyAddon] Inserted row ID:', result.lastID)

            DDIDB:Select('players', { 'id', 'name', 'credits' }, 'steamid = ?', { steamID }, nil, 1, function(data)
                local playerData = data.results and data.results[1]
                if playerData then
                    print(playerData.name, playerData.credits)
                end
            end)
        end)
    end)
end)
```

`WaitForConnection` calls back immediately when SQLite is ready. With MySQL, it waits until the connection becomes ready or the timeout expires. Put database-dependent setup inside this callback so the same code works with either backend.

## MySQL configuration

Keep credentials in a server-only configuration file. Never put real database credentials in client files, public repositories, or distributed Workshop content.

```lua
local mysqlConfig = {
    Enable = true,

    Host = '127.0.0.1',
    Port = 3306,
    User = 'gmod_user',
    Password = 'CHANGE_ME',
    Database = 'gmod',

    PreferredModule = 'tmysql4',
    FallbackToSQLite = false,

    Debug = false
}

local initialized = DDIDB:Initialize(mysqlConfig)
if (not initialized) then
    ErrorNoHalt('[MyAddon] Could not start DDIDB MySQL connection\n')
    return
end

DDIDB:WaitForConnection(function(connected)
    if connected then
        print('[MyAddon] Connected through:', DDIDB:GetDriver())
    else
        ErrorNoHalt('[MyAddon] MySQL did not become ready\n')
    end
end, 30)
```

### SQLite fallback behavior

`FallbackToSQLite` defaults to `true`. It is used only when MySQL was requested but no supported MySQL module could be loaded.

It does **not** switch to SQLite when a loaded MySQL driver cannot connect to the database. In that case DDIDB reports the connection failure and continues its automatic reconnect process.

If MySQL is required for your addon, set `FallbackToSQLite = false` so a missing module does not silently start a separate SQLite database.

## Configuration reference

All options are optional. Defaults below are taken from the 1.2.0 implementation.

| Option | Default | Description |
|---|---:|---|
| `Enable` | `false` | Use MySQL when `true`; otherwise use SQLite. |
| `Host` | `'localhost'` | MySQL host. |
| `Port` | `3306` | MySQL port. |
| `User` | `'root'` | MySQL username. Set this explicitly on production servers. |
| `Password` | `''` | MySQL password. Keep it server-side. |
| `Database` | `'gmod'` | MySQL database name. |
| `PreferredModule` | `'tmysql4'` | Preferred driver: `tmysql4` or `mysqloo`. |
| `FallbackToSQLite` | `true` | Use SQLite if no supported MySQL module can be loaded. |
| `Debug` | `false` | Enable verbose diagnostic logging. |
| `Prefix` | `''` | Prefix used by table helpers when `UsePrefix` is enabled. |
| `UsePrefix` | `false` | Apply `Prefix` to table names passed to table helpers. |
| `StrictIdentifiers` | `false` | Validate identifiers, `ORDER BY`, and `WHERE` expressions in helper methods. |
| `RequireWhereForWrites` | `false` | Reject `Update` and `Delete` calls without a non-empty `WHERE`. |
| `ConnectionTimeout` | `15` | MySQL connection-attempt timeout in seconds. |
| `QueryTimeout` | `30` | MySQL query timeout in seconds; `0` disables it. |
| `HealthCheckInterval` | `60` | MySQL health-check interval in seconds; `0` disables it. |
| `ReconnectBaseDelay` | `2` | Initial automatic reconnect delay in seconds. |
| `ReconnectMaxDelay` | `30` | Maximum automatic reconnect delay in seconds. |
| `ReconnectJitter` | `0.2` | Random reconnect-delay variation, clamped to `0`–`1`. |
| `MaxDeferredQueries` | `1000` | Maximum regular `Query` calls deferred while a transaction is active. |
| `MaxTransactionQueries` | `1000` | Maximum statements accepted by `QueueQuery` in one transaction. |
| `TransactionTimeout` | `60` | Maximum transaction duration in seconds; `0` disables it. |

**Important:** MySQL automatic reconnection is always enabled in 1.2.0. The legacy options `AutoReconnect` and `MaxReconnectAttempts` are ignored. Reconnection uses `ReconnectBaseDelay`, `ReconnectMaxDelay`, and `ReconnectJitter`.

`UsePrefix`, `StrictIdentifiers`, and `RequireWhereForWrites` are opt-in to avoid changing legacy table names or query behavior unexpectedly. Review existing table names before enabling prefixes.

## Multiple connections

Version 1.2.0 can manage multiple isolated connections. Each named connection has its own driver handle, state, query queues, transaction state, reconnect lifecycle, and diagnostics.

The default connection remains available through the familiar `DDIDB:Initialize(...)` API.

```lua
-- Create an independent connection named "analytics".
local analytics, started = DDIDB:Connect('analytics', {
    Enable = true,
    Host = '127.0.0.1',
    Port = 3306,
    User = 'analytics_user',
    Password = 'CHANGE_ME',
    Database = 'analytics',
    FallbackToSQLite = false
})

if (not analytics or not started) then
    ErrorNoHalt('[MyAddon] Could not start analytics connection\n')
    return
end

analytics:WaitForConnection(function(connected)
    if (not connected) then
        ErrorNoHalt('[MyAddon] Analytics database is unavailable\n')
        return
    end

    analytics:Query('SELECT 1', nil, function(result)
        print('[MyAddon] Analytics connection is ready:', result.status)
    end)
end, 30)
```

Connection manager methods:

```lua
local connection = DDIDB:GetConnection('analytics')
local diagnostics = DDIDB:GetConnections()

-- Disconnect and remove a named connection.
DDIDB:Disconnect('analytics')
```

Notes:

- `DDIDB:Connect(name, config)` returns `connection, initialized`.
- The name `default` is reserved for `DDIDB:Initialize(config)`.
- An existing name is never replaced implicitly. Disconnect it before reusing the name.
- `DDIDB:GetConnection()` or `DDIDB:GetConnection('default')` returns the default connection.
- `DDIDB:GetConnections()` returns diagnostic snapshots keyed by connection name.
- `DDIDB:Disconnect(name)` removes only that named connection.
- A connection object exposes the same query, CRUD, transaction, state, and diagnostic methods as the default facade.

## Queries and parameters

Use `?` placeholders for **values**:

```lua
local steamID = 'STEAM_0:1:123456'

DDIDB:Query('SELECT id, name, credits FROM players WHERE steamid = ?', { steamID }, function(result)
    for _, row in ipairs(result.results or { }) do
        print(row.id, row.name, row.credits)
    end
end, function(message, errorCode)
    ErrorNoHalt('[MyAddon] Query failed (' .. tostring(errorCode) .. '): ' .. message .. '\n')
end)
```

Supported parameter values:

- Strings
- Finite numbers
- Booleans (`true` becomes `1`, `false` becomes `0`)
- `DDIDB.NULL` for SQL `NULL`

Parameters must be a dense, one-based Lua array. Do not use `nil` as an array value. The number of `?` placeholders must match the number of parameters.

This is a portable placeholder-substitution API. It is **not** a server-side prepared-statement API. DDIDB escapes string values for the active backend before inserting them into the query.

Placeholders are for values, not SQL identifiers. Table names, column names, and SQL structure must come from trusted code.

```lua
DDIDB:Query('UPDATE players SET name = ?, credits = ? WHERE steamid = ?', { 'New Name', 250, steamID }, function(result)
    print('Rows changed:', result.affected)
end, onDatabaseError)

DDIDB:Insert('players', {
    steamid = steamID,
    name = DDIDB.NULL,
    credits = 0
}, function(result)
    print('Inserted row ID:', result.lastID)
end, onDatabaseError)
```

### Query result format

Successful query callbacks receive a result table:

```lua
{
    status = true,
    affected = 1,
    lastID = 42,
    results = { }
}
```

- `status`: whether the operation succeeded.
- `affected`: affected row count where the backend provides it.
- `lastID`: inserted row ID where available; otherwise `0`.
- `results`: returned rows, or an empty table for statements that do not return rows.

SQLite callbacks may run immediately. MySQL callbacks run when the driver completes the operation. Write code that does not depend on callback timing.

## CRUD helpers

### Insert

```lua
DDIDB:Insert('players', {
    steamid = steamID,
    name = 'Example Player',
    credits = 100
}, function(result)
    print('Inserted:', result.status, result.lastID)
end, onDatabaseError)
```

### Select

```lua
DDIDB:Select('players', { 'id', 'name', 'credits' }, 'credits >= ?', { 100 }, 'credits DESC', 20, function(result)
    for _, row in ipairs(result.results or { }) do
        print(row.name, row.credits)
    end
end, onDatabaseError)
```

Pass `nil` for `columns` to select all columns. The `whereParams` array supplies values for placeholders in `whereClause`.

### Update and delete

```lua
DDIDB:Update('players', {
    credits = 250
}, 'steamid = ?', { steamID }, function(result)
    print('Updated rows:', result.affected)
end, onDatabaseError)

DDIDB:Delete('players', 'steamid = ?', { steamID }, function(result)
    print('Deleted rows:', result.affected)
end, onDatabaseError)
```

An empty `WHERE` is allowed by default and can affect every row. DDIDB logs a warning for such writes. Set `RequireWhereForWrites = true` to reject `Update` and `Delete` calls without a non-empty `WHERE`.

### Count and find by ID

```lua
DDIDB:Count('players', 'credits >= ?', { 100 }, function(result)
    print('Matching players:', result.count)
end, onDatabaseError)

DDIDB:FindByID('players', 42, 'id', function(row)
    if row then
        print('Found player:', row.name)
    end
end, onDatabaseError)
```

`Count` calls back with `{ status, count }`. `FindByID` calls back with one row or `nil`.

## Table helpers

```lua
DDIDB:TableExists('players', function(exists)
    print(exists and 'Players table exists' or 'Players table is missing')
end)

DDIDB:CreateTable('players', [[
    id INTEGER PRIMARY KEY AUTO_INCREMENT,
    steamid VARCHAR(32) NOT NULL UNIQUE,
    name VARCHAR(64) NOT NULL
]], function(success)
    print('Table created or already exists:', success)
end)

DDIDB:AddColumn('players', 'last_seen', 'INTEGER NOT NULL DEFAULT 0', function(success)
    print('Column setup:', success)
end)
```

`TableExists` calls back with a boolean. `CreateTable` and `AddColumn` call back with `true` or `false`.

For SQLite, `CreateTable` converts the supported inline `INTEGER PRIMARY KEY AUTO_INCREMENT` form to SQLite's `INTEGER PRIMARY KEY AUTOINCREMENT`. `AddColumn` cannot add an `AUTO_INCREMENT` column on SQLite.

## Transactions

Use `BeginTransaction`, add statements with `QueueQuery`, then commit or roll back.

```lua
local senderSteamID = 'STEAM_0:1:123456'
local recipientSteamID = 'STEAM_0:1:654321'

if (not DDIDB:BeginTransaction()) then
    return
end

DDIDB:QueueQuery('UPDATE players SET credits = credits - ? WHERE steamid = ?', { 50, senderSteamID }, nil, onDatabaseError)
DDIDB:QueueQuery('UPDATE players SET credits = credits + ? WHERE steamid = ?', { 50, recipientSteamID }, nil, onDatabaseError)

DDIDB:CommitTransaction(function(success, results)
    if success then
        print('Transfer committed. Executed queries:', results and #results or 0)
    else
        print('Transfer failed and was rolled back.')
    end
end)
```

To roll back manually:

```lua
DDIDB:RollbackTransaction(function(success)
    print('Transaction committed:', success)
end)
```

Only statements sent through `QueueQuery` are included in the active transaction. A regular `DDIDB:Query` made while a transaction is active is deferred until that transaction finishes. `QueueQuery` runs directly through `Query` when no transaction is active.

If a queued statement fails, DDIDB attempts to roll back the transaction. The transaction finalizer receives `(success, results)`. A rollback finalizer receives `false`.

## Prefixes and strict validation

```lua
DDIDB:Initialize({
    Enable = false,
    Prefix = 'myaddon_',
    UsePrefix = true,
    StrictIdentifiers = true,
    RequireWhereForWrites = true
})

print(DDIDB:TableName('players')) -- myaddon_players
```

When `UsePrefix = true`, the prefix is applied by table helper methods. It is not a general SQL parser and does not rewrite arbitrary SQL passed to `Query`.

When `StrictIdentifiers = true`, DDIDB validates table and column identifiers, selected columns, `ORDER BY`, and `WHERE` expressions in the helper methods. Strict `WHERE` mode accepts simple identifiers, supported operators, keywords, and `?` placeholders; SQL functions, comments, quoted literals, and SQL structure keywords are rejected.

Enable these options deliberately and test existing queries before deploying them.

## Connection state and diagnostics

```lua
print('Connected:', DDIDB:IsConnected())
print('State:', DDIDB:GetState())
print('Driver:', DDIDB:GetDriver())
print('MySQL:', DDIDB:IsMySQL())

PrintTable(DDIDB:GetDiagnostics())
PrintTable(DDIDB:GetConnections())
```

Possible connection states include:

- `DISCONNECTED`
- `CONNECTING`
- `READY`
- `RECONNECTING`

`GetDriver()` returns `sqlite`, `mysqloo`, or `tmysql4`.

`GetDiagnostics()` returns a snapshot containing the connection state, initialization status, backend, selected driver, initialization count, and last caller of `Initialize()`.

Set `Debug = true` to enable verbose logs. Query diagnostics include a normalized error code, backend, driver, query kind, and failure stage. SQL text and parameter values are intentionally redacted.

The query error callback receives `(message, errorCode)`. Use it when the addon needs to react to a failed query.

## Shutdown

A named connection can be explicitly shut down and removed:

```lua
DDIDB:Disconnect('analytics')
```

The default connection cannot be removed from the manager. It can be reconfigured with `DDIDB:Initialize(config)`. A connection object also exposes `connection:Shutdown()`.

## Migration from 1.1.0 to 1.2.0

- Replace the old core file with the 1.2.0 `ddidb.lua`.
- Existing default-connection calls such as `DDIDB:Initialize`, `DDIDB:Query`, `DDIDB:Insert`, and the other query helpers remain available.
- Multiple named connections are new in 1.2.0: use `DDIDB:Connect(name, config)` and keep the returned connection object.
- `AutoReconnect` and `MaxReconnectAttempts` are legacy options and are ignored. Automatic MySQL reconnection is now always enabled; configure its delays with `ReconnectBaseDelay`, `ReconnectMaxDelay`, and `ReconnectJitter`.
- Do not assume that a missing MySQL driver and a failed MySQL network connection have the same fallback behavior. `FallbackToSQLite` applies only when no supported driver can be loaded.
- Prefixing and strict validation remain disabled by default, preserving the previous default behavior.

### Migration helper module

The core `ddidb.lua` file does not define `DDIDB.Migration`. The repository's separate `migration.lua` file is an optional extension and must be included separately if you intend to use its migration API. Do not assume that loading `ddidb.lua` alone registers `DDIDB.Migration`.

## API reference

### Manager

| Method | Description |
|---|---|
| `DDIDB:Connect(name, config)` | Create and initialize an isolated named connection. Returns `connection, initialized`. |
| `DDIDB:GetConnection(name)` | Get a named connection; omitted name returns the default connection. |
| `DDIDB:GetConnections()` | Return diagnostic snapshots for all registered connections. |
| `DDIDB:Disconnect(name)` | Shut down and remove a named connection. |

### Connection and compatibility facade

| Method | Description |
|---|---|
| `:Initialize(config)` | Initialize or reconfigure this connection. |
| `:IsConnected()` | Check whether the connection is ready. |
| `:GetState()` | Get the current connection state. |
| `:GetDriver()` | Get the selected backend/driver. |
| `:GetDiagnostics()` | Get a diagnostic snapshot. |
| `:WaitForConnection(callback, timeout)` | Wait for readiness; callback receives a boolean. |
| `:IsMySQL()` | Check whether MySQL is selected. |
| `:TableName(name)` | Resolve a table name and optional prefix. |
| `:Escape(value)` | Escape a string for the active backend; prefer placeholders. |
| `:Shutdown()` | Shut down this connection object. |

### Queries and table helpers

| Method | Signature |
|---|---|
| `:Query` | `:Query(sql, params, callback, errorCallback)` |
| `:RawQuery` | `:RawQuery(sql, callback, errorCallback)` |
| `:TableExists` | `:TableExists(name, callback)` |
| `:CreateTable` | `:CreateTable(name, schema, callback)` |
| `:AddColumn` | `:AddColumn(tableName, columnName, columnDef, callback)` |
| `:Insert` | `:Insert(tableName, data, callback, errorCallback)` |
| `:Update` | `:Update(tableName, data, whereClause, whereParams, callback, errorCallback)` |
| `:Delete` | `:Delete(tableName, whereClause, whereParams, callback, errorCallback)` |
| `:Select` | `:Select(tableName, columns, whereClause, whereParams, orderBy, limit, callback, errorCallback)` |
| `:Count` | `:Count(tableName, whereClause, whereParams, callback, errorCallback)` |
| `:FindByID` | `:FindByID(tableName, id, idColumn, callback, errorCallback)` |

### Transactions

| Method | Description |
|---|---|
| `:BeginTransaction()` | Start a transaction. |
| `:QueueQuery(sql, params, callback, errorCallback)` | Add a query to the active transaction. |
| `:CommitTransaction(callback)` | Execute queued queries and commit; callback receives `(success, results)`. |
| `:RollbackTransaction(callback)` | Roll back the active transaction. |

`RawQuery` is retained for compatibility, but in 1.2.0 it delegates to `Query` without parameters. Use it only for trusted static SQL. Use `Query` with placeholders for queries containing values.

## Examples

See [`examples.lua`](examples.lua) for copyable server-side examples, including SQLite initialization, CRUD operations, transactions, named connections, and diagnostics.

## License

Distributed under the MIT License. See [LICENSE](LICENSE).
