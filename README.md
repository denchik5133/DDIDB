# DDIDB - Advanced Database for Garry's Mod

[![License: MIT](https://img.shields.io/badge/License-MIT-yellow.svg)](https://opensource.org/licenses/MIT)
[![GMod Workshop](https://img.shields.io/badge/GMod-Workshop-blue.svg)](https://gmod.facepunch.com/)

A comprehensive database abstraction layer for Garry's Mod that provides a unified interface for SQLite and MySQL databases. Unlike other solutions, DDIDB offers a modern API with support for transactions, migrations, and asynchronous queries.

![DDIDB Banner](https://i.imgur.com/iJsPcRy.png)

## Features

- **Universal**: Same API for both SQLite and MySQL
- **Auto-detection**: Detects available MySQL modules and falls back to SQLite
- **Transactions**: Full transaction support for reliable database operations
- **Migrations**: Migration system for managing database schema
- **Detailed Logging**: Optional logging for debugging
- **Prepared Statements**: Protection against SQL injections
- **Asynchronous**: All operations are asynchronous with callback support
- **Auto-reconnect**: Reconnects when connection is lost
- **Helper Functions**: Create, Read, Update, Delete (CRUD) operations

## Installation

### Option 1: Git Clone

```bash
git clone https://github.com/your-username/ddidb.git lua/ddidb
```

### Option 2: Manual Installation

1. Download this repository as a ZIP file
2. Extract the files to your server's `lua/` directory
3. Make sure the directory structure is correct: `lua/ddidb/`

## Quick Start

```lua
-- Initialize with SQLite
DDIDB:Initialize({
    Enable = false,       -- Use SQLite
    Prefix = "myserver_", -- Table prefix
    Debug = true          -- Enable debug output
})

-- Create a table
DDIDB:CreateTable(
    "players", -- Table name (will be prefixed)
    [[
        id INTEGER PRIMARY KEY AUTO_INCREMENT,
        steamid VARCHAR(32) NOT NULL,
        name VARCHAR(64) NOT NULL,
        money INTEGER NOT NULL DEFAULT 0
    ]],
    function(success)
        if success then
            print("Table created!")
        end
    end
)

-- Insert data
DDIDB:Insert(
    "players",
    {
        steamid = "STEAM_0:1:12345678",
        name = "Example Player",
        money = 1000
    },
    function(data)
        print("Player added with ID: " .. data.lastID)
    end
)

-- Select data
DDIDB:Select(
    "players",
    {"id", "name"},
    "money > ?",
    {500},
    "name ASC",
    10,
    function(data)
        if data.results then
            for _, player in ipairs(data.results) do
                print(player.id .. ": " .. player.name)
            end
        end
    end
)
```

## Initialization

### SQLite

```lua
DDIDB:Initialize({
    Enable = false,       -- Use SQLite
    Prefix = "myserver_", -- Table prefix
    Debug = true          -- Enable debug output
})
```

### MySQL

```lua
DDIDB:Initialize({
    Enable = true,           -- Use MySQL
    Host = "localhost",      -- Database host
    Port = 3306,             -- Database port
    User = "gmod_user",      -- Database username
    Password = "mypassword", -- Database password
    Database = "my_server",  -- Database name
    Prefix = "gm_",          -- Table prefix
    Debug = true,            -- Enable debug output
    AutoReconnect = true     -- Auto reconnect on connection loss
})
```

## API Reference

### Core Functions

- **DDIDB:Initialize(config)** - Initializes the database with configuration
- **DDIDB:IsMySQL()** - Returns true if using MySQL
- **DDIDB:TableName(name)** - Returns table name with prefix
- **DDIDB:Escape(str)** - Escapes a string for SQL
- **DDIDB:Query(sql, params, callback, errorCallback)** - Executes a SQL query

### Schema Management

- **DDIDB:TableExists(name, callback)** - Checks if a table exists
- **DDIDB:CreateTable(name, schema, callback)** - Creates a table
- **DDIDB:AddColumn(tableName, columnName, columnDef, callback)** - Adds a column to a table

### Data Operations

- **DDIDB:Insert(tableName, data, callback, errorCallback)** - Inserts data
- **DDIDB:Update(tableName, data, whereClause, whereParams, callback, errorCallback)** - Updates data
- **DDIDB:Delete(tableName, whereClause, whereParams, callback, errorCallback)** - Deletes data
- **DDIDB:Select(tableName, columns, whereClause, whereParams, orderBy, limit, callback, errorCallback)** - Selects data
- **DDIDB:Count(tableName, whereClause, whereParams, callback, errorCallback)** - Counts rows
- **DDIDB:FindByID(tableName, id, idColumn, callback, errorCallback)** - Finds by ID

### Transactions

- **DDIDB:BeginTransaction()** - Begins a transaction
- **DDIDB:CommitTransaction(callback)** - Commits a transaction
- **DDIDB:RollbackTransaction()** - Rolls back a transaction
- **DDIDB:QueueQuery(sql, params, callback, errorCallback)** - Queues a query in the current transaction

### Migrations

- **DDIDB.Migration:Create(name, version)** - Creates a new migration
- **DDIDB.Migration:Register(migration)** - Registers a migration
- **DDIDB.Migration:RunAll(callback)** - Runs all pending migrations
- **DDIDB.Migration:Rollback(callback)** - Rolls back the most recent migration
- **DDIDB.Migration:RollbackTo(version, callback)** - Rolls back to a specific version
- **DDIDB.Migration:Reset(callback)** - Rolls back all migrations
- **DDIDB.Migration:GetCurrentVersion()** - Gets the current database version
- **DDIDB.Migration:IsUpToDate()** - Checks if all migrations have been applied
- **DDIDB.Migration:GetStatus()** - Gets detailed migration status information

## Examples

See the `examples.lua` file for more detailed examples, including:

- Player data management system
- Inventory system
- Using migrations
- Working with transactions

## Comparison with MySQLite

| Feature | DDIDB | MySQLite |
|---------|-------|----------|
| SQLite/MySQL Support | ✅ | ✅ |
| Prepared Statements | ✅ | ✅ |
| Transactions | ✅ (with nesting) | ✅ (basic) |
| Migration System | ✅ | ❌ |
| Auto-reconnect | ✅ | ❌ |
| Detailed Error Handling | ✅ | ❌ |
| Helper CRUD Functions | ✅ | ❌ |
| Debug Logging | ✅ | ❌ |
| Table Schema Management | ✅ | ❌ |
| Consistent Parameter Pattern | ✅ | ❌ |

## Migration System

The migration system allows you to version your database schema and make changes incrementally while keeping track of the current state.

```lua
-- Create a migration
local migration = DDIDB.Migration:Create("create_players_table", 1)

-- Set up function
migration:SetUp(function()
    DDIDB:CreateTable("players", [[
        id INTEGER PRIMARY KEY AUTO_INCREMENT,
        steamid VARCHAR(32) NOT NULL,
        name VARCHAR(64) NOT NULL,
        money INTEGER NOT NULL DEFAULT 0
    ]])
end)

-- Set down function (optional)
migration:SetDown(function()
    DDIDB:Query("DROP TABLE IF EXISTS " .. DDIDB:TableName("players"))
end)

-- Register the migration
DDIDB.Migration:Register(migration)

-- Run all pending migrations
DDIDB.Migration:RunAll(function(success)
    if success then
        print("All migrations applied successfully")
    else
        print("Migration failed")
    end
end)
```

## Transactions

Transactions allow you to perform multiple operations as a single atomic unit.

```lua
-- Begin a transaction
DDIDB:BeginTransaction()

-- Add money to one player
DDIDB:QueueQuery(
    "UPDATE " .. DDIDB:TableName("players") .. " SET money = money + ? WHERE id = ?",
    {500, 1},
    function(data)
        print("Player 1 money updated")
    end
)

-- Remove money from another player
DDIDB:QueueQuery(
    "UPDATE " .. DDIDB:TableName("players") .. " SET money = money - ? WHERE id = ?",
    {500, 2},
    function(data)
        print("Player 2 money updated")
    end
)

-- Commit the transaction
DDIDB:CommitTransaction(function()
    print("Transaction completed successfully")
end)

-- In case of error, you can rollback:
-- DDIDB:RollbackTransaction()
```

## Contributing

Contributions are welcome! Please feel free to submit a Pull Request.

1. Fork the repository
2. Create your feature branch: `git checkout -b feature/amazing-feature`
3. Commit your changes: `git commit -m 'Add some amazing feature'`
4. Push to the branch: `git push origin feature/amazing-feature`
5. Open a Pull Request

## License

Distributed under the MIT License. See `LICENSE` for more information.

## Acknowledgements

- [Garry's Mod](https://gmod.facepunch.com/)
- [MySQLOO](https://github.com/FredyH/MySQLOO)
- [tmysql4](https://github.com/SuperiorServers/gm_tmysql4)

---

Developed by DDI Scripts. Created specifically for Garry's Mod role-playing servers and game mode developers.
