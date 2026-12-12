/***
 *   @script        DDIDB - Migration Module
 *   @author        DDI Scripts
 *   @version       1.2.0
 *   @description   Database migration system for DDIDB.
 *   @license       MIT License
 *   @notes         For feature requests or contributions, please open an issue on GitHub.
 */



-- Initialize the Migration module
DDIDB.Migration = DDIDB.Migration or { }
DDIDB.Migration.Migrations = DDIDB.Migration.Migrations or { }
DDIDB.Migration.Applied = DDIDB.Migration.Applied or { }

-- Local variables
local migrations = DDIDB.Migration.Migrations
local appliedMigrations = DDIDB.Migration.Applied
local migrationTableName = '_migrations'

-- Initialize the migration system
local function initMigrationSystem(callback)
    -- Create migrations table if it doesn't exist
    DDIDB:CreateTable(migrationTableName, [[
        id INTEGER PRIMARY KEY AUTO_INCREMENT,
        name VARCHAR(255) NOT NULL,
        version INTEGER NOT NULL,
        applied_at TIMESTAMP DEFAULT CURRENT_TIMESTAMP
    ]], function(success)
        if success then
            -- Load applied migrations
            DDIDB:Select(migrationTableName, { 'name', 'version' }, nil, nil, 'version ASC', nil, function(data)
                appliedMigrations = { }
                
                if data.results then
                    for _, migration in ipairs(data.results) do
                        appliedMigrations[migration.name] = tonumber(migration.version)
                    end
                end
                
                DDIDB.Migration.Applied = appliedMigrations
                if callback then
                    callback(true)
                end
            end)
        else
            if callback then
                callback(false)
            end
        end
    end)
end

-- Migration class
local Migration = { }
Migration.__index = Migration

-- Create a new migration
function DDIDB.Migration:Create(name, version)
    if (not name or not version) then
        error('Migration requires a name and version')
        return nil
    end
    
    local migration = setmetatable({
        name = name,
        version = tonumber(version),
        up = nil,
        down = nil
    }, Migration)
    
    return migration
end

-- Set the up function for a migration
function Migration:SetUp(func)
    if (type(func) ~= 'function') then
        error('Migration up must be a function')
        return self
    end
    
    self.up = func
    return self
end

-- Set the down function for a migration
function Migration:SetDown(func)
    if (type(func) ~= 'function') then
        error('Migration down must be a function')
        return self
    end
    
    self.down = func
    return self
end

-- Register a migration
function DDIDB.Migration:Register(migration)
    if (not migration or not migration.name or not migration.version or not migration.up) then
        error('Invalid migration. Must have name, version and up function.')
        return false
    end
    
    -- Check for duplicate migrations
    for _, existingMigration in ipairs(migrations) do
        if (existingMigration.name == migration.name) then
            error('Migration with name "' .. migration.name .. '" already exists')
            return false
        end
        
        if (existingMigration.version == migration.version) then
            error('Migration with version ' .. migration.version .. ' already exists')
            return false
        end
    end
    
    table.insert(migrations, migration)
    
    -- Sort migrations by version
    table.sort(migrations, function(a, b)
        return a.version < b.version
    end)
    
    return true
end

-- Get current database version
function DDIDB.Migration:GetCurrentVersion()
    local highestVersion = 0
    
    for _, version in pairs(appliedMigrations) do
        if (version > highestVersion) then
            highestVersion = version
        end
    end
    
    return highestVersion
end

-- Check if all migrations have been applied
function DDIDB.Migration:IsUpToDate()
    local currentVersion = self:GetCurrentVersion()
    
    for _, migration in ipairs(migrations) do
        if (migration.version > currentVersion) then
            return false
        end
    end
    
    return true
end

-- Get pending migrations
local function getPendingMigrations()
    local pending = { }
    local currentVersion = DDIDB.Migration:GetCurrentVersion()
    
    for _, migration in ipairs(migrations) do
        if (migration.version > currentVersion and not appliedMigrations[migration.name]) then
            table.insert(pending, migration)
        end
    end
    
    return pending
end

-- Record a migration as applied
local function recordMigration(migration, callback)
    DDIDB:Insert(migrationTableName, {
        name = migration.name,
        version = migration.version
    }, function(data)
        if data.status then
            appliedMigrations[migration.name] = migration.version
            if callback then
                callback(true)
            end
        else
            if callback then
                callback(false)
            end
        end
    end)
end

-- Remove a migration record
local function removeMigration(migration, callback)
    DDIDB:Delete(migrationTableName, 'name = ?', { migration.name }, function(data)
        if data.status then
            appliedMigrations[migration.name] = nil
            if callback then
                callback(true)
            end
        else
            if callback then
                callback(false)
            end
        end
    end)
end

-- Run a single migration
local function runMigration(migration, callback)
    if (not migration.up) then
        if callback then
            callback(false, 'Migration "' .. migration.name .. '" has no up function')
        end
        return
    end
    
    -- Start a transaction
    DDIDB:BeginTransaction()
    
    -- Set up a success flag
    local success = true
    
    -- Execute the up function
    local migrationResult = pcall(function()
        migration.up()
    end)
    
    if (not migrationResult) then
        success = false
        DDIDB:RollbackTransaction()
        if callback then
            callback(false, 'Error executing migration "' .. migration.name .. '"')
        end
        return
    end
    
    -- Record the migration
    recordMigration(migration, function(recordSuccess)
        if (not recordSuccess) then
            success = false
            DDIDB:RollbackTransaction()
            if callback then
                callback(false, 'Error recording migration "' .. migration.name .. '"')
            end
            return
        end
        
        -- Commit the transaction
        DDIDB:CommitTransaction(function(commitSuccess)
            if commitSuccess then
                if callback then
                    callback(true)
                end
            else
                if callback then
                    callback(false, 'Error committing migration "' .. migration.name .. '"')
                end
            end
        end)
    end)
end

-- Roll back a single migration
local function rollbackMigration(migration, callback)
    if (not migration.down) then
        if callback then
            callback(false, 'Migration "' .. migration.name .. '" has no down function')
        end
        return
    end
    
    -- Start a transaction
    DDIDB:BeginTransaction()
    
    -- Set up a success flag
    local success = true
    
    -- Execute the down function
    local migrationResult = pcall(function()
        migration.down()
    end)
    
    if (not migrationResult) then
        success = false
        DDIDB:RollbackTransaction()
        if callback then
            callback(false, 'Error executing rollback for "' .. migration.name .. '"')
        end
        return
    end
    
    -- Remove the migration record
    removeMigration(migration, function(removeSuccess)
        if (not removeSuccess) then
            success = false
            DDIDB:RollbackTransaction()
            if callback then
                callback(false, 'Error removing migration record for "' .. migration.name .. '"')
            end
            return
        end
        
        -- Commit the transaction
        DDIDB:CommitTransaction(function(commitSuccess)
            if commitSuccess then
                if callback then
                    callback(true)
                end
            else
                if callback then
                    callback(false, 'Error committing rollback for "' .. migration.name .. '"')
                end
            end
        end)
    end)
end

-- Run all pending migrations
function DDIDB.Migration:RunAll(callback)
    -- Initialize the migration system first
    initMigrationSystem(function(initSuccess)
        if (not initSuccess) then
            if callback then
                callback(false, 'Failed to initialize migration system')
            end
            return
        end
        
        local pending = getPendingMigrations()
        
        if (#pending == 0) then
            if callback then
                callback(true, 'No pending migrations')
            end
            return
        end
        
        local completedCount = 0
        local allSuccess = true
        local errors = { }
        
        -- Run each migration in sequence
        local function runNext(index)
            if (index > #pending) then
                if callback then
                    callback(allSuccess, allSuccess and 'All migrations applied successfully' or table.concat(errors, '\n'))
                end
                return
            end
            
            local migration = pending[index]
            
            runMigration(migration, function(success, message)
                completedCount = completedCount + 1
                
                if (not success) then
                    allSuccess = false
                    table.insert(errors, message or 'Unknown error in migration "' .. migration.name .. '"')
                    
                    -- Stop on first error
                    if callback then
                        callback(false, table.concat(errors, '\n'))
                    end
                    return
                end
                
                -- Run the next migration
                runNext(index + 1)
            end)
        end
        
        -- Start running migrations
        runNext(1)
    end)
end

-- Rollback the most recent migration
function DDIDB.Migration:Rollback(callback)
    -- Initialize the migration system first
    initMigrationSystem(function(initSuccess)
        if (not initSuccess) then
            if callback then
                callback(false, 'Failed to initialize migration system')
            end
            return
        end
        
        -- Find the latest applied migration
        local latestVersion = self:GetCurrentVersion()
        local latestMigration = nil

        for _, migration in ipairs(migrations) do
            if (migration.version == latestVersion and appliedMigrations[migration.name]) then
                latestMigration = migration
                break
            end
        end
        
        if (not latestMigration) then
            if callback then
                callback(false, 'No migrations to roll back')
            end
            return
        end
        
        -- Roll back the migration
        rollbackMigration(latestMigration, function(success, message)
            if callback then
                callback(success, success and 'Migration "' .. latestMigration.name .. '" rolled back successfully' or message)
            end
        end)
    end)
end

-- Rollback to a specific version
function DDIDB.Migration:RollbackTo(version, callback)
    -- Initialize the migration system first
    initMigrationSystem(function(initSuccess)
        if (not initSuccess) then
            if callback then
                callback(false, 'Failed to initialize migration system')
            end
            return
        end
        
        -- Get applied migrations in reverse order
        local appliedList = { }
        for _, migration in ipairs(migrations) do
            if (appliedMigrations[migration.name] and migration.version > version) then
                table.insert(appliedList, migration)
            end
        end
        
        -- Sort by version descending
        table.sort(appliedList, function(a, b)
            return a.version > b.version
        end)
        
        if (#appliedList == 0) then
            if callback then
                callback(true, 'No migrations to roll back')
            end
            return
        end
        
        local completedCount = 0
        local allSuccess = true
        local errors = { }
        
        -- Roll back each migration in sequence
        local function rollbackNext(index)
            if (index > #appliedList) then
                if callback then
                    callback(allSuccess, allSuccess and 'All migrations rolled back successfully' or table.concat(errors, '\n'))
                end
                return
            end
            
            local migration = appliedList[index]
            
            rollbackMigration(migration, function(success, message)
                completedCount = completedCount + 1
                
                if (not success) then
                    allSuccess = false
                    table.insert(errors, message or 'Unknown error in rollback "' .. migration.name .. '"')
                    
                    -- Stop on first error
                    if callback then
                        callback(false, table.concat(errors, '\n'))
                    end
                    return
                end
                
                -- Roll back the next migration
                rollbackNext(index + 1)
            end)
        end
        
        -- Start rolling back migrations
        rollbackNext(1)
    end)
end

-- Reset (roll back all migrations)
function DDIDB.Migration:Reset(callback)
    self:RollbackTo(0, callback)
end

-- Get migration status information
function DDIDB.Migration:GetStatus()
    local status = {
        current_version = self:GetCurrentVersion(),
        is_up_to_date = self:IsUpToDate(),
        applied = { },
        pending = { }
    }
    
    -- Get applied migrations
    for _, migration in ipairs(migrations) do
        if appliedMigrations[migration.name] then
            table.insert(status.applied, {
                name = migration.name,
                version = migration.version
            })
        else
            table.insert(status.pending, {
                name = migration.name,
                version = migration.version
            })
        end
    end
    
    -- Sort applied migrations by version
    table.sort(status.applied, function(a, b)
        return a.version < b.version
    end)
    
    -- Sort pending migrations by version
    table.sort(status.pending, function(a, b)
        return a.version < b.version
    end)
    
    return status
end

-- Initialize the migration system when the module is loaded
initMigrationSystem()
