/***
 *   DDIDB 1.2.0 - Server-side examples
 *
 *   This file is a reference. It is not intended to be auto-executed.
 *   Include ddidb.lua before calling any function below.
 *
 *   Example:
 *       include('path/to/ddidb.lua')
 *       include('path/to/examples.lua')
 *       DDIDBExamples.InitializeSQLite()
 */

/***
 *   @script        DDIDB - Server-side examples
 *   @author        DDI Scripts
 *   @version       1.2.0
 *   @license       MIT License
 *   @description   This file is a reference. It is not intended to be auto-executed.
 *                  Include ddidb.lua before calling any function below.
 *
 *   @Example
 *                  include('path/to/ddidb.lua')
 *                  include('path/to/examples.lua')
 *                  DDIDBExamples.InitializeSQLite()
 *
 *   @notes         For feature requests or contributions, please open an issue on GitHub.
 */



DDIDBExamples = DDIDBExamples or { }

local function onDatabaseError(message, errorCode)
    ErrorNoHalt('[DDIDBExamples] Database error (' .. tostring(errorCode) .. '): ' .. tostring(message) .. '\n')
end

-- 1. Initialize the default connection with SQLite.
function DDIDBExamples.InitializeSQLite()
    local initialized = DDIDB:Initialize({
        Enable = false,
        Debug = true
    })

    if (not initialized) then
        ErrorNoHalt('[DDIDBExamples] SQLite initialization failed\n')
        return false
    end

    DDIDB:WaitForConnection(function(connected)
        if (not connected) then
            ErrorNoHalt('[DDIDBExamples] SQLite is unavailable\n')
            return
        end

        print('[DDIDBExamples] SQLite is ready.')
        DDIDBExamples.CreatePlayersTable()
    end)

    return true
end

-- 2. Initialize the default connection with MySQL.
-- Keep credentials in a server-only file.
function DDIDBExamples.InitializeMySQL()
    local initialized = DDIDB:Initialize({
        Enable = true,
        Host = '127.0.0.1',
        Port = 3306,
        User = 'gmod_user',
        Password = 'CHANGE_ME',
        Database = 'gmod',

        PreferredModule = 'tmysql4',
        FallbackToSQLite = false,
        Debug = true
    })

    if (not initialized) then
        ErrorNoHalt('[DDIDBExamples] MySQL connection could not be started\n')
        return false
    end

    DDIDB:WaitForConnection(function(connected)
        if (not connected) then
            ErrorNoHalt('[DDIDBExamples] MySQL did not become ready\n')
            return
        end

        print('[DDIDBExamples] Connected with:', DDIDB:GetDriver())
        DDIDBExamples.CreatePlayersTable()
    end, 30)

    return true
end

-- 3. Create a table.
-- The schema is compatible with DDIDB's SQLite schema conversion.
function DDIDBExamples.CreatePlayersTable()
    DDIDB:CreateTable('players', [[
        id INTEGER PRIMARY KEY AUTO_INCREMENT,
        steamid VARCHAR(32) NOT NULL UNIQUE,
        name VARCHAR(64) NOT NULL,
        credits INTEGER NOT NULL DEFAULT 0
    ]], function(success)
        if (success) then
            print('[DDIDBExamples] Players table is ready.')
        else
            ErrorNoHalt('[DDIDBExamples] Could not create players table\n')
        end
    end)
end

-- 4. Insert, select, update, delete, count, and find.
function DDIDBExamples.RunCRUD()
    local steamID = 'STEAM_0:1:123456'

    DDIDB:Insert('players', {
        steamid = steamID,
        name = 'Example Player',
        credits = 100
    }, function(insertResult)
        print('[DDIDBExamples] Inserted row:', insertResult.lastID)

        -- Run the next operation from the previous callback. This also works
        -- with asynchronous MySQL drivers and avoids relying on callback order.
        DDIDB:Select( 'players', { 'id', 'name', 'credits' }, 'steamid = ?', { steamID }, nil, 1, function(selectResult)
            local row = selectResult.results and selectResult.results[1]
            if row then
                print('[DDIDBExamples] Selected:', row.name, row.credits)
            end

            DDIDB:Update('players', {
                credits = 250
            }, 'steamid = ?', { steamID }, function(updateResult)
                print('[DDIDBExamples] Updated rows:', updateResult.affected)

                DDIDB:Count('players', 'credits >= ?', { 100 }, function(countResult)
                    print('[DDIDBExamples] Players with 100+ credits:', countResult.count)
                end, onDatabaseError)
            end, onDatabaseError)
        end, onDatabaseError)
    end, onDatabaseError)

    -- Uncomment separately when you want to delete the example row.
    -- DDIDB:Delete('players', 'steamid = ?', { steamID }, function(result)
    --     print('[DDIDBExamples] Deleted rows:', result.affected)
    -- end, onDatabaseError)
end

-- 5. Parameterized queries and SQL NULL.
function DDIDBExamples.RunParameterizedQuery()
    local steamID = 'STEAM_0:1:123456'
    DDIDB:Query('UPDATE players SET name = ?, credits = ? WHERE steamid = ?', { 'Updated Name', 500, steamID }, function(result)
        print('[DDIDBExamples] Query completed:', result.status)
    end, onDatabaseError)

    DDIDB:Insert('players', {
        steamid = 'STEAM_0:1:654321',
        name = DDIDB.NULL,
        credits = 0
    }, function(result)
        print('[DDIDBExamples] Inserted row with nullable name:', result.lastID)
    end, onDatabaseError)
end

-- 6. Transaction example.
-- Only QueueQuery calls are part of the active transaction.
function DDIDBExamples.TransferCredits()
    local senderSteamID = 'STEAM_0:1:123456'
    local recipientSteamID = 'STEAM_0:1:654321'
    local amount = 50

    if (not DDIDB:BeginTransaction()) then
        ErrorNoHalt('[DDIDBExamples] Could not begin transaction\n')
        return false
    end

    DDIDB:QueueQuery('UPDATE players SET credits = credits - ? WHERE steamid = ?', { amount, senderSteamID }, nil, onDatabaseError)
    DDIDB:QueueQuery('UPDATE players SET credits = credits + ? WHERE steamid = ?', { amount, recipientSteamID }, nil, onDatabaseError)

    DDIDB:CommitTransaction(function(success, results)
        if success then
            print('[DDIDBExamples] Transfer committed. Query count:', results and #results or 0)
        else
            print('[DDIDBExamples] Transfer failed; transaction was rolled back.')
        end
    end)

    return true
end

-- 7. Create and use a named connection.
-- Each named connection has isolated state and queues.
function DDIDBExamples.CreateNamedConnection()
    local analytics, initialized = DDIDB:Connect('analytics', {
        Enable = true,
        Host = '127.0.0.1',
        Port = 3306,
        User = 'analytics_user',
        Password = 'CHANGE_ME',
        Database = 'analytics',
        PreferredModule = 'tmysql4',
        FallbackToSQLite = false,
        Debug = true
    })

    if (not analytics or not initialized) then
        ErrorNoHalt('[DDIDBExamples] Could not initialize analytics connection\n')
        return nil
    end

    analytics:WaitForConnection(function(connected)
        if (not connected) then
            ErrorNoHalt('[DDIDBExamples] Analytics database is unavailable\n')
            return
        end

        analytics:Query('SELECT 1', nil, function(result)
            print('[DDIDBExamples] Analytics test query:', result.status)
        end, onDatabaseError)
    end, 30)

    return analytics
end

-- 8. Retrieve and disconnect a named connection.
function DDIDBExamples.InspectConnections()
    local analytics = DDIDB:GetConnection('analytics')
    if analytics then
        print('[DDIDBExamples] Analytics state:', analytics:GetState())
        print('[DDIDBExamples] Analytics driver:', analytics:GetDriver())
        PrintTable(analytics:GetDiagnostics())
    end

    PrintTable(DDIDB:GetConnections())

    -- Disconnecting a named connection does not affect the default connection.
    -- DDIDB:Disconnect('analytics')
end

-- 9. Table helpers, prefixes, and diagnostics.
function DDIDBExamples.RunUtilityExamples()
    DDIDB:TableExists('players', function(exists)
        print('[DDIDBExamples] players table exists:', exists)
    end)

    DDIDB:AddColumn('players', 'last_seen', 'INTEGER NOT NULL DEFAULT 0', function(success)
        print('[DDIDBExamples] last_seen column ready:', success)
    end)

    print('[DDIDBExamples] Connected:', DDIDB:IsConnected())
    print('[DDIDBExamples] State:', DDIDB:GetState())
    print('[DDIDBExamples] Driver:', DDIDB:GetDriver())
    PrintTable(DDIDB:GetDiagnostics())
end

-- 10. Explicit shutdown of a named connection.
function DDIDBExamples.ShutdownAnalytics()
    local removed = DDIDB:Disconnect('analytics')
    print('[DDIDBExamples] Analytics connection removed:', removed)
end
