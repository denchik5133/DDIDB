/***
 *   @script        DDIDB - Examples Module
 *   @author        DDI Scripts
 *   @version       1.0.0
 *   @description   Examples of using the DDIDB library.
 *   @license       MIT License
 *   @notes         For feature requests or contributions, please open an issue on GitHub.
 */



-- These examples are meant to be referenced and not executed directly.
-- Copy the relevant parts to your own code as needed.


-- Example: Player data system
DDIDB.Examples = DDIDB.Examples or {}

-- Simple player data system
DDIDB.Examples.PlayerSystem = {
    -- Initialize the player system
    Init = function()
        -- Create a migration for player table
        local migration = DDIDB.Migration:Create('create_players_table', 1)
        
        -- Define the migration up function (create table)
        migration:SetUp(function()
            DDIDB:CreateTable('players', [[
                id INTEGER PRIMARY KEY AUTO_INCREMENT,
                steamid VARCHAR(32) NOT NULL UNIQUE,
                name VARCHAR(64) NOT NULL,
                money INTEGER NOT NULL DEFAULT 1000,
                level INTEGER NOT NULL DEFAULT 1,
                experience INTEGER NOT NULL DEFAULT 0,
                last_seen INTEGER NOT NULL
            ]])
        end)
        
        -- Define the migration down function (remove table)
        migration:SetDown(function()
            DDIDB:Query('DROP TABLE IF EXISTS ' .. DDIDB:TableName('players'))
        end)
        
        -- Register the migration
        DDIDB.Migration:Register(migration)
        
        -- Run all pending migrations
        DDIDB.Migration:RunAll(function(success, message)
            print(message)
        end)
    end,
    
    -- Get player data by SteamID
    GetPlayerBySteamID = function(steamID, callback)
        DDIDB:Select(
            'players',
            nil,
            'steamid = ?',
            { steamID },
            nil,
            1,
            function(data)
                if (data.status and data.results and data.results[1]) then
                    callback(data.results[1])
                else
                    callback(nil)
                end
            end
        )
    end,
    
    -- Create or update player data
    SavePlayer = function(playerData, callback)
        -- First check if player exists
        DDIDB:Select(
            'players',
            { 'id' },
            'steamid = ?',
            { playerData.steamid },
            nil,
            1,
            function(data)
                playerData.last_seen = os.time()
                
                if (data.results and data.results[1]) then
                    -- Player exists, update
                    local id = data.results[1].id
                    
                    -- Remove id and steamid from update data
                    local updateData = table.Copy(playerData)
                    updateData.id = nil
                    updateData.steamid = nil
                    
                    DDIDB:Update(
                        'players',
                        updateData,
                        'id = ?',
                        { id },
                        function(updateResult)
                            if callback then
                                callback(updateResult.status, id)
                            end
                        end
                    )
                else
                    -- Player doesn't exist, insert
                    DDIDB:Insert(
                        'players',
                        playerData,
                        function(insertResult)
                            if callback then
                                callback(insertResult.status, insertResult.lastID)
                            end
                        end
                    )
                end
            end
        )
    end,
    
    -- Update player's money
    UpdateMoney = function(steamID, amount, callback)
        DDIDB:Update(
            'players',
            { money = amount },
            'steamid = ?',
            { steamID },
            function(data)
                if callback then
                    callback(data.status, data.affected > 0)
                end
            end
        )
    end,
    
    -- Add money to player's account (with transaction)
    TransferMoney = function(fromSteamID, toSteamID, amount, callback)
        -- Start a transaction
        DDIDB:BeginTransaction()
        
        -- Deduct money from first player
        DDIDB:QueueQuery(
            'UPDATE ' .. DDIDB:TableName('players') .. ' SET money = money - ? WHERE steamid = ? AND money >= ?',
            { amount, fromSteamID, amount },
            function(data)
                if (not data.status or data.affected == 0) then
                    -- Not enough money or player doesn't exist
                    DDIDB:RollbackTransaction()
                    if callback then
                        callback(false, 'Insufficient funds or player not found')
                    end
                    return
                end
            end
        )
        
        -- Add money to second player
        DDIDB:QueueQuery(
            'UPDATE ' .. DDIDB:TableName('players') .. ' SET money = money + ? WHERE steamid = ?',
            { amount, toSteamID },
            function(data)
                if (not data.status or data.affected == 0) then
                    -- Player doesn't exist
                    DDIDB:RollbackTransaction()

                    if callback then
                        callback(false, 'Recipient not found')
                    end
                    return
                end
            end
        )
        
        -- Commit the transaction
        DDIDB:CommitTransaction(function(success)
            if callback then
                callback(success, success and 'Money transferred successfully' or 'Transaction failed')
            end
        end)
    end,
    
    -- Get top players by money
    GetTopPlayers = function(limit, callback)
        DDIDB:Select(
            'players',
            { 'id', 'steamid', 'name', 'money', 'level' },
            nil,
            nil,
            'money DESC',
            limit or 10,
            function(data)
                if (data.status and data.results) then
                    callback(data.results)
                else
                    callback({})
                end
            end
        )
    end
}

-- Example: Inventory system
DDIDB.Examples.InventorySystem = {
    -- Initialize the inventory system
    Init = function()
        -- Create migrations for items and inventory tables
        local itemsMigration = DDIDB.Migration:Create('create_items_table', 1)
        local inventoryMigration = DDIDB.Migration:Create('create_inventory_table', 2)
        
        -- Items table
        itemsMigration:SetUp(function()
            DDIDB:CreateTable('items', [[
                id INTEGER PRIMARY KEY AUTO_INCREMENT,
                name VARCHAR(64) NOT NULL,
                description TEXT,
                type VARCHAR(32) NOT NULL,
                value INTEGER NOT NULL DEFAULT 0,
                stackable BOOLEAN NOT NULL DEFAULT 0
            ]])
        end)
        
        itemsMigration:SetDown(function()
            DDIDB:Query('DROP TABLE IF EXISTS ' .. DDIDB:TableName('items'))
        end)
        
        -- Inventory table
        inventoryMigration:SetUp(function()
            DDIDB:CreateTable('inventory', [[
                id INTEGER PRIMARY KEY AUTO_INCREMENT,
                player_id INTEGER NOT NULL,
                item_id INTEGER NOT NULL,
                quantity INTEGER NOT NULL DEFAULT 1,
                data TEXT,
                FOREIGN KEY (player_id) REFERENCES ]] .. DDIDB:TableName('players') .. [[ (id) ON DELETE CASCADE,
                FOREIGN KEY (item_id) REFERENCES ]] .. DDIDB:TableName('items') .. [[ (id) ON DELETE CASCADE
            ]])
        end)
        
        inventoryMigration:SetDown(function()
            DDIDB:Query('DROP TABLE IF EXISTS ' .. DDIDB:TableName('inventory'))
        end)
        
        -- Register migrations
        DDIDB.Migration:Register(itemsMigration)
        DDIDB.Migration:Register(inventoryMigration)
        
        -- Run migrations
        DDIDB.Migration:RunAll(function(success, message)
            print(message)
        end)
    end,
    
    -- Add an item to the items table
    AddItemType = function(itemData, callback)
        DDIDB:Insert(
            'items',
            itemData,
            function(data)
                if callback then
                    callback(data.status, data.lastID)
                end
            end
        )
    end,
    
    -- Give an item to a player
    GiveItem = function(playerID, itemID, quantity, data, callback)
        -- Check if the item is stackable
        DDIDB:Select(
            'items',
            { 'stackable' },
            'id = ?',
            { itemID },
            nil,
            1,
            function(itemData)
                if (not itemData.status or not itemData.results or not itemData.results[1]) then
                    if callback then
                        callback(false, 'Item not found')
                    end
                    return
                end
                
                local isStackable = itemData.results[1].stackable == 1
                
                if isStackable then
                    -- Check if player already has this item
                    DDIDB:Select(
                        'inventory',
                        { 'id', 'quantity' },
                        'player_id = ? AND item_id = ?',
                        { playerID, itemID },
                        nil,
                        1,
                        function(inventoryData)
                            if (inventoryData.status and inventoryData.results and inventoryData.results[1]) then
                                -- Update existing stack
                                local invID = inventoryData.results[1].id
                                local newQuantity = inventoryData.results[1].quantity + quantity
                                
                                DDIDB:Update(
                                    'inventory',
                                    { quantity = newQuantity },
                                    'id = ?',
                                    { invID },
                                    function(updateData)
                                        if callback then
                                            callback(updateData.status, invID)
                                        end
                                    end
                                )
                            else
                                -- Add new item
                                DDIDB:Insert(
                                    'inventory',
                                    {
                                        player_id = playerID,
                                        item_id = itemID,
                                        quantity = quantity,
                                        data = data and util.TableToJSON(data) or nil
                                    },
                                    function(insertData)
                                        if callback then
                                            callback(insertData.status, insertData.lastID)
                                        end
                                    end
                                )
                            end
                        end
                    )
                else
                    -- Non-stackable item, always insert new entries
                    local entries = {}
                    
                    for i = 1, quantity do
                        table.insert(entries, {
                            player_id = playerID,
                            item_id = itemID,
                            quantity = 1,
                            data = data and util.TableToJSON(data) or nil
                        })
                    end
                    
                    -- Start a transaction for multiple inserts
                    DDIDB:BeginTransaction()
                    
                    local insertedIDs = {}
                    for _, entry in ipairs(entries) do
                        DDIDB:QueueQuery(
                            'INSERT INTO ' .. DDIDB:TableName('inventory') .. ' (player_id, item_id, quantity, data) VALUES (?, ?, ?, ?)',
                            { entry.player_id, entry.item_id, entry.quantity, entry.data },
                            function(insertData)
                                if insertData.status then
                                    table.insert(insertedIDs, insertData.lastID)
                                end
                            end
                        )
                    end
                    
                    DDIDB:CommitTransaction(function(success)
                        if callback then
                            callback(success, insertedIDs)
                        end
                    end)
                end
            end
        )
    end,
    
    -- Get player's inventory
    GetInventory = function(playerID, callback)
        DDIDB:Query(
            'SELECT i.id, i.player_id, i.item_id, i.quantity, i.data, t.name, t.description, t.type, t.value, t.stackable ' .. 
            'FROM ' .. DDIDB:TableName('inventory') .. ' i ' .. 
            'JOIN ' .. DDIDB:TableName('items') .. ' t ON i.item_id = t.id ' .. 
            'WHERE i.player_id = ?',
            { playerID },
            function(data)
                if (data.status and data.results) then
                    -- Process the data to convert JSON to tables
                    for _, item in ipairs(data.results) do
                        if (item.data and item.data ~= '') then
                            item.data = util.JSONToTable(item.data)
                        else
                            item.data = {}
                        end
                    end
                    
                    callback(data.results)
                else
                    callback({})
                end
            end
        )
    end,
    
    -- Remove an item from inventory
    RemoveItem = function(inventoryID, quantity, callback)
        -- Get current quantity
        DDIDB:Select(
            'inventory',
            { 'quantity' },
            'id = ?',
            { inventoryID },
            nil,
            1,
            function(data)
                if (not data.status or not data.results or not data.results[1]) then
                    if callback then
                        callback(false, 'Item not found')
                    end
                    return
                end
                
                local currentQuantity = data.results[1].quantity
                
                if (currentQuantity <= quantity) then
                    -- Remove the entire stack
                    DDIDB:Delete(
                        'inventory',
                        'id = ?',
                        { inventoryID },
                        function(deleteData)
                            if callback then
                                callback(deleteData.status, 0)
                            end
                        end
                    )
                else
                    -- Update the quantity
                    DDIDB:Update(
                        'inventory',
                        { quantity = currentQuantity - quantity },
                        'id = ?',
                        { inventoryID },
                        function(updateData)
                            if callback then
                                callback(updateData.status, currentQuantity - quantity)
                            end
                        end
                    )
                end
            end
        )
    end
}
