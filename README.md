# DDIDB

`DDIDB` is DanLib's server-side database layer for Garry's Mod. It exposes one callback-based API for SQLite and optional MySQL drivers (`mysqloo` or `tmysql4`), plus table helpers and transaction queues.

This guide describes the DDIDB 1.1.0 API. Load the module on the server and call `DDIDB:Initialize(config)` from the addon that owns the database configuration. When the file is loaded by DanLib, the library loader includes it automatically.

## Quick start

This example initializes SQLite, creates a player table, then inserts and reads a row. Run it after DDIDB has loaded.

```lua
local initialized = DDIDB:Initialize({
    Enable = false, -- SQLite
    Prefix = 'myaddon_',
    UsePrefix = true,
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
            print('Inserted player with ID:', result.lastID)

            DDIDB:Select('players', { 'id', 'name', 'credits' }, 'steamid = ?', { steamID }, nil, 1, function(data)
                local player = data.results and data.results[1]
                if player then
                    print(player.name, player.credits)
                end
            end)
        end)
    end)
end)
```

`WaitForConnection` calls its callback immediately for SQLite. With MySQL, it waits for the connection or until its timeout expires. Call database-dependent setup from that callback so it works with either backend.

## Backends

### SQLite

SQLite is selected when `Enable` is `false` or omitted. It is ready as soon as `Initialize` returns.

### MySQL

Set `Enable = true` and provide server-side connection settings. DDIDB uses an installed `mysqloo` or `tmysql4` binary.

```lua
-- Load this table from a server-only configuration file.
-- Do not distribute real database credentials to clients or publish them
-- in a Workshop addon.
local databaseConfig = include('myaddon/server/database_config.lua')

databaseConfig.Enable = true
databaseConfig.FallbackToSQLite = false
databaseConfig.AutoReconnect = true

if (not DDIDB:Initialize(databaseConfig)) then
    ErrorNoHalt('[MyAddon] Could not start the MySQL connection\n')
    return
end

DDIDB:WaitForConnection(function(connected)
    if connected then
        print('DDIDB is connected through', DDIDB:GetDriver())
    else
        ErrorNoHalt('[MyAddon] MySQL connection did not become ready\n')
    end
end, 30)
```

`FallbackToSQLite` defaults to `true`. It applies when MySQL was requested but no supported driver module could be loaded. It does not switch to SQLite after a loaded MySQL driver fails to connect; in that case DDIDB follows its reconnect settings.

## Configuration

All options are optional. Defaults are shown below.

| Option | Default | Purpose |
|---|---:|---|
| `Enable` | `false` | Select MySQL when `true`; otherwise use SQLite. |
| `Host` | `'localhost'` | MySQL host. |
| `Port` | `3306` | MySQL port. |
| `User` | `'root'` | MySQL user. Set this explicitly on a server. |
| `Password` | `''` | MySQL password. Keep it in server-only configuration. |
| `Database` | `'gmod'` | MySQL database name. |
| `FallbackToSQLite` | `true` | Use SQLite if MySQL was requested but no supported module loaded. |
| `Prefix` | `''` | Prefix applied to table names when `UsePrefix` is enabled. |
| `UsePrefix` | `false` | Apply `Prefix` to table names. Disabled by default to preserve existing names. |
| `StrictIdentifiers` | `false` | Validate table, column, ordering, and `WHERE` identifiers. |
| `RequireWhereForWrites` | `false` | Reject `Update` or `Delete` calls without a non-empty `WHERE`. |
| `Debug` | `false` | Enable DDIDB debug logs and safe query-error categories. |
| `AutoReconnect` | `true` | Retry a lost MySQL connection. |
| `MaxReconnectAttempts` | `5` | Maximum automatic MySQL reconnect attempts; `0` disables retries. |
| `ConnectionTimeout` | `15` | Seconds allowed for a MySQL connection attempt. |
| `QueryTimeout` | `30` | Seconds allowed for an individual query; `0` disables the timeout. |
| `HealthCheckInterval` | `60` | Seconds between MySQL health checks; `0` disables them. |
| `ReconnectBaseDelay` | `2` | Initial reconnect delay in seconds. |
| `ReconnectMaxDelay` | `30` | Maximum reconnect delay in seconds. |
| `ReconnectJitter` | `0.2` | Random reconnect-delay variation, clamped to `0`–`1`. |
| `MaxDeferredQueries` | `1000` | Maximum plain `Query` calls deferred during a transaction. |
| `MaxTransactionQueries` | `1000` | Maximum queries accepted by `QueueQuery`. |
| `TransactionTimeout` | `60` | Maximum active transaction duration in seconds; `0` disables the timeout. |

Changing `UsePrefix` can make DDIDB target different tables. Check or migrate existing table names before enabling it.

## Queries and parameters

Use `?` placeholders for values. DDIDB validates the parameter list and safely escapes supported values for the selected backend. This is a portable placeholder API, not a server-side prepared-statement API.

```lua
local steamID = 'STEAM_0:1:123456'
local function onError(message, errorCode)
    ErrorNoHalt('[MyAddon] Query failed (' .. tostring(errorCode) .. '): ' .. message .. '\n')
end

DDIDB:Query('SELECT id, name, credits FROM players WHERE steamid = ?', { steamID }, function(data)
    if (not data.status) then
        return
    end

    for _, row in ipairs(data.results) do
        print(row.id, row.name, row.credits)
    end
end, onError)
```

Parameters are a dense, one-based Lua array. Supported values are strings, finite numbers, booleans, and `DDIDB.NULL` for SQL `NULL`. Do not put `nil` in the parameter array; Lua removes that slot. The number of `?` placeholders must match the number of parameters.

```lua
local steamID = 'STEAM_0:1:123456'
local function onError(message, errorCode)
    ErrorNoHalt('[MyAddon] Database operation failed (' .. tostring(errorCode) .. '): ' .. message .. '\n')
end

DDIDB:Query('UPDATE players SET name = ?, credits = ? WHERE steamid = ?', { 'New Name', 250, steamID }, function(result)
    print('Updated:', result.status)
end, onError)

DDIDB:Insert('players', {
    steamid = steamID,
    name = DDIDB.NULL,
    credits = 0
}, function(result)
    print('Inserted:', result.status)
end, onError)
```

The placeholder processor ignores `?` inside quoted strings and SQL comments. Use placeholders for values, not identifiers: table and column names must be part of the trusted query structure.

### Query result

Successful `Query`, `Insert`, `Update`, `Delete`, and `Select` callbacks receive a result table:

```lua
{
    status = true,
    affected = 1,
    lastID = 42,
    results = { ... }
}
```

`results` contains rows for queries that return rows and is empty for statements that do not. `lastID` is the inserted row ID where the backend provides it; otherwise it is `0`. `affected` is the number of affected rows where available.

The API uses callbacks for both backends. MySQL callbacks run after the driver completes the query; SQLite callbacks may run immediately.

## CRUD examples

### Insert a row

```lua
local function onError(message, errorCode)
    ErrorNoHalt('[MyAddon] Insert failed (' .. tostring(errorCode) .. '): ' .. message .. '\n')
end

local steamID = 'STEAM_0:1:123456'
DDIDB:Insert('players', {
    steamid = steamID,
    name = 'Example Player',
    credits = 100
}, function(result)
    if result.status then
        print('New row ID:', result.lastID)
    end
end, onError)
```

### Select rows

Pass `nil` for `columns` to select every column. The `whereParams` values correspond to the placeholders in `whereClause`.

```lua
local function onError(message, errorCode)
    ErrorNoHalt('[MyAddon] Select failed (' .. tostring(errorCode) .. '): ' .. message .. '\n')
end

DDIDB:Select('players', { 'id', 'name', 'credits' }, 'credits >= ?', { 100 }, 'credits DESC', 20, function(data)
    for _, row in ipairs(data.results or { }) do
        print(row.name, row.credits)
    end
end, onError)
```

### Update or delete rows

```lua
local function onError(message, errorCode)
    ErrorNoHalt('[MyAddon] Write failed (' .. tostring(errorCode) .. '): ' .. message .. '\n')
end

local steamID = 'STEAM_0:1:123456'
DDIDB:Update('players', { credits = 250 }, 'steamid = ?', { steamID }, function(result)
    print('Update complete:', result.status)
end, onError)

DDIDB:Delete('players', 'steamid = ?', { steamID }, function(result)
    print('Delete complete:', result.status)
end, onError)
```

An empty `WHERE` is allowed by default and can update or delete every row. DDIDB logs a warning for such writes. Set `RequireWhereForWrites = true` to reject them.

### Count and find by ID

`Count` returns `{ status, count }`. `FindByID` passes one row to its callback, or `nil` when no row matches.

```lua
local function onError(message, errorCode)
    ErrorNoHalt('[MyAddon] Lookup failed (' .. tostring(errorCode) .. '): ' .. message .. '\n')
end

DDIDB:Count('players', 'credits >= ?', { 100 }, function(result)
    print('Matching players:', result.count)
end, onError)

DDIDB:FindByID('players', 42, 'id', function(row)
    if row then
        print('Found:', row.name)
    end
end, onError)
```

## Table helpers

`TableExists` calls back with a boolean. `CreateTable` and `AddColumn` call back with `true` or `false`.

```lua
DDIDB:TableExists('players', function(exists)
    print(exists and 'Players table exists' or 'Players table is missing')
end)

DDIDB:AddColumn('players', 'last_seen', 'INTEGER NOT NULL DEFAULT 0', function(success)
    print('Column setup:', success)
end)
```

For SQLite, `CreateTable` converts an inline `INTEGER PRIMARY KEY AUTO_INCREMENT` column to SQLite's `INTEGER PRIMARY KEY AUTOINCREMENT`. The conversion requires that inline integer primary key form. `AddColumn` does not support adding an `AUTO_INCREMENT` column on SQLite.

This DDIDB 1.1.0 source does not provide a `DDIDB.Migration` API. The older README's migration examples are not part of this build; use `CreateTable` and `AddColumn` for simple setup, or implement versioned migrations in the owning addon.

## Transactions

Use `BeginTransaction`, add statements with `QueueQuery`, then commit or roll back. The commit callback receives `(success, results)`; on success, `results` contains one result per queued query.

```lua
local function onError(message, errorCode)
    ErrorNoHalt('[MyAddon] Transaction query failed (' .. tostring(errorCode) .. '): ' .. message .. '\n')
end

local senderSteamID = 'STEAM_0:1:123456'
local recipientSteamID = 'STEAM_0:1:654321'
local started = DDIDB:BeginTransaction()
if (not started) then
    return
end

DDIDB:QueueQuery('UPDATE players SET credits = credits - ? WHERE steamid = ?', { 50, senderSteamID }, nil, onError)
DDIDB:QueueQuery('UPDATE players SET credits = credits + ? WHERE steamid = ?', { 50, recipientSteamID }, nil, onError)

DDIDB:CommitTransaction(function(success, results)
    if success then
        print('Transfer committed:', #results, 'queries')
    else
        print('Transfer rolled back')
    end
end)
```

```lua
DDIDB:RollbackTransaction()
```

Only queries sent through `QueueQuery` are included in the transaction. A regular `DDIDB:Query` made while a transaction is open is deferred until that transaction finishes. `QueueQuery` runs directly through `Query` when no transaction is active. The optional rollback callback is a transaction finalizer and receives `false`, since the transaction was not committed.

## Prefixes and strict validation

When `UsePrefix = true`, a configured prefix is added to table names passed to helper methods:

```lua
-- Prefix = 'myaddon_', UsePrefix = true
DDIDB:TableName('players') -- 'myaddon_players'

local steamID = 'STEAM_0:1:123456'
DDIDB:Select('players', nil, 'steamid = ?', { steamID }, nil, 1, function(data)
    print('Rows returned:', #data.results)
end)
```

`StrictIdentifiers = true` validates identifiers in table names, selected columns, `ORDER BY`, and `WHERE` clauses. In strict mode, use simple identifiers and parameter placeholders; raw SQL expressions, comments, quoted literals, and SQL functions in `WHERE` are rejected.

## Connection state and diagnostics

```lua
print(DDIDB:IsConnected())
print(DDIDB:GetState())  -- e.g. READY, CONNECTING, RECONNECTING
print(DDIDB:GetDriver()) -- sqlite, mysqloo, or tmysql4
print(DDIDB:IsMySQL())
```

Set `Debug = true` to enable DDIDB logs. Query errors include a code, backend, driver, query kind, and failure stage. Debug mode may also report a normalized error category such as `SQL_SYNTAX_ERROR` or `TABLE_NOT_FOUND`. SQL text, parameter values, and raw driver error messages are intentionally omitted from these diagnostics.

The error callback for supported query methods receives `(message, errorCode)`. Always handle failures in that callback when the caller needs to react to them.

`RawQuery` is for advanced use with trusted, static SQL only. It does not accept a parameter list; use `Query` or `QueueQuery` with placeholders whenever a query includes values.

## API reference

### Connection

- `DDIDB:Initialize(config)` — select and initialize the backend.
- `DDIDB:IsConnected()` — whether the selected backend is ready.
- `DDIDB:GetState()` — current connection state.
- `DDIDB:GetDriver()` — `sqlite`, `mysqloo`, or `tmysql4`.
- `DDIDB:IsMySQL()` — whether MySQL is the selected backend.
- `DDIDB:WaitForConnection(callback, timeout)` — wait for readiness; callback receives a boolean.
- `DDIDB:TableName(name)` — resolve a table name, including the optional prefix.
- `DDIDB:Escape(value)` — escape a string for the active backend; prefer placeholders in normal queries.

### Queries and table helpers

- `DDIDB:Query(sql, params, callback, errorCallback)`
- `DDIDB:RawQuery(sql, callback, errorCallback)` — advanced; static SQL only.
- `DDIDB:TableExists(name, callback)`
- `DDIDB:CreateTable(name, schema, callback)`
- `DDIDB:AddColumn(tableName, columnName, columnDef, callback)`
- `DDIDB:Insert(tableName, data, callback, errorCallback)`
- `DDIDB:Update(tableName, data, whereClause, whereParams, callback, errorCallback)`
- `DDIDB:Delete(tableName, whereClause, whereParams, callback, errorCallback)`
- `DDIDB:Select(tableName, columns, whereClause, whereParams, orderBy, limit, callback, errorCallback)`
- `DDIDB:Count(tableName, whereClause, whereParams, callback, errorCallback)`
- `DDIDB:FindByID(tableName, id, idColumn, callback, errorCallback)`

### Transactions

- `DDIDB:BeginTransaction()`
- `DDIDB:QueueQuery(sql, params, callback, errorCallback)`
- `DDIDB:CommitTransaction(callback)`
- `DDIDB:RollbackTransaction(callback)`

---

Distributed under the MIT License. See `LICENSE` for details.
