-- Path of Building
--
-- Class: Currency Exchange
-- Downloads and holds Currency Exchange rates per realm.
--

local dkjson = require "dkjson"
local currencyRates = require("Classes.CurrencyRates")

local STATIC_URL = "https://www.pathofexile.com/api/trade2/data/static"
local SNAPSHOT_URL = "https://web.poecdn.com/api/currency-exchange"
local HOUR_SECONDS = 60 * 60
-- The exchange publishes hourly snapshots, so refetching sooner returns the same data.
local REFRESH_SECONDS = 61 * 60
-- Bump when the rate computation changes, so rates cached by older versions are discarded.
local CACHE_VERSION = 2

---@class CurrencyExchange
local CurrencyExchangeClass = newClass("CurrencyExchange")

---@param cachePath string? file the rates are kept in across restarts; nil keeps them in memory only
function CurrencyExchangeClass:CurrencyExchange(cachePath)
	self.cachePath = cachePath
	-- realms[realm] = { timestamp = <os.time of download>, leagues = { [league] = { [currency] = divines } } }
	self.realms = {}
	return self
end

local function readJsonFile(path)
	local file = io.open(path, "r")
	if not file then
		return nil
	end
	local data = dkjson.decode(file:read("*a"))
	file:close()
	return type(data) == "table" and data or nil
end

-- Replaces the file in one step, so a crash mid-write cannot leave a truncated cache behind.
local function writeFileAtomically(path, text)
	local tmpPath = path .. ".tmp"
	local file = io.open(tmpPath, "w")
	if not file then
		return false
	end
	file:write(text)
	file:close()
	os.remove(path)
	return os.rename(tmpPath, path)
end

-- Rates from the cache file are used right away; stale ones stay usable until a download succeeds.
function CurrencyExchangeClass:LoadCache(realm)
	if self.realms[realm] or not self.cachePath then
		return
	end
	local cached = readJsonFile(self.cachePath)
	local record = cached and cached[realm]
	-- anything else (another format, a hand-edited file) is ignored, so it can never pass for fresh rates
	if type(record) ~= "table" or record.version ~= CACHE_VERSION or type(record.timestamp) ~= "number"
		or type(record.leagues) ~= "table" then
		return
	end
	self:SetRealmRates(realm, record.leagues, record.timestamp)
end

function CurrencyExchangeClass:SaveCache(realm)
	if not self.cachePath then
		return
	end
	local cached = readJsonFile(self.cachePath) or {}
	local realmRates = self.realms[realm]
	cached[realm] = { version = CACHE_VERSION, timestamp = realmRates.timestamp, leagues = realmRates.leagues }
	if not writeFileAtomically(self.cachePath, dkjson.encode(cached)) then
		ConPrintf("Currency exchange: could not write %s", self.cachePath)
	end
end

---@param leagues table<string, table<string, number>> rates[league][currency] = divines per unit
---@param timestamp integer os.time() the rates were downloaded at
function CurrencyExchangeClass:SetRealmRates(realm, leagues, timestamp)
	self.realms[realm] = { leagues = leagues, timestamp = timestamp }
end

---@return table<string, number>? rates currency -> divines per unit
---@return string? reason why there are no rates
function CurrencyExchangeClass:GetLeagueRates(realm, league)
	local realmRates = self.realms[realm]
	if not realmRates then
		return nil, "not downloaded yet"
	end
	local rates = realmRates.leagues[league]
	if not rates then
		return nil, "no rates for league '" .. tostring(league) .. "'"
	end
	return rates
end

---@return integer? seconds since the realm's rates were downloaded, nil when there are none
function CurrencyExchangeClass:GetAgeSeconds(realm, now)
	local realmRates = self.realms[realm]
	return realmRates and (now or os.time()) - realmRates.timestamp
end

function CurrencyExchangeClass:IsFresh(realm, now)
	local age = self:GetAgeSeconds(realm, now)
	return age ~= nil and age < REFRESH_SECONDS
end

-- URL of the last complete hourly snapshot
local function snapshotUrl(realm, now)
	local url = SNAPSHOT_URL
	if realm ~= "pc" then
		url = url .. "/" .. realm
	end
	return url .. "/" .. ((math.floor(now / HOUR_SECONDS) - 1) * HOUR_SECONDS)
end

---Downloads the realm's rates unless the ones held are still current.
---@param onDone fun(errMsg: string?) called once, when finished
function CurrencyExchangeClass:Refresh(realm, onDone)
	local now = os.time()
	self:LoadCache(realm)
	if self:IsFresh(realm, now) then
		return onDone()
	end
	-- short names for each item id
	launch:DownloadPage(STATIC_URL, function(response, errMsg)
		if errMsg then
			return onDone("Error: " .. tostring(errMsg))
		end
		local static = dkjson.decode(response.body)
		if not static then
			return onDone("Could not decode static trade data")
		end
		launch:DownloadPage(snapshotUrl(realm, now), function(response, errMsg)
			if errMsg then
				return onDone("Error: " .. tostring(errMsg))
			end
			local json = dkjson.decode(response.body)
			if not json then
				return onDone("Malformed CX API response")
			end
			if json.error then
				return onDone("CX error: " .. json.error.message)
			end
			local success, leagues = pcall(function()
				local shortById = currencyRates.ShortNamesById(static, require("Data.CurrencyNames"))
				return currencyRates.ComputeRates(json.markets, shortById)
			end)
			if not success then
				ConPrintf("CX error: %s", leagues)
				return onDone("Failed to process CX response")
			end
			self:SetRealmRates(realm, leagues, now)
			self:SaveCache(realm)
			onDone()
		end)
	end)
end
