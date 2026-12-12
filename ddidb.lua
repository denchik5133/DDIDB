/***
 *   @script        DDIDB
 *   @author        DDI Scripts
 *   @description   Core functionality for the DDIDB library.
 *   @license       MIT License
 *   @notes         For feature requests or contributions, please open an issue on GitHub.
 */



DDIDB = DDIDB or { }
DDIDB.Version = '1.2.0'

local _DDIDB_NULL = DDIDB.NULL or { }
DDIDB.NULL = _DDIDB_NULL

local _timerCreate = timer.Create
local _timerRemove = timer.Remove
local _tonumber = tonumber
local _tostring = tostring
local _mathmin = math.min
local _mathmax = math.max
local _mathrandom = math.random
local _SysTime = SysTime
local _ipairs = ipairs
local _pairs = pairs
local _pcall = pcall
local _type = type
local _error = error
local _fileExists = file.Exists
local _ErrorNoHalt = ErrorNoHalt
local _tableinsert = table.insert
local _tableremove = table.remove
local _tableIsEmpty = table.IsEmpty
local _tableconcat = table.concat
local _stringupper = string.upper
local _stringgmatch = string.gmatch
local _stringlower = string.lower
local _stringfind = string.find
local _stringsub = string.sub
local _stringmatch = string.match
local _stringformat = string.format

local function _createConnection(connectionName)
    local DDIDB = {
        NULL = _DDIDB_NULL,
        Name = connectionName
    }

    -- DDIDB is an independently configured database library. Legacy callers use
    -- the default connection through DDIDB:Initialize(config); named connections
    -- are created with DDIDB:Connect(name, config).
    local initialized = false
    local config = { }
    local inTransaction = false
    local transactionQueue = { }
    local deferredQueryQueue = { }
    local logEnabled = false
    local reconnectAttempts = 0
    local mysqloo_available = false
    local tmysql_available = false
    local mysql_module = nil
    local mysql_detected_binaries = { }
    local mysql_load_errors = { }
    local mysql_platform = nil
    local db_connection = nil
    local activeBackend = 'sqlite'
    local connectionState = 'DISCONNECTED'
    local connectionGeneration = 0
    local nextQueryID = 0
    local pendingQueries = { }
    local reconnectScheduled = false
    local healthCheckInFlight = false
    local transactionFinalizer = nil
    local transactionState = 'IDLE'
    local transactionCommitRequested = false
    local activeTransactionExecution = nil
    local executeStatement
    local finishTransaction

    -- Diagnostics: how many times Initialize() actually ran and who called it last.
    -- Lazy initialisers (DDI-Chat, DDI-Forcefield) call Initialize() when their own
    -- guard reports "not connected"; without this counter a mid-session reset is
    -- invisible and only surfaces as NOT_CONNECTED in unrelated addons.
    local initCount = 0
    local lastInitCaller = 'none'

    local STATE_DISCONNECTED = 'DISCONNECTED'
    local STATE_CONNECTING = 'CONNECTING'
    local STATE_READY = 'READY'
    local STATE_RECONNECTING = 'RECONNECTING'
    local TIMER_PREFIX = 'DDIDB_' .. _tostring(connectionName or 'default') .. '_'
    local RECONNECT_TIMER = TIMER_PREFIX .. 'Reconnect'
    local CONNECT_TIMER = TIMER_PREFIX .. 'ConnectionTimeout'
    local HEALTH_TIMER = TIMER_PREFIX .. 'HealthCheck'
    local TRANSACTION_TIMER = TIMER_PREFIX .. 'TransactionTimeout'
    local NULL_VALUE = _DDIDB_NULL

    -- Every message emitted by this connection is tagged with its owner.
    -- This is especially important when multiple named connections are active.
    local LOG_PREFIX = '[DDIDB][' .. _tostring(connectionName or 'default') .. '] '

    -- Unconditional status output for connection lifecycle events.
    local function _status(message)
        print(LOG_PREFIX .. _tostring(message))
    end

    -- Optional verbose output for internal diagnostics.
    local function _log(message)
        if logEnabled then
            _status(message)
        end
    end

    local function _warn(message)
        _ErrorNoHalt(LOG_PREFIX .. 'WARNING: ' .. _tostring(message) .. '\n')
    end

    -- Returns "file:line" of the code that called Initialize(), for diagnostics.
    local function _captureCaller()
        if (not debug or not debug.getinfo) then
            return 'unknown'
        end

        local info = debug.getinfo(3, 'Sl')
        if (not info) then
            return 'unknown'
        end

        return (info.short_src or '?') .. ':' .. _tostring(info.currentline)
    end

    -- True when the requested config would produce the same SQLite session as the
    -- one already running, so a repeated Initialize() can be a no-op.
    local function _isSameSqliteConfig(cfg)
        return (config.Prefix or '') == (cfg.Prefix or '') and (config.Debug or false) == (cfg.Debug or false) and (config.UsePrefix or false) == (cfg.UsePrefix or false) and (config.StrictIdentifiers or false) == (cfg.StrictIdentifiers or false) and (config.RequireWhereForWrites or false) == (cfg.RequireWhereForWrites or false)
    end

    -- One-line state description used when a query is rejected as "not connected".
    local function _describeState()
        return _stringformat('state=%s initialized=%s backend=%s initCount=%d lastInit=%s', connectionState, _tostring(initialized), activeBackend, initCount, lastInitCaller)
    end

    -- Prints the rejection reason once per distinct state, so a retrying caller
    -- (the Time module retries every 30 s) does not flood the console.
    local lastRejection = ''
    local function _noteQueryRejection()
        local description = _describeState()
        if (description == lastRejection) then
            return
        end

        lastRejection = description
        _ErrorNoHalt(LOG_PREFIX .. 'Query rejected: ' .. description .. '\n')
    end

    local function _safeCallback(callback, ...)
        if callback then
            local success, callbackError = _pcall(callback, ...)
            if (not success) then
                _ErrorNoHalt(LOG_PREFIX .. 'Callback error: ' .. _tostring(callbackError) .. '\n')
            end
        end
    end

    local function _queryKind(query)
        if (_type(query) ~= 'string') then
            return 'unknown'
        end

        local index = 1
        local length = #query
        while (index <= length) do
            local character = _stringsub(query, index, index)
            local nextCharacter = _stringsub(query, index + 1, index + 1)
            if _stringmatch(character, '%s') then
                index = index + 1
            elseif (character == '-' and nextCharacter == '-') or character == '#' then
                while (index <= length and _stringsub(query, index, index) ~= '\n' and _stringsub(query, index, index) ~= '\r') do
                    index = index + 1
                end
            elseif (character == '/' and nextCharacter == '*') then
                local close = _stringfind(query, '*/', index + 2, true)
                if (not close) then
                    return 'query'
                end
                index = close + 2
            else
                break
            end
        end

        return _stringlower(_stringmatch(_stringsub(query, index), '^([%a]+)') or 'query')
    end

    local function _queryMayWrite(query)
        local kind = _queryKind(query)
        return kind ~= 'select' and kind ~= 'show' and kind ~= 'describe' and kind ~= 'desc' and kind ~= 'explain' and kind ~= 'pragma' and kind ~= 'values'
    end

    local function _queryFailureStage(errorCode, query)
        if (errorCode == 'INVALID_PARAMETERS') then
            return 'parameter_validation'
        elseif (errorCode == 'WRITE_RESULT_UNKNOWN') then
            return 'write_result_uncertain'
        elseif (errorCode == 'NOT_CONNECTED' or errorCode == 'CONNECTION_LOST') then
            return 'connection'
        elseif (errorCode == 'CONNECTION_FAILED') then
            return 'connection_setup'
        elseif (errorCode == 'QUERY_TIMEOUT') then
            return 'query_timeout'
        elseif (errorCode == 'QUEUE_FULL') then
            return 'queue'
        elseif (_type(errorCode) == 'string' and _stringfind(errorCode, '^TRANSACTION_')) then
            return 'transaction'
        end
        return query and 'query_execution' or 'validation'
    end

    local function _classifyQueryError(errorMessage, errorCode)
        local message = _stringlower(_tostring(errorMessage or ''))
        local signatures = {
            { 'placeholder count does not match parameter count', 'PARAMETER_COUNT_MISMATCH' },
            { 'unsupported sql parameter type', 'UNSUPPORTED_PARAMETER_TYPE' },
            { 'sql parameters must', 'INVALID_PARAMETER_LIST' },
            { 'could not escape sql string parameter', 'PARAMETER_ESCAPE_FAILED' },
            { 'syntax error', 'SQL_SYNTAX_ERROR' },
            { 'no such table', 'TABLE_NOT_FOUND' },
            { 'does not exist', 'OBJECT_NOT_FOUND' },
            { "doesn't exist", 'OBJECT_NOT_FOUND' },
            { 'no such column', 'COLUMN_NOT_FOUND' },
            { 'unknown column', 'COLUMN_NOT_FOUND' },
            { 'unique constraint failed', 'UNIQUE_CONSTRAINT' },
            { 'duplicate entry', 'DUPLICATE_KEY' },
            { 'foreign key constraint', 'FOREIGN_KEY_CONSTRAINT' },
            { 'not null constraint failed', 'NOT_NULL_CONSTRAINT' },
            { 'cannot be null', 'NOT_NULL_CONSTRAINT' },
            { 'database is locked', 'DATABASE_LOCKED' },
            { 'database is busy', 'DATABASE_BUSY' },
            { 'deadlock', 'DATABASE_DEADLOCK' },
            { 'access denied', 'ACCESS_DENIED' },
            { 'permission denied', 'ACCESS_DENIED' },
            { 'no such function', 'FUNCTION_NOT_FOUND' },
            { 'datatype mismatch', 'DATA_TYPE_MISMATCH' },
            { 'data too long', 'DATA_TOO_LONG' },
            { 'incorrect integer value', 'DATA_TYPE_MISMATCH' },
            { 'unable to open database file', 'DATABASE_FILE_UNAVAILABLE' },
            { 'server has gone away', 'CONNECTION_LOST' },
            { 'lost connection', 'CONNECTION_LOST' }
        }

        for _, signature in _ipairs(signatures) do
            if _stringfind(message, signature[1], 1, true) then
                return signature[2]
            end
        end

        local errorCategories = {
            INVALID_PARAMETERS = 'INVALID_PARAMETERS',
            NOT_CONNECTED = 'CONNECTION_NOT_READY',
            CONNECTION_FAILED = 'CONNECTION_FAILED',
            CONNECTION_LOST = 'CONNECTION_LOST',
            QUERY_TIMEOUT = 'QUERY_TIMEOUT',
            WRITE_RESULT_UNKNOWN = 'WRITE_RESULT_UNKNOWN',
            QUEUE_FULL = 'QUEUE_FULL'
        }

        if errorCategories[errorCode] then
            return errorCategories[errorCode]
        end

        return 'UNCLASSIFIED_DRIVER_ERROR'
    end

    -- Function to detect and load available MySQL modules.
    -- Keep binary detection separate from successful require() results so diagnostics
    -- can show which DLLs were found even when the operating system cannot load them.
    local function _checkMySQLModules()
        mysqloo_available = false
        tmysql_available = false
        mysql_detected_binaries = { }
        mysql_load_errors = { }

        local isWindows = system.IsWindows()
        local isLinux = system.IsLinux()
        local arch = jit.arch
        local platform = nil

        if isWindows then
            platform = arch == 'x64' and 'win64' or 'win32'
        elseif isLinux then
            platform = arch == 'x64' and 'linux64' or 'linux'
        end

        mysql_platform = platform
        if (not platform) then
            _log('MySQL binary detection is unsupported on this platform')
            return false
        end

        local modules = {
            mysqloo = {
                filename = 'gmsv_mysqloo_' .. platform .. '.dll',
                path = 'bin/gmsv_mysqloo_' .. platform .. '.dll'
            },
            tmysql4 = {
                filename = 'gmsv_tmysql4_' .. platform .. '.dll',
                path = 'bin/gmsv_tmysql4_' .. platform .. '.dll'
            }
        }

        for name, module in _pairs(modules) do
            module.detected = _fileExists(module.path, 'LUA')
            if module.detected then
                _tableinsert(mysql_detected_binaries, module.filename)
                _log('Detected MySQL binary: ' .. module.filename)
            else
                _log('MySQL binary not found: ' .. module.filename)
            end
        end

        local preferred = config.PreferredModule == 'mysqloo' and 'mysqloo' or 'tmysql4'
        local order = preferred == 'mysqloo' and { 'mysqloo', 'tmysql4' } or { 'tmysql4', 'mysqloo' }

        for _, name in _ipairs(order) do
            local module = modules[name]
            if module.detected then
                local ok, loadError = _pcall(require, name)
                if ok then
                    if name == 'mysqloo' then
                        mysqloo_available = true
                    else
                        tmysql_available = true
                    end
                    _log(name .. ' module loaded successfully')
                    break
                end

                mysql_load_errors[name] = _tostring(loadError)
                _log('Failed to load ' .. name .. ' module: ' .. _tostring(loadError))
            end
        end

        if (not mysqloo_available and not tmysql_available) then
            if (#mysql_detected_binaries > 0) then
                _log('MySQL module DLL(s) were found, but none could be loaded')
            else
                _log('No MySQL module DLLs found in garrysmod/lua/bin/')
            end
        end

        return mysqloo_available or tmysql_available
    end
    _checkMySQLModules()


    -- Error handler function
    local function _handleError(errorMessage, query, errorCallback, errorCode)
        -- Never include an interpolated SQL statement in diagnostics. Driver errors
        -- can also echo values, so only emit a normalized category in debug logs.
        local safeMessage = errorMessage
        if query then
            safeMessage = 'Database query failed'
        end

        local fullError = LOG_PREFIX .. 'SQL Error: ' .. _tostring(safeMessage)
        if query then
            local backend = activeBackend or 'unknown'
            local driver = (backend == 'mysql') and (mysql_module or 'unavailable') or 'sqlite'
            local code = _tostring(errorCode or 'UNKNOWN')
            local kind = _queryKind(query)
            local stage = _queryFailureStage(errorCode, query)

            fullError = fullError .. ' [code=' .. code .. ' backend=' .. backend .. ' driver=' .. driver .. ' kind=' .. kind .. ' stage=' .. stage .. '] in query: [redacted]'

            if logEnabled then
                _log('Query diagnostic: code=' .. code .. ' backend=' .. backend .. ' driver=' .. driver .. ' kind=' .. kind .. ' stage=' .. stage .. ' category=' .. _classifyQueryError(errorMessage, errorCode) .. ' (SQL and parameter values omitted)')
            end
        end

        _log(fullError)
        
        if errorCallback then
            _safeCallback(errorCallback, fullError, errorCode)
        else
            _ErrorNoHalt(fullError .. '\n')
        end
        
        return false
    end

    -- Initialize the database connection
    local function _clearTimer(timerName)
        if _timerRemove then
            _timerRemove(timerName)
        end
    end

    local function _invokePendingError(operation, message, errorCode)
        if operation.done then
            return
        end

        operation.done = true
        pendingQueries[operation.id] = nil
        _clearTimer(operation.timerName)
        _handleError(message, operation.query, operation.errorCallback, errorCode)
    end

    local function _failPendingQueries(message, errorCode)
        local pending = { }
        for _, operation in _pairs(pendingQueries) do
            _tableinsert(pending, operation)
        end

        for _, operation in _ipairs(pending) do
            local operationCode = errorCode
            if ((errorCode == 'CONNECTION_LOST' or errorCode == 'QUERY_TIMEOUT') and _queryMayWrite(operation.query)) then
                operationCode = 'WRITE_RESULT_UNKNOWN'
            end
            _invokePendingError(operation, message, operationCode)
        end
    end

    local function _failDeferredQueries(message, errorCode)
        local queued = deferredQueryQueue
        deferredQueryQueue = { }

        for _, queryData in _ipairs(queued) do
            _handleError(message, queryData.query, queryData.errorCallback, errorCode)
        end
    end

    local function _drainDeferredQueries()
        if (inTransaction or connectionState ~= STATE_READY or #deferredQueryQueue == 0) then
            return
        end

        local queued = deferredQueryQueue
        deferredQueryQueue = { }
        for _, queryData in _ipairs(queued) do
            DDIDB:Query(queryData.query, queryData.params, queryData.callback, queryData.errorCallback)
        end
    end

    local scheduleReconnect
    local startConnectionAttempt

    local function _startHealthCheck()
        _clearTimer(HEALTH_TIMER)
        healthCheckInFlight = false
        local interval = _tonumber(config.HealthCheckInterval) or 60
        if (activeBackend ~= 'mysql' or interval <= 0) then
            return
        end

        _timerCreate(HEALTH_TIMER, interval, 0, function()
            if (connectionState ~= STATE_READY or healthCheckInFlight) then
                return
            end

            healthCheckInFlight = true
            DDIDB:Query('SELECT 1', nil, function()
                healthCheckInFlight = false
            end, function()
                healthCheckInFlight = false
            end)
        end)
    end

    local function _setConnectionReady(generation)
        if (generation ~= connectionGeneration) then
            return
        end

        _clearTimer(CONNECT_TIMER)
        _clearTimer(RECONNECT_TIMER)
        reconnectScheduled = false
        reconnectAttempts = 0
        connectionState = STATE_READY
        initialized = true
        -- _status('Database connection established successfully (' .. activeBackend .. ').')
        _startHealthCheck()
        _drainDeferredQueries()
    end

    local function _connectionAttemptFailed(generation, reason)
        if (generation ~= connectionGeneration) then
            return
        end

        connectionGeneration = connectionGeneration + 1
        _clearTimer(CONNECT_TIMER)
        db_connection = nil
        initialized = false
        connectionState = STATE_DISCONNECTED
        _handleError('Database connection failed: ' .. _tostring(reason or 'unknown error'), nil, nil, 'CONNECTION_FAILED')
        scheduleReconnect(reason)
    end

    scheduleReconnect = function(reason)
        if reconnectScheduled then
            return false
        end

        reconnectAttempts = reconnectAttempts + 1
        local baseDelay = _mathmax(0.1, _tonumber(config.ReconnectBaseDelay) or 2)
        local maxDelay = _mathmax(baseDelay, _tonumber(config.ReconnectMaxDelay) or 30)
        local jitter = _mathmin(1, _mathmax(0, _tonumber(config.ReconnectJitter) or 0.2))
        -- Cap the exponent before calculating it to avoid numeric overflow during
        -- long outages. The delay still remains bounded by maxDelay.
        local exponent = _mathmin(reconnectAttempts - 1, 30)
        local delay = _mathmin(baseDelay * (2 ^ exponent), maxDelay)
        delay = delay * (1 + ((_mathrandom() * 2 - 1) * jitter))
        delay = _mathmax(0.1, delay)

        connectionState = STATE_RECONNECTING
        initialized = false
        reconnectScheduled = true
        _status(_stringformat('Reconnect attempt #%d scheduled in %.1f seconds.', reconnectAttempts, delay))

        _timerCreate(RECONNECT_TIMER, delay, 1, function()
            reconnectScheduled = false
            if (activeBackend == 'mysql') then
                startConnectionAttempt(true)
            end
        end)

        return true
    end

    startConnectionAttempt = function(isReconnect)
        if (activeBackend ~= 'mysql') then
            return false
        end

        connectionGeneration = connectionGeneration + 1
        local generation = connectionGeneration
        connectionState = isReconnect and STATE_RECONNECTING or STATE_CONNECTING
        initialized = false
        _clearTimer(CONNECT_TIMER)

        local timeout = _tonumber(config.ConnectionTimeout) or 15
        if (timeout > 0) then
            _timerCreate(CONNECT_TIMER, timeout, 1, function()
                if (generation == connectionGeneration and connectionState ~= STATE_READY) then
                    _connectionAttemptFailed(generation, 'connection timed out')
                end
            end)
        end

        if (mysql_module == 'mysqloo') then
            local ok, connection = _pcall(function()
                return mysqloo.connect(config.Host or 'localhost', config.User or 'root', config.Password or '', config.Database or 'gmod', config.Port or 3306)
            end)

            if (not ok or not connection) then
                _connectionAttemptFailed(generation, ok and 'driver returned no connection' or connection)
                return false
            end

            db_connection = connection
            connection.onConnected = function()
                if (generation ~= connectionGeneration) then
                    return
                end
                _setConnectionReady(generation)
            end
            connection.onConnectionFailed = function(_, err)
                _connectionAttemptFailed(generation, err)
            end

            local started, startError = _pcall(function()
                connection:connect()
            end)

            if (not started) then
                _connectionAttemptFailed(generation, startError)
                return false
            end
            return true
        end

        if (mysql_module == 'tmysql4') then
            local callSuccess, connected, result = _pcall(function()
                return tmysql.initialize(config.Host or 'localhost', config.User or 'root', config.Password or '', config.Database or 'gmod', config.Port or 3306, nil, --[[ socket ]] nil, --[[ flags ]] nil  --[[ charset ]])
            end)

            if (not callSuccess) then
                _connectionAttemptFailed(generation, connected)
                return false
            end

            if connected then
                db_connection = result
                _setConnectionReady(generation)
                return true
            end

            _connectionAttemptFailed(generation, result or 'unknown TMySQL4 error')
            return false
        end

        _connectionAttemptFailed(generation, 'no MySQL driver is available')
        return false
    end

    local function _markConnectionUnavailable(reason, errorCode)
        if (activeBackend ~= 'mysql' or connectionState == STATE_RECONNECTING or connectionState == STATE_DISCONNECTED) then
            return
        end

        connectionGeneration = connectionGeneration + 1
        _clearTimer(CONNECT_TIMER)
        _clearTimer(HEALTH_TIMER)
        db_connection = nil
        initialized = false
        connectionState = STATE_RECONNECTING
        healthCheckInFlight = false

        _failPendingQueries(reason or 'Database connection was lost', errorCode or 'CONNECTION_LOST')
        if (inTransaction and finishTransaction) then
            finishTransaction(false, nil, reason or 'Database connection was lost', errorCode or 'CONNECTION_LOST')
        end

        scheduleReconnect(reason)
    end

    local function isConnectionError(message)
        local text = _stringlower(_tostring(message or ''))
        local indicators = {
            'server has gone away',
            'lost connection',
            'connection lost',
            'connection closed',
            'connection refused',
            'connection reset',
            'not connected',
            'broken pipe',
            'socket error',
            'socket closed',
            'connection timed out',
            'connection timeout',
            'timed out',
            'network is unreachable',
            'could not connect',
            'transport endpoint'
        }

        for _, indicator in _ipairs(indicators) do
            if _stringfind(text, indicator, 1, true) then
                return true
            end
        end
        return false
    end

    function DDIDB:Initialize(cfg)
        -- This library intentionally does not invent database credentials or
        -- silently initialize itself: the embedding addon owns this configuration.
        cfg = cfg or { }

        -- Repeated lazy initialisation must not reset a healthy SQLite session.
        -- DDI-Chat and DDI-Forcefield both call Initialize() behind a bare
        -- "if not IsConnected()" guard; a reset while another addon is mid-query
        -- surfaces there as code=NOT_CONNECTED.
        if (initialized and connectionState == STATE_READY and activeBackend == 'sqlite' and not cfg.Enable and _isSameSqliteConfig(cfg)) then
            _log('Initialize skipped: SQLite session is already ready')
            return true
        end

        initCount = initCount + 1
        lastInitCaller = _captureCaller()
        lastRejection = ''

        _clearTimer(RECONNECT_TIMER)
        _clearTimer(CONNECT_TIMER)
        _clearTimer(HEALTH_TIMER)
        _clearTimer(TRANSACTION_TIMER)
        connectionGeneration = connectionGeneration + 1
        connectionState = STATE_DISCONNECTED
        initialized = false
        _failPendingQueries('Database was reinitialized', 'REINITIALIZED')
        if (inTransaction and finishTransaction) then
            finishTransaction(false, nil, 'Database was reinitialized', 'REINITIALIZED')
        end
        _failDeferredQueries('Database was reinitialized', 'REINITIALIZED')

        config = cfg
        if (config.Prefix == nil) then config.Prefix = '' end
        if (config.Debug == nil) then config.Debug = false end
        -- MySQL reconnection is always enabled. AutoReconnect and
        -- MaxReconnectAttempts are legacy config keys and are intentionally ignored.
        if (config.FallbackToSQLite == nil) then config.FallbackToSQLite = true end
        if (config.ConnectionTimeout == nil) then config.ConnectionTimeout = 15 end
        if (config.QueryTimeout == nil) then config.QueryTimeout = 30 end
        if (config.HealthCheckInterval == nil) then config.HealthCheckInterval = 60 end
        if (config.ReconnectBaseDelay == nil) then config.ReconnectBaseDelay = 2 end
        if (config.ReconnectMaxDelay == nil) then config.ReconnectMaxDelay = 30 end
        if (config.ReconnectJitter == nil) then config.ReconnectJitter = 0.2 end
        if (config.MaxDeferredQueries == nil) then config.MaxDeferredQueries = 1000 end
        if (config.MaxTransactionQueries == nil) then config.MaxTransactionQueries = 1000 end
        -- Migration-sensitive options stay opt-in: move/rename existing tables
        -- before enabling UsePrefix; strict identifier and WHERE checks do not
        -- change legacy callers unless explicitly enabled.
        if (config.UsePrefix == nil) then config.UsePrefix = false end
        if (config.StrictIdentifiers == nil) then config.StrictIdentifiers = false end
        if (config.RequireWhereForWrites == nil) then config.RequireWhereForWrites = false end
        if (config.TransactionTimeout == nil) then config.TransactionTimeout = 60 end

        -- Compatibility defaults: missing MySQL modules still fall back to SQLite,
        -- while prefixing and strict validation remain explicitly opt-in.
        logEnabled = config.Debug
        reconnectAttempts = 0
        reconnectScheduled = false
        transactionQueue = { }
        deferredQueryQueue = { }
        inTransaction = false
        transactionFinalizer = nil
        transactionState = 'IDLE'
        transactionCommitRequested = false
        activeTransactionExecution = nil
        connectionGeneration = connectionGeneration + 1
        initialized = false
        db_connection = nil
        mysql_module = nil

        _log('Initializing database connection')

        if config.Enable then
            if (not _checkMySQLModules()) then
                if (config.FallbackToSQLite) then
                    activeBackend = 'sqlite'
                    connectionState = STATE_READY
                    initialized = true
                    _warn('MySQL was requested but no supported module loaded; using SQLite because FallbackToSQLite is enabled')
                    return true
                end

                activeBackend = 'mysql'
                connectionState = STATE_DISCONNECTED

                local osName = system.IsWindows() and 'Windows' or (system.IsLinux() and 'Linux' or 'unsupported OS')
                local archName = jit.arch == 'x64' and '64-bit' or '32-bit'
                local platformName = nil

                if (system.IsWindows()) then
                    platformName = jit.arch == 'x64' and 'win64' or 'win32'
                elseif (system.IsLinux()) then
                    platformName = jit.arch == 'x64' and 'linux64' or 'linux'
                end

                local expectedModules = 'Could not determine the expected module filename for this platform.'
                if (platformName) then
                    expectedModules = 'Expected module filename(s): gmsv_mysqloo_' .. platformName .. '.dll or gmsv_tmysql4_' .. platformName .. '.dll'
                end

                local detectedModules = 'Detected DLL(s): none.'
                if (#mysql_detected_binaries > 0) then
                    detectedModules = 'Detected DLL(s): ' .. _tableconcat(mysql_detected_binaries, ', ') .. '.'
                end

                local loadErrors = { }
                for name, loadError in _pairs(mysql_load_errors) do
                    _tableinsert(loadErrors, name .. ': ' .. loadError)
                end

                local loadErrorText = ''
                if (#loadErrors > 0) then
                    loadErrorText = '\nModule load error(s): ' .. _tableconcat(loadErrors, ' | ')
                elseif (#mysql_detected_binaries == 0) then
                    loadErrorText = '\nNo compatible module DLL was found in garrysmod/lua/bin/.'
                end

                _warn(
                    'MySQL was requested, but no supported MySQL module could be loaded.\n' ..
                    'Server platform: ' .. osName .. ' (' .. archName .. ').\n' ..
                    expectedModules .. '\n' ..
                    detectedModules .. loadErrorText .. '\n' ..
                    'Install one compatible module into garrysmod/lua/bin/ and restart the server.\n' ..
                    'MySQLOO downloads: https://github.com/FredyH/MySQLOO/releases\n' ..
                    'TMySQL4 downloads: https://github.com/SuperiorServers/gm_tmysql4/releases\n' ..
                    'If the file is already installed, check its OS/architecture and required runtime dependencies.\n' ..
                    'FallbackToSQLite is disabled; DDIDB will not switch to SQLite.'
                )
                return false
            end

            activeBackend = 'mysql'
            if mysqloo_available then
                mysql_module = 'mysqloo'
            elseif tmysql_available then
                mysql_module = 'tmysql4'
            end

            if (not mysql_module) then
                connectionState = STATE_DISCONNECTED
                return false
            end

            _log('Requested MySQL backend; selected ' .. mysql_module)
            return startConnectionAttempt(false)
        end

        activeBackend = 'sqlite'
        connectionState = STATE_READY
        initialized = true
        _log('Using SQLite database')
        return true
    end

    -- Check if the selected database is connected and ready. MySQL drivers that
    -- expose a live status method are consulted; otherwise the periodic SELECT 1
    -- health check is the driver's availability signal.
    function DDIDB:IsConnected()
        if (connectionState ~= STATE_READY or not initialized) then
            return false
        end

        if (activeBackend == 'mysql' and not db_connection) then
            _markConnectionUnavailable('MySQL connection object is missing', 'CONNECTION_LOST')
            return false
        end

        if (activeBackend == 'mysql' and db_connection) then
            local statusFunction = db_connection.IsConnected or db_connection.isConnected
            if (_type(statusFunction) == 'function') then
                local ok, status = _pcall(statusFunction, db_connection)
                if (ok and status == false) then
                    _markConnectionUnavailable('MySQL driver reports a closed connection', 'CONNECTION_LOST')
                    return false
                end
            elseif (mysql_module == 'mysqloo' and _type(db_connection.status) == 'function' and mysqloo and mysqloo.DATABASE_CONNECTED ~= nil) then
                local ok, status = _pcall(db_connection.status, db_connection)
                if (ok and status ~= mysqloo.DATABASE_CONNECTED) then
                    _markConnectionUnavailable('MySQLOO reports a closed connection', 'CONNECTION_LOST')
                    return false
                end
            end
        end

        return true
    end

    function DDIDB:GetState()
        return connectionState
    end

    function DDIDB:GetDriver()
        return activeBackend == 'mysql' and mysql_module or activeBackend
    end

    --- Returns a snapshot of the database state for console diagnostics.
    -- Usage: lua_run PrintTable(DDIDB:GetDiagnostics())
    -- @return table
    function DDIDB:GetDiagnostics()
        return {
            state = connectionState,
            initialized = initialized,
            backend = activeBackend,
            driver = (activeBackend == 'mysql') and (mysql_module or 'unavailable') or 'sqlite',
            initCount = initCount,
            lastInitCaller = lastInitCaller
        }
    end

    -- Wait for database connection (with callback)
    function DDIDB:WaitForConnection(callback, timeout)
        timeout = _tonumber(timeout) or 60
        local startTime = _SysTime()
        local timerName = TIMER_PREFIX .. 'WaitConnection_' .. _mathrandom(1000000)
        local lastLogTime = 0

        local function finish(ok)
            _clearTimer(timerName)
            _safeCallback(callback, ok)
        end

        if self:IsConnected() then
            _safeCallback(callback, true)
            return
        end

        _timerCreate(timerName, 0.5, 0, function()
            local elapsed = _SysTime() - startTime
            
            -- We log the progress every 5 seconds
            if (elapsed - lastLogTime >= 5) then
                lastLogTime = elapsed
                if (not self:IsConnected()) then
                    _log(_stringformat('Waiting for connection... (%.0f/%.0f seconds)', elapsed, timeout))
                end
            end
            
            if self:IsConnected() then
                _log(_stringformat('Connection is ready after %.1f seconds', elapsed))
                finish(true)
            elseif (elapsed >= timeout) then
                _log(_stringformat('Waiting time exceeded (%.0f seconds)', timeout))
                finish(false)
            end
        end)
    end

    -- Check if using MySQL
    function DDIDB:IsMySQL()
        return activeBackend == 'mysql'
    end

    local function _isValidIdentifier(name, allowWildcard)
        if (_type(name) ~= 'string' or name == '') then
            return false
        end

        if (allowWildcard and name == '*') then
            return true
        end

        if (_stringfind(name, '[^A-Za-z0-9_%.]')) then
            return false
        end

        for part in _stringgmatch(name, '[^%.]+') do
            if (not _stringmatch(part, '^[A-Za-z_][A-Za-z0-9_]*$')) then
                return false
            end
        end

        return not _stringfind(name, '%.%.') and _stringsub(name, 1, 1) ~= '.' and _stringsub(name, -1) ~= '.'
    end

    -- Prefixing is disabled by default. When enabled, a safe prefix is applied to
    -- the final segment of a simple or schema-qualified name; aliases are not
    -- accepted, and a name already starting with that prefix is left unchanged.
    -- Get table name with prefix
    function DDIDB:TableName(name)
        if (_type(name) ~= 'string' or name == '') then
            return nil, 'Table name must be a non-empty string'
        end

        if (config.StrictIdentifiers or config.UsePrefix) then
            if (not _isValidIdentifier(name, false)) then
                return nil, 'Invalid table identifier'
            end
        end

        if (not config.UsePrefix or config.Prefix == '') then
            return name
        end

        local _, qualifierCount = name:gsub('%.', '')
        if (qualifierCount > 1) then
            return nil, 'Table prefixing supports at most one schema qualifier'
        end

        local prefix = _tostring(config.Prefix)
        if (not _stringmatch(prefix, '^[A-Za-z_][A-Za-z0-9_]*$')) then
            return nil, 'Invalid table prefix'
        end

        local schema, tableName = _stringmatch(name, '^(.*%.)([^%.]+)$')
        schema = schema or ''
        tableName = tableName or name
        if (_stringsub(tableName, 1, #prefix) == prefix) then
            return name
        end

        return schema .. prefix .. tableName
    end

    local function _resolveTableName(self, name, errorCallback)
        local resolved, err = self:TableName(name)
        if (not resolved) then
            _handleError(err or 'Invalid table name', nil, errorCallback, 'INVALID_IDENTIFIER')
            return nil
        end
        return resolved
    end

    local function _splitQualifiedTableName(name)
        local schema, tableName = _stringmatch(name, '^([A-Za-z_][A-Za-z0-9_]*)%.([A-Za-z_][A-Za-z0-9_]*)$')
        return schema, tableName or name
    end

    local function _validateIdentifierOption(name, allowWildcard, label, errorCallback)
        if (config.StrictIdentifiers and not _isValidIdentifier(name, allowWildcard)) then
            _handleError('Invalid ' .. label .. ' identifier', nil, errorCallback, 'INVALID_IDENTIFIER')
            return false
        end
        return true
    end

    local function _validateColumnList(columns, errorCallback)
        if (not config.StrictIdentifiers or columns == nil) then
            return true
        end

        if (_type(columns) ~= 'table') then
            _handleError('Columns must be a list of identifiers in strict identifier mode', nil, errorCallback, 'INVALID_IDENTIFIER')
            return false
        end

        local count, maxIndex = 0, 0
        for index in _pairs(columns) do
            if (_type(index) ~= 'number' or index < 1 or index % 1 ~= 0) then
                _handleError('Columns must be a sequential list in strict identifier mode', nil, errorCallback, 'INVALID_IDENTIFIER')
                return false
            end
            count = count + 1
            maxIndex = _mathmax(maxIndex, index)
        end

        if (count ~= maxIndex) then
            _handleError('Columns must not contain gaps in strict identifier mode', nil, errorCallback, 'INVALID_IDENTIFIER')
            return false
        end

        for index = 1, maxIndex do
            local column = columns[index]
            if (not _validateIdentifierOption(column, true, 'column', errorCallback)) then
                return false
            end
        end
        return true
    end

    local function _validateOrderBy(orderBy, errorCallback)
        if (orderBy == nil or orderBy == '') then
            return true
        end

        if (_type(orderBy) ~= 'string') then
            _handleError('ORDER BY must be a string', nil, errorCallback, 'INVALID_IDENTIFIER')
            return false
        end

        if (not config.StrictIdentifiers) then
            return true
        end

        for clause in _stringgmatch(orderBy, '[^,]+') do
            local column = _stringmatch(clause, '^%s*([A-Za-z_][A-Za-z0-9_%.]*)%s*$')
            if (not column) then
                column = _stringmatch(clause, '^%s*([A-Za-z_][A-Za-z0-9_%.]*)%s+[Aa][Ss][Cc]%s*$')
            end

            if (not column) then
                column = _stringmatch(clause, '^%s*([A-Za-z_][A-Za-z0-9_%.]*)%s+[Dd][Ee][Ss][Cc]%s*$')
            end

            if (not column or not _isValidIdentifier(column, false)) then
                _handleError('Invalid ORDER BY expression in strict identifier mode', nil, errorCallback, 'INVALID_IDENTIFIER')
                return false
            end
        end
        return true
    end

    local function _validateWhereClause(whereClause, errorCallback)
        if (whereClause == nil or whereClause == '') then
            return true
        end

        if (_type(whereClause) ~= 'string') then
            _handleError('WHERE clause must be a string', nil, errorCallback, 'INVALID_WHERE')
            return false
        end

        if (not config.StrictIdentifiers) then
            return true
        end

        if (_stringfind(whereClause, '[\'"`;]') or _stringfind(whereClause, '%-%-') or _stringfind(whereClause, '/%*') or _stringfind(whereClause, '%*/') or _stringfind(whereClause, '[^A-Za-z0-9_%.%s%?%(%)<>=!]')) then
            _handleError('Raw WHERE clause is not allowed in strict identifier mode; use identifiers and ? parameters only', nil, errorCallback, 'INVALID_WHERE')
            return false
        end

        local allowedKeywords = {
            AND = true, OR = true, NOT = true, IS = true, NULL = true, IN = true,
            LIKE = true, BETWEEN = true, ESCAPE = true, TRUE = true, FALSE = true
        }

        local forbiddenKeywords = {
            SELECT = true, INSERT = true, UPDATE = true, DELETE = true, REPLACE = true,
            CREATE = true, ALTER = true, DROP = true, TRUNCATE = true, UNION = true,
            INTERSECT = true, EXCEPT = true, WITH = true, FROM = true, JOIN = true,
            LEFT = true, RIGHT = true, INNER = true, OUTER = true, CROSS = true,
            ORDER = true, GROUP = true, BY = true, HAVING = true, LIMIT = true,
            OFFSET = true, INTO = true, VALUES = true, SET = true, PRAGMA = true,
            ATTACH = true, DETACH = true, VACUUM = true, EXEC = true, CALL = true,
            EXISTS = true, CASE = true, WHEN = true, THEN = true, ELSE = true,
            END = true, COLLATE = true, REGEXP = true, GLOB = true, MATCH = true
        }

        for _, word, wordEnd in _stringgmatch(whereClause, '()([A-Za-z_][A-Za-z0-9_]*)()') do
            local upper = _stringupper(word)
            if forbiddenKeywords[upper] then
                _handleError('SQL structure keywords are not allowed in strict WHERE clauses', nil, errorCallback, 'INVALID_WHERE')
                return false
            end

            if (not allowedKeywords[upper] and not _isValidIdentifier(word, false)) then
                _handleError('Invalid identifier in WHERE clause', nil, errorCallback, 'INVALID_IDENTIFIER')
                return false
            end

            local rest = _stringsub(whereClause, wordEnd)
            if (not allowedKeywords[upper] and _stringmatch(rest, '^%s*%(')) then
                _handleError('SQL functions are not allowed in strict WHERE clauses', nil, errorCallback, 'INVALID_WHERE')
                return false
            end
        end
        return true
    end

    local function _hasWhereClause(whereClause)
        return _type(whereClause) == 'string' and whereClause:match('%S') ~= nil
    end

    local function _checkWriteWhere(whereClause, operation, errorCallback)
        if _hasWhereClause(whereClause) then
            return true
        end

        _warn(operation .. ' called without WHERE; the whole table may be affected')
        if config.RequireWhereForWrites then
            _handleError(operation .. ' requires a non-empty WHERE clause in strict write mode', nil, errorCallback, 'WHERE_REQUIRED')
            return false
        end
        return true
    end

    -- Escape a string for SQL
    function DDIDB:Escape(str)
        if (not initialized) then
            _error('Database not initialized')
            return str
        end
        
        if self:IsMySQL() then
            if (mysql_module == 'mysqloo' and db_connection) then
                return db_connection:escape(_tostring(str))
            elseif (mysql_module == 'tmysql4' and db_connection) then
                return db_connection:Escape(_tostring(str))
            end
        end
        
        -- SQLite escape (basic)
        return sql.SQLStr(_tostring(str), true)
    end

    -- Replace only parameter markers outside quoted strings and SQL comments. This
    -- is the portable fallback for GMod drivers that do not expose native binds.
    local function _processSQLWithParams(self, sqlQuery, params)
        if (_type(sqlQuery) ~= 'string' or sqlQuery == '') then
            return nil, 'SQL query must be a non-empty string'
        end

        if (params == nil) then
            params = { }
        elseif (_type(params) ~= 'table') then
            return nil, 'SQL parameters must be an array'
        end

        local paramCount = 0
        local maxIndex = 0
        for key in _pairs(params) do
            if (_type(key) ~= 'number' or key < 1 or key % 1 ~= 0) then
                return nil, 'SQL parameters must use consecutive positive integer indexes'
            end
            paramCount = paramCount + 1
            maxIndex = _mathmax(maxIndex, key)
        end

        if (paramCount ~= maxIndex) then
            return nil, 'SQL parameters must not contain gaps'
        end

        local function _encodeValue(value)
            if (value == NULL_VALUE) then
                return 'NULL'
            elseif (_type(value) == 'string') then
                local ok, escaped = _pcall(function()
                    return self:Escape(value)
                end)

                if (not ok or _type(escaped) ~= 'string') then
                    return nil, 'Could not escape SQL string parameter'
                end
                -- Keep string literals single-quoted for SQLite and MySQL.
                return "'" .. escaped .. "'"
            elseif (_type(value) == 'boolean') then
                return value and '1' or '0'
            elseif (_type(value) == 'number') then
                if (value ~= value or value == math.huge or value == -math.huge) then
                    return nil, 'SQL numeric parameters must be finite'
                end
                return _stringformat('%.17g', value)
            end
            return nil, 'Unsupported SQL parameter type: ' .. _type(value)
        end

        local result = { }
        local index = 1
        local parameterIndex = 1
        local quote = nil
        local lineComment = false
        local blockComment = false
        local length = #sqlQuery

        while (index <= length) do
            local character = _stringsub(sqlQuery, index, index)
            local nextCharacter = _stringsub(sqlQuery, index + 1, index + 1)

            if lineComment then
                _tableinsert(result, character)
                if (character == '\n' or character == '\r') then
                    lineComment = false
                end
                index = index + 1
            elseif (blockComment) then
                _tableinsert(result, character)
                if (character == '*' and nextCharacter == '/') then
                    _tableinsert(result, nextCharacter)
                    index = index + 2
                    blockComment = false
                else
                    index = index + 1
                end
            elseif quote then
                _tableinsert(result, character)
                if (character == '\\' and index < length) then
                    _tableinsert(result, nextCharacter)
                    index = index + 2
                elseif (character == quote) then
                    if (nextCharacter == quote) then
                        _tableinsert(result, nextCharacter)
                        index = index + 2
                    else
                        quote = nil
                        index = index + 1
                    end
                else
                    index = index + 1
                end
            elseif (character == "'" or character == '"' or character == '`') then
                quote = character
                _tableinsert(result, character)
                index = index + 1
            elseif (character == '-' and nextCharacter == '-') then
                lineComment = true
                _tableinsert(result, character .. nextCharacter)
                index = index + 2
            elseif (character == '#') then
                lineComment = true
                _tableinsert(result, character)
                index = index + 1
            elseif (character == '/' and nextCharacter == '*') then
                blockComment = true
                _tableinsert(result, character .. nextCharacter)
                index = index + 2
            elseif (character == '?') then
                if (parameterIndex > paramCount) then
                    return nil, 'SQL placeholder count does not match parameter count'
                end

                local replacement, errorMessage = _encodeValue(params[parameterIndex])
                if (not replacement) then
                    return nil, errorMessage
                end

                _tableinsert(result, replacement)
                parameterIndex = parameterIndex + 1
                index = index + 1
            else
                _tableinsert(result, character)
                index = index + 1
            end
        end

        if (parameterIndex - 1 ~= paramCount) then
            return nil, 'SQL placeholder count does not match parameter count'
        end
        return _tableconcat(result)
    end

    executeStatement = function(processedQuery, callback, errorCallback)
        if (not DDIDB:IsConnected()) then
            _noteQueryRejection()
            return _handleError('Database not connected', processedQuery, errorCallback, 'NOT_CONNECTED')
        end

        nextQueryID = nextQueryID + 1
        local queryID = nextQueryID
        local kind = _queryKind(processedQuery)
        _log('Executing ' .. kind .. ' query #' .. queryID .. ' on ' .. activeBackend)

        if (activeBackend == 'mysql') then
            if (not db_connection) then
                return _handleError('No MySQL connection available', processedQuery, errorCallback, 'NOT_CONNECTED')
            end

            local operation = {
                id = queryID,
                query = processedQuery,
                errorCallback = errorCallback,
                done = false,
                timerName = TIMER_PREFIX .. 'QueryTimeout_' .. queryID,
                generation = connectionGeneration
            }
            pendingQueries[queryID] = operation

            local function _finishSuccess(result)
                if operation.done then
                    return
                end

                if (operation.generation ~= connectionGeneration or connectionState ~= STATE_READY) then
                    _invokePendingError(operation, 'Database connection changed before query completed', 'CONNECTION_LOST')
                    return
                end

                operation.done = true
                pendingQueries[queryID] = nil
                _clearTimer(operation.timerName)
                _safeCallback(callback, result)
            end

            local function _finishFailure(message)
                if operation.done then
                    return
                end

                local lost = isConnectionError(message)
                local errorCode = lost and (_queryMayWrite(operation.query) and 'WRITE_RESULT_UNKNOWN' or 'CONNECTION_LOST') or 'QUERY_FAILED'
                _invokePendingError(operation, message or 'Database query failed', errorCode)
                if lost then
                    _markConnectionUnavailable(message, 'CONNECTION_LOST')
                end
            end

            local queryTimeout = _tonumber(config.QueryTimeout) or 30
            if (queryTimeout > 0) then
                _timerCreate(operation.timerName, queryTimeout, 1, function()
                    if operation.done then
                        return
                    end
                    local errorCode = _queryMayWrite(operation.query) and 'WRITE_RESULT_UNKNOWN' or 'QUERY_TIMEOUT'
                    _invokePendingError(operation, 'Database query timed out', errorCode)
                    _markConnectionUnavailable('Database query timed out', 'QUERY_TIMEOUT')
                end)
            end

            if (mysql_module == 'mysqloo') then
                local ok, queryObject = _pcall(function()
                    return db_connection:query(processedQuery)
                end)

                if (not ok or not queryObject) then
                    _finishFailure(ok and 'MySQLOO returned no query object' or queryObject)
                    return false
                end

                queryObject.onSuccess = function(_, data)
                    local affected = 0
                    local lastID = 0
                    if (_type(queryObject.affectedRows) == 'function') then
                        local okAffected, value = _pcall(queryObject.affectedRows, queryObject)
                        if (okAffected) then
                            affected = value or 0
                        end
                    end

                    if (_type(queryObject.lastInsert) == 'function') then
                        local okLastID, value = _pcall(queryObject.lastInsert, queryObject)
                        if okLastID then
                            lastID = value or 0
                        end
                    end

                    _finishSuccess({
                        status = true,
                        affected = affected,
                        lastID = lastID,
                        results = data
                    })
                end

                queryObject.onError = function(_, err)
                    _finishFailure(err)
                end

                local started, startError = _pcall(function()
                    queryObject:start()
                end)

                if (not started) then
                    _finishFailure(startError)
                    return false
                end
                return true
            elseif (mysql_module == 'tmysql4') then
                local ok, startError = _pcall(function()
                    db_connection:Query(processedQuery, function(_, status, data, lastID, affected, err)
                        if status then
                            _finishSuccess({
                                status = true,
                                affected = affected or 0,
                                lastID = lastID or 0,
                                results = data
                            })
                        else
                            _finishFailure(err or 'TMySQL4 query failed')
                        end
                    end)
                end)

                if (not ok) then
                    _finishFailure(startError)
                    return false
                end
                return true
            end

            _finishFailure('No supported MySQL query driver is available')
            return false
        end

        local success, result = _pcall(function()
            local kind = _queryKind(processedQuery)
            if (kind == 'begin' or kind == 'commit' or kind == 'rollback') then
                local queryResult = sql.Query(processedQuery)
                local queryError = sql.LastError()
                if (queryError and queryError ~= '') then
                    _error(queryError)
                end

                if (queryResult == false) then
                    _error('SQLite transaction command failed')
                end

                return {
                    status = true,
                    affected = 0,
                    lastID = 0,
                    results = { }
                }
            end

            local queryResult = sql.Query(processedQuery)
            local queryError = sql.LastError()
            if (queryError and queryError ~= '') then
                _error(queryError)
            end

            if (queryResult == false) then
                _error('SQLite query failed')
            end

            local lastID = 0
            if (kind == 'insert' or kind == 'replace') then
                local lastIDResult = sql.Query('SELECT last_insert_rowid() as id')
                if (lastIDResult and lastIDResult[1] and lastIDResult[1].id) then
                    lastID = _tonumber(lastIDResult[1].id) or 0
                end
            end

            local affected = 0
            if (kind == 'insert' or kind == 'replace' or kind == 'update' or kind == 'delete') then
                local changesResult = sql.Query('SELECT changes() as c')
                if (changesResult and changesResult[1]) then
                    affected = _tonumber(changesResult[1].c) or 0
                end
            end

            return {
                status = true,
                affected = affected,
                lastID = lastID,
                results = queryResult or { }
            }
        end)

        if success then
            _safeCallback(callback, result)
            return true
        end
        return _handleError(result, processedQuery, errorCallback, 'QUERY_FAILED')
    end

    -- Execute a query with parameters. During an explicit transaction, plain Query
    -- calls are held for after the transaction; use QueueQuery to join that
    -- transaction deliberately and avoid capturing unrelated addon queries.
    function DDIDB:Query(sqlQuery, params, callback, errorCallback)
        if (not initialized) then
            _noteQueryRejection()
            return _handleError('Database not initialized', sqlQuery, errorCallback, 'NOT_CONNECTED')
        end

        local processedQuery, processError = _processSQLWithParams(self, sqlQuery, params)
        if (not processedQuery) then
            return _handleError(processError, sqlQuery, errorCallback, 'INVALID_PARAMETERS')
        end

        if inTransaction then
            local maxDeferred = _tonumber(config.MaxDeferredQueries) or 1000
            if (#deferredQueryQueue >= maxDeferred) then
                return _handleError('Deferred query queue is full', processedQuery, errorCallback, 'QUEUE_FULL')
            end

            _tableinsert(deferredQueryQueue, {
                query = processedQuery,
                params = nil,
                callback = callback,
                errorCallback = errorCallback
            })

            _log('Query deferred until the active transaction finishes')
            return true
        end

        return executeStatement(processedQuery, callback, errorCallback)
    end

    local function _markAutoIncrementTokens(text)
        local result = { }
        local index = 1
        local length = #text
        local quote = nil
        local lineComment = false
        local blockComment = false

        while (index <= length) do
            local character = _stringsub(text, index, index)
            local nextCharacter = _stringsub(text, index + 1, index + 1)
            if lineComment then
                _tableinsert(result, character)
                if (character == '\n' or character == '\r') then lineComment = false end
                index = index + 1
            elseif blockComment then
                _tableinsert(result, character)
                if (character == '*' and nextCharacter == '/') then
                    _tableinsert(result, nextCharacter)
                    index = index + 2
                    blockComment = false
                else
                    index = index + 1
                end
            elseif quote then
                _tableinsert(result, character)
                if (character == '\\' and index < length) then
                    _tableinsert(result, nextCharacter)
                    index = index + 2
                elseif (character == quote) then
                    if (nextCharacter == quote) then
                        _tableinsert(result, nextCharacter)
                        index = index + 2
                    else
                        quote = nil
                        index = index + 1
                    end
                else
                    index = index + 1
                end
            elseif (character == "'" or character == '"' or character == '`') then
                quote = character
                _tableinsert(result, character)
                index = index + 1
            elseif (character == '-' and nextCharacter == '-') then
                lineComment = true
                _tableinsert(result, character .. nextCharacter)
                index = index + 2
            elseif (character == '#') then
                lineComment = true
                _tableinsert(result, character)
                index = index + 1
            elseif (character == '/' and nextCharacter == '*') then
                blockComment = true
                _tableinsert(result, character .. nextCharacter)
                index = index + 2
            else
                local token = _stringmatch(_stringsub(text, index), '^([A-Za-z_][A-Za-z0-9_]*)')
                if (token and _stringupper(token) == 'AUTO_INCREMENT') then
                    _tableinsert(result, '__DDIDB_AUTO_INCREMENT__')
                    index = index + #token
                else
                    _tableinsert(result, character)
                    index = index + 1
                end
            end
        end
        return _tableconcat(result)
    end

    local function _transformColumnDefinition(definition, hasColumnName)
        local replacements = {
            VARCHAR = 'TEXT',
            TEXT = 'TEXT',
            TINYINT = 'INTEGER',
            SMALLINT = 'INTEGER',
            MEDIUMINT = 'INTEGER',
            INT = 'INTEGER',
            BIGINT = 'INTEGER',
            DATETIME = 'TEXT',
            TIMESTAMP = 'TEXT'
        }

        local sizedTypes = {
            VARCHAR = true, TEXT = true, TINYINT = true,
            SMALLINT = true, MEDIUMINT = true, INT = true, BIGINT = true
        }

        local marked = _markAutoIncrementTokens(definition)
        local typeStart = 1
        local length = #marked

        local function skipWhitespace(position)
            while (position <= length and _stringmatch(_stringsub(marked, position, position), '%s')) do
                position = position + 1
            end
            return position
        end

        if hasColumnName then
            local nameStart = skipWhitespace(typeStart)
            local first = _stringsub(marked, nameStart, nameStart)
            if (first == '"' or first == '`' or first == '[') then
                local close = first == '[' and ']' or first
                local closePosition = _stringfind(marked, close, nameStart + 1, true)
                if (not closePosition) then
                    return marked
                end
                typeStart = closePosition + 1
            else
                local name = _stringmatch(_stringsub(marked, nameStart), '^([A-Za-z_][A-Za-z0-9_]*)')
                if (not name) then
                    return marked
                end
                typeStart = nameStart + #name
            end
        end

        typeStart = skipWhitespace(typeStart)
        local token = _stringmatch(_stringsub(marked, typeStart), '^([A-Za-z_][A-Za-z0-9_]*)')
        if (not token) then
            return marked
        end

        local upper = _stringupper(token)
        local replacement = replacements[upper]
        if (not replacement) then
            return marked
        end

        local tokenEnd = typeStart + #token
        local tailStart = tokenEnd
        if sizedTypes[upper] then
            local sizeStart = skipWhitespace(tokenEnd)
            local size = _stringmatch(_stringsub(marked, sizeStart), '^%(%s*%d+%s*%)')
            if size then
                tailStart = sizeStart + #size
            end
        end

        return _stringsub(marked, 1, typeStart - 1) .. replacement .. _stringsub(marked, tailStart)
    end

    local function _splitSchemaDefinitions(schema)
        local definitions = { }
        local start = 1
        local index = 1
        local depth = 0
        local quote = nil
        local lineComment = false
        local blockComment = false
        local length = #schema

        while (index <= length) do
            local character = _stringsub(schema, index, index)
            local nextCharacter = _stringsub(schema, index + 1, index + 1)
            if lineComment then
                if (character == '\n' or character == '\r') then
                    lineComment = false
                end
            elseif blockComment then
                if (character == '*' and nextCharacter == '/') then
                    index = index + 1
                    blockComment = false
                end
            elseif quote then
                if (character == '\\') then
                    index = index + 1
                elseif (character == quote) then
                    if (nextCharacter == quote) then
                        index = index + 1
                    else
                        quote = nil
                    end
                end
            elseif (character == "'" or character == '"' or character == '`') then
                quote = character
            elseif (character == '-' and nextCharacter == '-') then
                lineComment = true
                index = index + 1
            elseif (character == '#') then
                lineComment = true
            elseif (character == '/' and nextCharacter == '*') then
                blockComment = true
                index = index + 1
            elseif (character == '(') then
                depth = depth + 1
            elseif (character == ')') then
                depth = _mathmax(0, depth - 1)
            elseif (character == ',' and depth == 0) then
                _tableinsert(definitions, _stringsub(schema, start, index - 1))
                start = index + 1
            end
            index = index + 1
        end

        _tableinsert(definitions, _stringsub(schema, start))
        return definitions
    end

    local function _removeAutoIncrementAndPrimaryKey(tail)
        local result = { }
        local index = 1
        local length = #tail
        local quote = nil
        local lineComment = false
        local blockComment = false
        local foundPrimaryKey = false

        while (index <= length) do
            local character = _stringsub(tail, index, index)
            local nextCharacter = _stringsub(tail, index + 1, index + 1)
            if lineComment then
                _tableinsert(result, character)
                if (character == '\n' or character == '\r') then
                    lineComment = false
                end
                index = index + 1
            elseif blockComment then
                _tableinsert(result, character)
                if (character == '*' and nextCharacter == '/') then
                    _tableinsert(result, nextCharacter)
                    index = index + 2
                    blockComment = false
                else
                    index = index + 1
                end
            elseif quote then
                _tableinsert(result, character)
                if (character == '\\' and index < length) then
                    _tableinsert(result, nextCharacter)
                    index = index + 2
                elseif (character == quote) then
                    if (nextCharacter == quote) then
                        _tableinsert(result, nextCharacter)
                        index = index + 2
                    else
                        quote = nil
                        index = index + 1
                    end
                else
                    index = index + 1
                end
            elseif (character == "'" or character == '"' or character == '`') then
                quote = character
                _tableinsert(result, character)
                index = index + 1
            elseif (character == '-' and nextCharacter == '-') then
                lineComment = true
                _tableinsert(result, character .. nextCharacter)
                index = index + 2
            elseif (character == '#') then
                lineComment = true
                _tableinsert(result, character)
                index = index + 1
            elseif (character == '/' and nextCharacter == '*') then
                blockComment = true
                _tableinsert(result, character .. nextCharacter)
                index = index + 2
            elseif (_stringsub(tail, index, index + 23) == '__DDIDB_AUTO_INCREMENT__') then
                index = index + 24
            else
                local token = _stringmatch(_stringsub(tail, index), '^([A-Za-z_][A-Za-z0-9_]*)')
                if (token and _stringupper(token) == 'PRIMARY') then
                    local keyStart = index + #token
                    while _stringmatch(_stringsub(tail, keyStart, keyStart), '%s') do
                        keyStart = keyStart + 1
                    end

                    local keyToken = _stringmatch(_stringsub(tail, keyStart), '^([A-Za-z_][A-Za-z0-9_]*)')
                    if (keyToken and _stringupper(keyToken) == 'KEY') then
                        foundPrimaryKey = true
                        index = keyStart + #keyToken
                    else
                        _tableinsert(result, character)
                        index = index + 1
                    end
                else
                    _tableinsert(result, character)
                    index = index + 1
                end
            end
        end

        return _tableconcat(result), foundPrimaryKey
    end

    local function _convertSchemaForSQLite(schema)
        if (_type(schema) ~= 'string' or schema == '') then
            return nil, 'Schema must be a non-empty string'
        end

        local definitions = _splitSchemaDefinitions(schema)
        for index, definition in _ipairs(definitions) do
            definition = _transformColumnDefinition(definition, true)
            if _stringfind(definition, '__DDIDB_AUTO_INCREMENT__', 1, true) then
                local columnPrefix, tail = _stringmatch(definition, '^(%s*.-)%s+INTEGER(.*)$')
                if (not columnPrefix or not columnPrefix:match('%S')) then
                    return nil, 'SQLite AUTO_INCREMENT conversion requires an inline INTEGER PRIMARY KEY'
                end

                local cleanTail, hasPrimaryKey = _removeAutoIncrementAndPrimaryKey(tail)
                if (not hasPrimaryKey) then
                    return nil, 'SQLite AUTO_INCREMENT conversion requires an inline INTEGER PRIMARY KEY'
                end

                tail = cleanTail
                definitions[index] = columnPrefix .. ' INTEGER PRIMARY KEY AUTOINCREMENT' .. tail
            else
                definitions[index] = definition
            end
        end

        return _tableconcat(definitions, ', ')
    end

    -- Check if a table exists
    function DDIDB:TableExists(name, callback)
        local tableName = _resolveTableName(self, name)
        if (not tableName) then
            _safeCallback(callback, false)
            return false
        end
        
        if self:IsMySQL() then
            local schema, baseName = _splitQualifiedTableName(tableName)
            local query = schema and ('SHOW TABLES FROM ' .. schema .. ' LIKE ?') or 'SHOW TABLES LIKE ?'
            self:Query(query, { baseName }, function(data)
                local exists = data.results and #data.results > 0
                _safeCallback(callback, exists)
            end, function()
                _safeCallback(callback, false)
            end)
        else
            local schema, baseName = _splitQualifiedTableName(tableName)
            local catalog = schema and (schema .. '.sqlite_master') or 'sqlite_master'
            self:Query('SELECT name FROM ' .. catalog .. ' WHERE type = ? AND name = ?', { 'table', baseName }, function(data)
                local exists = data.results and #data.results > 0
                _safeCallback(callback, exists)
            end, function()
                _safeCallback(callback, false)
            end)
        end
    end

    -- Create a table if it doesn't exist
    function DDIDB:CreateTable(name, schema, callback)
        local tableName = _resolveTableName(self, name)
        if (not tableName) then
            _safeCallback(callback, false)
            return false
        end

        if (_type(schema) ~= 'string' or schema == '') then
            _handleError('Schema must be a non-empty string', nil, nil, 'INVALID_SCHEMA')
            _safeCallback(callback, false)
            return false
        end
        
        local finalSchema = schema
        if (not self:IsMySQL()) then
            local converted, conversionError = _convertSchemaForSQLite(schema)
            if (not converted) then
                _handleError(conversionError, nil, nil, 'INVALID_SCHEMA')
                _safeCallback(callback, false)
                return false
            end
            finalSchema = converted
        end
        
        local query = 'CREATE TABLE IF NOT EXISTS ' .. tableName .. ' (' .. finalSchema .. ')'
        self:Query(query, nil, function(data)
            _safeCallback(callback, data.status)
        end, function()
            _safeCallback(callback, false)
        end)
    end

    -- Add a column to a table if it doesn't exist
    function DDIDB:AddColumn(tableName, columnName, columnDef, callback)
        local fullTableName = _resolveTableName(self, tableName)
        if (not fullTableName or _type(columnName) ~= 'string' or columnName == '' or _type(columnDef) ~= 'string' or columnDef == '' or not _validateIdentifierOption(columnName, false, 'column')) then
            _safeCallback(callback, false)
            return false
        end
        
        -- First check if the column exists
        local checkColumnQuery = ''
        local checkColumnParams = nil
        if self:IsMySQL() then
            checkColumnQuery = 'SHOW COLUMNS FROM ' .. fullTableName .. ' LIKE ?'
            checkColumnParams = { columnName }
        else
            local schema, baseName = _splitQualifiedTableName(fullTableName)
            checkColumnQuery = schema and ('PRAGMA ' .. schema .. '.table_info(' .. baseName .. ')') or ('PRAGMA table_info(' .. fullTableName .. ')')
        end
        
        self:Query(checkColumnQuery, checkColumnParams, function(data)
            local columnExists = false
            
            if self:IsMySQL() then
                columnExists = data.results and #data.results > 0
            else
                if data.results then
                    for _, column in _ipairs(data.results) do
                        if (column.name == columnName) then
                            columnExists = true
                            break
                        end
                    end
                end
            end
            
            if (not columnExists) then
                local finalColumnDef = columnDef
                if (not self:IsMySQL()) then
                    finalColumnDef = _transformColumnDefinition(columnDef, false)
                    if _stringfind(finalColumnDef, '__DDIDB_AUTO_INCREMENT__', 1, true) then
                        _handleError('AUTO_INCREMENT is not supported when adding a SQLite column', nil, nil, 'INVALID_SCHEMA')
                        _safeCallback(callback, false)
                        return
                    end
                end
                
                local query = 'ALTER TABLE ' .. fullTableName .. ' ADD COLUMN ' .. columnName .. ' ' .. finalColumnDef
                self:Query(query, nil, function(alterData)
                    _safeCallback(callback, alterData.status)
                end, function()
                    _safeCallback(callback, false)
                end)
            else
                _safeCallback(callback, true)
            end
        end, function()
            _safeCallback(callback, false)
        end)
    end

    -- Insert data into a table
    function DDIDB:Insert(tableName, data, callback, errorCallback)
        if (_type(data) ~= 'table' or _tableIsEmpty(data)) then
            return _handleError('Invalid data for insert', nil, errorCallback, 'INVALID_DATA')
        end
        
        local fullTableName = _resolveTableName(self, tableName, errorCallback)
        if (not fullTableName) then
            return false
        end

        local columns = { }
        local placeholders = { }
        local values = { }
        
        for col, val in _pairs(data) do
            if (_type(col) ~= 'string' or col == '' or not _validateIdentifierOption(col, false, 'column', errorCallback)) then
                return false
            end
            _tableinsert(columns, col)
            _tableinsert(placeholders, '?')
            _tableinsert(values, val)
        end
        
        local query = 'INSERT INTO ' .. fullTableName ..  ' (' .. _tableconcat(columns, ', ') .. ') ' ..  'VALUES (' .. _tableconcat(placeholders, ', ') .. ')'
        return self:Query(query, values, callback, errorCallback)
    end

    -- Update data in a table
    function DDIDB:Update(tableName, data, whereClause, whereParams, callback, errorCallback)
        if (_type(data) ~= 'table' or _tableIsEmpty(data)) then
            return _handleError('Invalid data for update', nil, errorCallback, 'INVALID_DATA')
        end
        
        local fullTableName = _resolveTableName(self, tableName, errorCallback)
        if (not fullTableName or not _checkWriteWhere(whereClause, 'Update', errorCallback) or not _validateWhereClause(whereClause, errorCallback)) then
            return false
        end

        local setParts = { }
        local values = { }
        
        for col, val in _pairs(data) do
            if (_type(col) ~= 'string' or col == '' or not _validateIdentifierOption(col, false, 'column', errorCallback)) then
                return false
            end
            _tableinsert(setParts, col .. ' = ?')
            _tableinsert(values, val)
        end
        
        local query = 'UPDATE ' .. fullTableName ..  ' SET ' .. _tableconcat(setParts, ', ')
        
        if (whereClause and whereClause ~= '') then
            query = query .. ' WHERE ' .. whereClause
            if whereParams then
                for _, val in _ipairs(whereParams) do
                    _tableinsert(values, val)
                end
            end
        end
        
        return self:Query(query, values, callback, errorCallback)
    end

    -- Delete data from a table
    function DDIDB:Delete(tableName, whereClause, whereParams, callback, errorCallback)
        local fullTableName = _resolveTableName(self, tableName, errorCallback)
        if (not fullTableName or not _checkWriteWhere(whereClause, 'Delete', errorCallback) or not _validateWhereClause(whereClause, errorCallback)) then
            return false
        end

        local query = 'DELETE FROM ' .. fullTableName
        if (whereClause and whereClause ~= '') then
            query = query .. ' WHERE ' .. whereClause
        end
        
        return self:Query(query, whereParams, callback, errorCallback)
    end

    -- Select data from a table
    function DDIDB:Select(tableName, columns, whereClause, whereParams, orderBy, limit, callback, errorCallback)
        local fullTableName = _resolveTableName(self, tableName, errorCallback)
        if (not fullTableName or not _validateColumnList(columns, errorCallback) or not _validateOrderBy(orderBy, errorCallback) or not _validateWhereClause(whereClause, errorCallback)) then
            return false
        end

        local columnStr = '*'
        if (columns and _type(columns) == 'table' and #columns > 0) then
            if config.StrictIdentifiers then
                for _, column in _ipairs(columns) do
                    if (not _validateIdentifierOption(column, true, 'column', errorCallback)) then
                        return false
                    end
                end
            end
            columnStr = _tableconcat(columns, ', ')
        end
        
        local query = 'SELECT ' .. columnStr .. ' FROM ' .. fullTableName
    
        if (whereClause and whereClause ~= '') then
            query = query .. ' WHERE ' .. whereClause
        end
        
        if (orderBy and orderBy ~= '') then
            query = query .. ' ORDER BY ' .. orderBy
        end
        
        if (limit and _tonumber(limit)) then
            query = query .. ' LIMIT ' .. _tonumber(limit)
        end
        
        return self:Query(query, whereParams, callback, errorCallback)
    end

    -- Count rows in a table
    function DDIDB:Count(tableName, whereClause, whereParams, callback, errorCallback)
        local fullTableName = _resolveTableName(self, tableName, errorCallback)
        if (not fullTableName or not _validateWhereClause(whereClause, errorCallback)) then
            return false
        end

        local query = 'SELECT COUNT(*) as count FROM ' .. fullTableName
        if (whereClause and whereClause ~= '') then
            query = query .. ' WHERE ' .. whereClause
        end
        
        return self:Query(query, whereParams, function(data)
            if (data.status and data.results and data.results[1]) then
                local countResult = {
                    status = true,
                    count = _tonumber(data.results[1].count) or 0
                }

                if callback then
                    callback(countResult)
                end
            else
                if callback then
                    callback({
                        status = false,
                        count = 0
                    })
                end
            end
        end, errorCallback)
    end

    -- Find a record by ID
    function DDIDB:FindByID(tableName, id, idColumn, callback, errorCallback)
        idColumn = idColumn or 'id'
        if (_type(idColumn) ~= 'string' or idColumn == '' or not _validateIdentifierOption(idColumn, false, 'column', errorCallback)) then
            return false
        end
        
        return self:Select(tableName, nil, idColumn .. ' = ?', { id }, nil, 1, function(data)
            if (data.status and data.results and data.results[1]) then
                if callback then
                    callback(data.results[1])
                end
            else
                if callback then
                    callback(nil)
                end
            end
        end, errorCallback)
    end

    -- Begin a transaction
    function DDIDB:BeginTransaction()
        if inTransaction then
            _log('Transaction already in progress')
            return false
        end

        if (not self:IsConnected()) then
            _handleError('Cannot begin a transaction while the database is unavailable', nil, nil, 'NOT_CONNECTED')
            return false
        end

        inTransaction = true
        transactionQueue = { }
        transactionState = 'BEGINNING'
        transactionCommitRequested = false
        transactionFinalizer = nil
        activeTransactionExecution = nil

        local started = executeStatement('BEGIN', function()
            if (not inTransaction) then
                return
            end

            if (transactionState == 'ROLLBACK_REQUESTED') then
                transactionState = 'ACTIVE'
                self:RollbackTransaction()
                return
            end

            transactionState = 'ACTIVE'
            _log('Transaction begun')
            local timeout = _tonumber(config.TransactionTimeout) or 60
            if (timeout > 0) then
                _timerCreate(TRANSACTION_TIMER, timeout, 1, function()
                    if (inTransaction and transactionState == 'ACTIVE') then
                        local queued = transactionQueue
                        transactionQueue = { }
                        for _, queryData in _ipairs(queued) do
                            _handleError('Transaction timed out before query execution', queryData.query, queryData.errorCallback, 'TRANSACTION_TIMEOUT')
                        end
                        transactionState = 'ROLLING_BACK'
                        executeStatement('ROLLBACK', function()
                            finishTransaction(false, nil, 'Transaction timed out', 'TRANSACTION_TIMEOUT')
                        end, function()
                            finishTransaction(false, nil, 'Transaction timed out', 'TRANSACTION_TIMEOUT')
                        end)
                    end
                end)
            end

            if transactionCommitRequested then
                self:CommitTransaction(transactionFinalizer)
            end
        end, function(err, errorCode)
            if inTransaction then
                _ErrorNoHalt(LOG_PREFIX .. 'Transaction could not begin\n')
                finishTransaction(false, nil, err, errorCode or 'TRANSACTION_BEGIN_FAILED')
            end
        end)

        if (not started and inTransaction and transactionState == 'BEGINNING') then
            finishTransaction(false, nil, 'Could not start transaction', 'TRANSACTION_BEGIN_FAILED')
        end
        return started
    end

    local function _notifyQueuedTransactionErrors(queue, firstIndex, message, errorCode)
        if (not queue) then
            return
        end

        for index = firstIndex or 1, #queue do
            local queryData = queue[index]
            if (queryData and queryData.errorCallback) then
                _handleError(message, queryData.query, queryData.errorCallback, errorCode)
            end
        end
    end

    finishTransaction = function(success, results, errorMessage, errorCode, pendingAlreadyNotified)
        if (not inTransaction) then
            return false
        end

        _clearTimer(TRANSACTION_TIMER)
        local waitingQueue = transactionQueue
        local executingQueue = activeTransactionExecution
        transactionQueue = { }
        activeTransactionExecution = nil
        inTransaction = false
        transactionState = 'IDLE'
        transactionCommitRequested = false

        if (not success and not pendingAlreadyNotified) then
            local message = errorMessage or 'Transaction was rolled back'
            _notifyQueuedTransactionErrors(waitingQueue, 1, message, errorCode or 'TRANSACTION_ROLLED_BACK')
            if executingQueue then
                _notifyQueuedTransactionErrors(executingQueue, 1, message, errorCode or 'TRANSACTION_ROLLED_BACK')
            end
        end

        local finalizer = transactionFinalizer
        transactionFinalizer = nil
        if finalizer then
            _safeCallback(finalizer, success, results)
        end

        _drainDeferredQueries()
        return true
    end

    local function _rollbackAfterTransactionFailure(message, errorCode, results, executingQueue, nextIndex)
        if (not inTransaction) then
            return false
        end

        transactionState = 'ROLLING_BACK'
        _clearTimer(TRANSACTION_TIMER)
        _notifyQueuedTransactionErrors(transactionQueue, 1, message, errorCode)
        transactionQueue = { }
        _notifyQueuedTransactionErrors(executingQueue, nextIndex or 1, message, errorCode)

        if (not DDIDB:IsConnected()) then
            finishTransaction(false, results, message, errorCode, true)
            return false
        end

        local rollbackStarted = executeStatement('ROLLBACK', function()
            _log('Transaction rolled back after an error')
            finishTransaction(false, results, message, errorCode, true)
        end, function()
            finishTransaction(false, results, message, errorCode, true)
        end)

        if (not rollbackStarted and inTransaction) then
            finishTransaction(false, results, message, errorCode, true)
        end
        return rollbackStarted
    end

    local function _executeTransactionQueue(callback)
        if (not inTransaction or transactionState ~= 'ACTIVE') then
            return false
        end

        _clearTimer(TRANSACTION_TIMER)
        transactionState = 'COMMITTING'
        local queue = transactionQueue
        transactionQueue = { }
        activeTransactionExecution = queue
        local results = { }
        local index = 1

        local function commit()
            if (not inTransaction or transactionState ~= 'COMMITTING') then
                return
            end

            local commitStarted = executeStatement('COMMIT', function()
                _log('Transaction committed with ' .. #queue .. ' queued queries')
                finishTransaction(true, #queue > 0 and results or nil)
            end, function(err, errorCode)
                _ErrorNoHalt(LOG_PREFIX .. 'Transaction commit failed; attempting rollback\n')
                _rollbackAfterTransactionFailure(err or 'Transaction commit failed', errorCode or 'TRANSACTION_COMMIT_FAILED', results, queue, #queue + 1)
            end)

            if (not commitStarted and inTransaction) then
                _rollbackAfterTransactionFailure('Transaction commit failed', 'TRANSACTION_COMMIT_FAILED', results, queue, #queue + 1)
            end
        end

        local function _runNext()
            if (not inTransaction or transactionState ~= 'COMMITTING') then
                return
            end

            if (index > #queue) then
                commit()
                return
            end

            local queryIndex = index
            local queryData = queue[queryIndex]
            index = index + 1
            local started = executeStatement(queryData.query, function(data)
                results[queryIndex] = data
                _safeCallback(queryData.callback, data)
                _runNext()
            end, function(err, errorCode)
                if (queryData.errorCallback) then
                    _safeCallback(queryData.errorCallback, err, errorCode)
                else
                    _ErrorNoHalt(LOG_PREFIX .. 'Transaction query failed; rolling back\n')
                end
                _rollbackAfterTransactionFailure(err or 'Transaction query failed', errorCode or 'TRANSACTION_QUERY_FAILED', results, queue, index)
            end)

            if (not started and inTransaction and transactionState == 'COMMITTING') then
                _rollbackAfterTransactionFailure('Transaction query could not be started', 'TRANSACTION_QUERY_FAILED', results, queue, index)
            end
        end

        if (#queue == 0) then
            commit()
        else
            _runNext()
        end
        return true
    end

    -- Commit a transaction
    function DDIDB:CommitTransaction(callback)
        if (not inTransaction) then
            _log('No transaction in progress')
            _safeCallback(callback, false)
            return false
        end

        if callback then
            transactionFinalizer = callback
        end

        if (transactionState == 'BEGINNING') then
            transactionCommitRequested = true
            return true
        elseif (transactionState == 'ROLLBACK_REQUESTED') then
            return false
        elseif (transactionState ~= 'ACTIVE') then
            return false
        end

        return _executeTransactionQueue(callback)
    end

    -- Rollback a transaction
    function DDIDB:RollbackTransaction(callback)
        if (not inTransaction) then
            _log('No transaction in progress')
            return false
        end

        if (transactionState == 'COMMITTING' or transactionState == 'ROLLING_BACK') then
            _log('Cannot start a second transaction finalization')
            return false
        end

        if callback then
            transactionFinalizer = callback
        end

        if (transactionState == 'BEGINNING') then
            transactionState = 'ROLLBACK_REQUESTED'
            return true
        end

        transactionState = 'ROLLING_BACK'
        _clearTimer(TRANSACTION_TIMER)
        _notifyQueuedTransactionErrors(transactionQueue, 1, 'Transaction rolled back before query execution', 'TRANSACTION_ROLLED_BACK')
        transactionQueue = { }

        local started = executeStatement('ROLLBACK', function()
            _log('Transaction rolled back')
            finishTransaction(false, nil, 'Transaction rolled back', 'TRANSACTION_ROLLED_BACK')
        end, function()
            _ErrorNoHalt(LOG_PREFIX .. 'Transaction rollback failed\n')
            finishTransaction(false, nil, 'Transaction rollback failed', 'TRANSACTION_ROLLBACK_FAILED')
        end)

        if (not started and inTransaction) then
            finishTransaction(false, nil, 'Transaction rollback failed', 'TRANSACTION_ROLLBACK_FAILED')
        end
        return started
    end

    -- Queue a query in a transaction
    function DDIDB:QueueQuery(query, params, callback, errorCallback)
        if (not inTransaction) then
            _log('No transaction in progress, executing query directly')
            return self:Query(query, params, callback, errorCallback)
        end

        if (transactionState == 'COMMITTING' or transactionState == 'ROLLING_BACK' or transactionState == 'ROLLBACK_REQUESTED') then
            return _handleError('Cannot add a query after transaction finalization has started', query, errorCallback, 'TRANSACTION_CLOSED')
        end

        local processedQuery, processError = _processSQLWithParams(self, query, params)
        if (not processedQuery) then
            return _handleError(processError, query, errorCallback, 'INVALID_PARAMETERS')
        end

        local kind = _queryKind(processedQuery)
        if (kind == 'begin' or kind == 'commit' or kind == 'rollback') then
            return _handleError('Transaction control statements must use the transaction API', processedQuery, errorCallback, 'TRANSACTION_CONTROL')
        end

        local maxQueued = _tonumber(config.MaxTransactionQueries) or 1000
        if (#transactionQueue >= maxQueued) then
            return _handleError('Transaction query queue is full', processedQuery, errorCallback, 'QUEUE_FULL')
        end

        _tableinsert(transactionQueue, {
            query = processedQuery,
            callback = callback,
            errorCallback = errorCallback
        })
        
        _log('Query added to transaction queue')
        return true
    end

    -- Direct SQL query without processing (for advanced use)
    function DDIDB:RawQuery(query, callback, errorCallback)
        -- Advanced API: callers own SQL structure and must bind all untrusted data
        -- through Query/QueueQuery rather than concatenating it into this string.
        return self:Query(query, nil, callback, errorCallback)
    end

    function DDIDB:Shutdown()
        connectionGeneration = connectionGeneration + 1
        _clearTimer(RECONNECT_TIMER)
        _clearTimer(CONNECT_TIMER)
        _clearTimer(HEALTH_TIMER)
        _clearTimer(TRANSACTION_TIMER)
        _failPendingQueries('Database connection was disconnected', 'DISCONNECTED')
        _failDeferredQueries('Database connection was disconnected', 'DISCONNECTED')

        if (inTransaction and finishTransaction) then
            finishTransaction(false, nil, 'Database connection was disconnected', 'DISCONNECTED')
        end

        if db_connection then
            local closeFunction = db_connection.disconnect or db_connection.close or db_connection.Disconnect
            if (_type(closeFunction) == 'function') then
                _pcall(closeFunction, db_connection)
            end
        end

        db_connection = nil
        initialized = false
        connectionState = STATE_DISCONNECTED
        inTransaction = false
        transactionQueue = { }
        deferredQueryQueue = { }
        return true
    end

    return DDIDB
end

-- Connection manager. Each connection owns its queues, transaction state,
-- driver handle, reconnect lifecycle and diagnostics through _createConnection().
local _connections = { }
local _connectionOrder = { }
local _defaultConnection = nil

local function _getDefaultConnection()
    if (not _defaultConnection) then
        _defaultConnection = _createConnection('default')
        _connections.default = _defaultConnection
        _connectionOrder[#_connectionOrder + 1] = 'default'
    end
    return _defaultConnection
end

-- Creates an isolated named connection. Existing names are never replaced
-- implicitly; disconnect the old connection explicitly before reusing a name.
function DDIDB:Connect(name, cfg)
    if (_type(name) ~= 'string' or name == '') then
        _ErrorNoHalt('[DDIDB][manager] Connect requires a non-empty connection name\n')
        return nil, false
    end

    if (name == 'default') then
        _ErrorNoHalt('[DDIDB][default] The "default" connection is reserved for DDIDB:Initialize()\n')
        return nil, false
    end

    if _connections[name] then
        _ErrorNoHalt('[DDIDB][' .. name .. '] Connection already exists; refusing to replace it\n')
        return _connections[name], false
    end

    local connection = _createConnection(name)
    _connections[name] = connection
    _connectionOrder[#_connectionOrder + 1] = name
    local ok = connection:Initialize(cfg or { })
    return connection, ok
end

-- Returns the default connection when name is omitted.
function DDIDB:GetConnection(name)
    if (name == nil or name == 'default') then
        return _getDefaultConnection()
    end
    return _connections[name]
end

-- Returns diagnostics snapshots keyed by connection name.
function DDIDB:GetConnections()
    local result = { }
    for _, name in _ipairs(_connectionOrder) do
        local connection = _connections[name]
        if connection then
            result[name] = connection:GetDiagnostics()
        end
    end
    return result
end

-- Disconnects and removes a named connection without affecting other ones.
function DDIDB:Disconnect(name)
    if (_type(name) ~= 'string' or name == '') then
        return false
    end

    if (name == 'default') then
        _ErrorNoHalt('[DDIDB][default] The default connection cannot be removed; use DDIDB:Initialize() to reconfigure it\n')
        return false
    end

    local connection = _connections[name]
    if (not connection) then
        return false
    end

    connection:Shutdown()
    _connections[name] = nil
    for index, currentName in _ipairs(_connectionOrder) do
        if (currentName == name) then
            _tableremove(_connectionOrder, index)
            break
        end
    end
    return true
end


function DDIDB:Initialize(cfg)
    return _getDefaultConnection():Initialize(cfg)
end

function DDIDB:IsConnected()
    return _getDefaultConnection():IsConnected()
end

function DDIDB:GetState()
    return _getDefaultConnection():GetState()
end

function DDIDB:GetDriver()
    return _getDefaultConnection():GetDriver()
end

function DDIDB:GetDiagnostics()
    return _getDefaultConnection():GetDiagnostics()
end

function DDIDB:WaitForConnection(callback, timeout)
    return _getDefaultConnection():WaitForConnection(callback, timeout)
end

function DDIDB:IsMySQL()
    return _getDefaultConnection():IsMySQL()
end

function DDIDB:TableName(name)
    return _getDefaultConnection():TableName(name)
end

function DDIDB:Escape(str)
    return _getDefaultConnection():Escape(str)
end

function DDIDB:Query(sqlQuery, params, callback, errorCallback)
    return _getDefaultConnection():Query(sqlQuery, params, callback, errorCallback)
end

function DDIDB:TableExists(name, callback)
    return _getDefaultConnection():TableExists(name, callback)
end

function DDIDB:CreateTable(name, schema, callback)
    return _getDefaultConnection():CreateTable(name, schema, callback)
end

function DDIDB:AddColumn(tableName, columnName, columnDef, callback)
    return _getDefaultConnection():AddColumn(tableName, columnName, columnDef, callback)
end

function DDIDB:Insert(tableName, data, callback, errorCallback)
    return _getDefaultConnection():Insert(tableName, data, callback, errorCallback)
end

function DDIDB:Update(tableName, data, whereClause, whereParams, callback, errorCallback)
    return _getDefaultConnection():Update(tableName, data, whereClause, whereParams, callback, errorCallback)
end

function DDIDB:Delete(tableName, whereClause, whereParams, callback, errorCallback)
    return _getDefaultConnection():Delete(tableName, whereClause, whereParams, callback, errorCallback)
end

function DDIDB:Select(tableName, columns, whereClause, whereParams, orderBy, limit, callback, errorCallback)
    return _getDefaultConnection():Select(tableName, columns, whereClause, whereParams, orderBy, limit, callback, errorCallback)
end

function DDIDB:Count(tableName, whereClause, whereParams, callback, errorCallback)
    return _getDefaultConnection():Count(tableName, whereClause, whereParams, callback, errorCallback)
end

function DDIDB:FindByID(tableName, id, idColumn, callback, errorCallback)
    return _getDefaultConnection():FindByID(tableName, id, idColumn, callback, errorCallback)
end

function DDIDB:BeginTransaction()
    return _getDefaultConnection():BeginTransaction()
end

function DDIDB:CommitTransaction(callback)
    return _getDefaultConnection():CommitTransaction(callback)
end

function DDIDB:RollbackTransaction(callback)
    return _getDefaultConnection():RollbackTransaction(callback)
end

function DDIDB:QueueQuery(query, params, callback, errorCallback)
    return _getDefaultConnection():QueueQuery(query, params, callback, errorCallback)
end

function DDIDB:RawQuery(query, callback, errorCallback)
    return _getDefaultConnection():RawQuery(query, callback, errorCallback)
end

-- Keep the default facade available immediately, as in the original API.
_getDefaultConnection()

return DDIDB
