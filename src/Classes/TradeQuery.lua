-- Path of Building
--
-- Module: Trade Query
-- Provides PoB Trader pane for interacting with PoE Trade
--


local dkjson = require "dkjson"
local itemSlotHelper = LoadModule("Modules/ItemSlotHelper")
local tradeHelpers = require("Classes.TradeHelpers")
local currencyRates = require("Classes.CurrencyRates")

local get_time = os.time
local t_insert = table.insert
local t_remove = table.remove
local t_sort = table.sort
local m_max = math.max
local m_min = math.min
local m_ceil = math.ceil
local s_format = string.format

local baseSlots = { "Weapon 1", "Weapon 2", "Weapon 1 Swap", "Weapon 2 Swap", "Weapon 1 Set 3", "Weapon 2 Set 3", "Helmet", "Body Armour", "Gloves", "Boots", "Amulet", "Ring 1", "Ring 2", "Ring 3", "Belt", "Charm 1", "Charm 2", "Charm 3", "Charm 4", "Charm 5", "Charm 6", "Flask 1", "Flask 2" }

---@class TradeQuery
local TradeQueryClass = newClass("TradeQuery")

function TradeQueryClass:FormatOAuthLoginStatus(secondsLeft)
	return "URL copied - Login (" .. secondsLeft .. ")"
end

---@param itemsTab ItemsTab
function TradeQueryClass:TradeQuery(itemsTab)
	self.itemsTab = itemsTab
	self.itemsTab.leagueDropList = { }
	self.totalPrice = { }
	self.controls = { }
	-- table of price results index by slot and number of fetched results
	self.resultTbl = { }
	self.sortedResultTbl = { }
	self.itemIndexTbl = { }
	-- tooltip acceleration tables
	self.onlyWeightedBaseOutput = { }
	self.lastComparedWeightList = { }

	-- default set of trade item sort selection
	self.slotTables = { }
	self.pbItemSortSelectionIndex = 1
	-- values of each currency in div, for each realm and league
	self.currencyExchange = new("CurrencyExchange"):CurrencyExchange(main.userPath and main.userPath .. "CurrencyExchangeCache.json")
	-- rows whose price sort fell back to Stat Value because currency rates were missing
	self.cxFallbackRows = {}
	self.pbRealm = ""
	self.pbRealmIndex = 1
	self.pbLeagueIndex = 1
	-- table holding all realm/league pairs. (allLeagues[realm] = [league.id,...])
	self.allLeagues = {}
	-- realm id-text table to pair realm name with API parameter
	self.realmIds = {
		["PoE 2"]   = "poe2",
	}
	--- @type integer?
	self.backoffFinish = nil
	-- last query for each row
	self.lastQueries = {}

	self.tradeQueryRequests = new("TradeQueryRequests"):TradeQueryRequests()
	if not main.api then
		main.api = new("PoEAPI"):PoEAPI(main.lastToken, main.lastRefreshToken, main.tokenExpiry)
	end

	-- set
	self.hostName = "https://www.pathofexile.com/"
	return self
end



-- Method to pull down and interpret available leagues from PoE
function TradeQueryClass:PullLeagueList()
	launch:DownloadPage(
		self.hostName .. "api/leagues?type=main&compact=1",
		function(response, errMsg)
			if errMsg then
				self:SetNotice(self.controls.pbNotice, "Error: " .. tostring(errMsg))
				return "POE ERROR", "Error: "..errMsg
			else
				local json_data = dkjson.decode(response.body)
				if not json_data then
					self:SetNotice(self.controls.pbNotice, "Failed to Get PoE League List response")
					return
				end
				table.sort(json_data, function(a, b)
					if a.endAt == nil then return false end
					if b.endAt == nil then return true end
					return a.id < b.id
				end)
				self.itemsTab.leagueDropList = {}
				for _, league_data in pairs(json_data) do
					if not league_data.id:find("SSF") then
						t_insert(self.itemsTab.leagueDropList,league_data.id)
					end
				end
				self.controls.league:SetList(self.itemsTab.leagueDropList)
				self.controls.league.selIndex = 1
				self.pbLeague = self.itemsTab.leagueDropList[self.controls.league.selIndex]
			end
		end)
end

--- @param currencyId string
--- @param amount integer
--- @return number?
function TradeQueryClass:ConvertCurrencyToDivs(currencyId, amount)
	local rates = self.currencyExchange:GetLeagueRates(self.pbRealm, self.pbLeague)
	local rate = rates and rates[currencyId]
	return rate and amount * rate
end

---The trade site converts an "Exalted Orb Equivalent" max price with GGG's own rates, which lag the market
---(badly at league start). This splits the budget into exact maxima per currency, using Currency Exchange rates.
---@param maxExalted number
---@return { currency: string, max: number }[]? plan, string? reason when there is none
function TradeQueryClass:GetExactPricePlan(maxExalted)
	local rates, reason = self.currencyExchange:GetLeagueRates(self.pbRealm, self.pbLeague)
	if not rates then
		return nil, reason
	end
	return currencyRates.SplitBudget(rates, maxExalted)
end

local function encodeSearch(query)
	-- the query that can be included in the url only contains the filters, which means we
	-- need to modify the query slightly for the POST endpoint
	return dkjson.encode({ query = query, sort = { ["statgroup.0"] = "desc" } })
end

---Turns a generated query into the trade searches to run: one per currency when the max price is in
---"Exalted Orb Equivalent", otherwise the query as is.
---@return { query: string, label: string?, maxRecursion: integer? }[] searches, string? note why there is no split
function TradeQueryClass:BuildPriceSearches(query)
	local tradeFilters = query.filters and query.filters.trade_filters and query.filters.trade_filters.filters
	local price = tradeFilters and tradeFilters.price
	if not (price and price.option == nil and price.max) then
		return { { query = encodeSearch(query) } }
	end
	local plan, reason = self:GetExactPricePlan(price.max)
	if not plan then
		return { { query = encodeSearch(query) } },
			"^xFF9922Used trade site's Exalted Equivalent (" .. reason .. ")."
	end
	local searches = {}
	for i, entry in ipairs(plan) do
		local exactQuery = copyTable(query)
		exactQuery.filters.trade_filters.filters.price = { option = entry.currency, max = entry.max }
		t_insert(searches, {
			label = currencyRates.FormatBudget(entry),
			query = encodeSearch(exactQuery),
			-- few listings use the other currencies, re-searching them with lowered weights finds little
			maxRecursion = i > 1 and 2 or nil,
		})
	end
	return searches
end

---@return string? e.g. "Searched: 5 exalted (120), 1 divine (error)", nil for a single unlabelled search
local function formatSearchSummary(searches, found)
	local parts = {}
	for i, search in ipairs(searches) do
		if search.label then
			t_insert(parts, s_format("%s (%s)", search.label, found[i] == false and "error" or tostring(found[i] or 0)))
		end
	end
	return parts[1] and "^7Searched: " .. table.concat(parts, ", ") or nil
end

-- Method to pull down the Currency Exchange rates for the selected realm
function TradeQueryClass:PullCXData()
	if self.pbRealm == "" then
		return
	end
	local realm = self.pbRealm
	self.currencyExchange:Refresh(realm, function(errMsg)
		-- cached rates may be usable even when the download failed
		self:ResortCXFallbackRows()
		if not errMsg then
			return
		end
		local ageSeconds = self.currencyExchange:GetAgeSeconds(realm)
		if ageSeconds then
			errMsg = s_format("%s (using cached rates from %.1fh ago)", errMsg, ageSeconds / 3600)
		end
		self:SetNotice(self.controls.pbNotice, errMsg)
	end)
end

-- A search can finish before the rates arrive; rows that fell back to Stat Value are sorted again.
function TradeQueryClass:ResortCXFallbackRows()
	local rows = self.cxFallbackRows
	self.cxFallbackRows = {}
	for rowIdx in pairs(rows) do
		if self.resultTbl[rowIdx] then
			self:UpdateControlsWithItems(rowIdx)
		end
	end
end

local function initStatSortSelectionList(list)
	t_insert(list,  {
		label = "Full DPS",
		stat = "FullDPS",
		weightMult = 1.0,
	})
	t_insert(list,  {
		label = "Effective Hit Pool",
		stat = "TotalEHP",
		weightMult = 0.5,
	})
end

-- we do not want to overwrite previous list if the new list is the default, e.g. hitting reset multiple times in a row
local function isSameAsDefaultList(list)
	return list and #list == 2
		and list[1].stat == "FullDPS" and list[1].weightMult == 1.0
		and list[2].stat == "TotalEHP" and list[2].weightMult == 0.5
end

-- Opens the item pricing popup
function TradeQueryClass:PriceItem()
	self.tradeQueryGenerator = new("TradeQueryGenerator"):TradeQueryGenerator(self)
	main.onFrameFuncs["TradeQueryGenerator"] = function()
		self.tradeQueryGenerator:OnFrame()
	end

	-- Set main Price Builder pane height and width
	local row_height = 20
	local row_vertical_padding = 4
	local top_pane_alignment_ref = nil
	local pane_margins_horizontal = 16
	local pane_margins_vertical = 16

	local newItemList = { }
	for index, itemSetId in ipairs(self.itemsTab.itemSetOrderList) do
		local itemSet = self.itemsTab.itemSets[itemSetId]
		t_insert(newItemList, itemSet.title or "Default")
	end
	self.controls.setSelect = new("DropDownControl"):DropDownControl({ "TOPLEFT", nil, "TOPLEFT" }, { pane_margins_horizontal, pane_margins_vertical, 188, row_height }, newItemList, function(index, value)
		self.itemsTab:SetActiveItemSet(self.itemsTab.itemSetOrderList[index])
		self.itemsTab:AddUndoState()
	end)
	self.controls.setSelect.enableDroppedWidth = true
	self.controls.setSelect.enabled = function()
		return #self.itemsTab.itemSetOrderList > 1
	end

	self.loginStatus = function()
		if main.api.authToken then
			self.clickTime = nil
			return "Authenticated"
		elseif self.clickTime then
			local left = m_max(0,(self.clickTime + 60) - os.time())
			if left == 0 then
				self.clickTime = nil
				return "Not authenticated"
			else
				return self:FormatOAuthLoginStatus(left)
			end
		else
			return colorCodes.WARNING.."Not authenticated"
		end
	end

	if main.api.authToken then
		main.api:ValidateAuth(function(valid, _updateSettings)
			if valid then
				return
			else
				main.api:ResetDetails()
			end
		end)
	end
	self.controls.poesessidButton = new("ButtonControl"):ButtonControl({ "TOPLEFT", self.controls.setSelect, "TOPLEFT" }, { 0, row_height + row_vertical_padding, 188, row_height }, self.loginStatus, function()
		-- LOGIN
		if not main.api.authToken then
			main.api:FetchAuthToken(function()
				if main.api.authToken then
					self.loginStatus = "Authenticated"

					main.lastToken = main.api.authToken
					main.lastRefreshToken = main.api.refreshToken
					main.tokenExpiry = main.api.tokenExpiry
					main:SaveSettings()
				else
					self.loginStatus = colorCodes.WARNING.."Not authenticated"
				end
			end)
			self.clickTime = os.time()
		-- LOGOUT
		else
			main.lastToken = nil
			main.api.authToken = nil
			main.lastRefreshToken = nil
			main.api.refreshToken = nil
			main.tokenExpiry = nil
			main.api.tokenExpiry = nil
			main:SaveSettings()
		end
	end)
	self.controls.poesessidButton.tooltipText = [[
The Trader feature supports two modes of operation depending on the authorization availability.
You can click this button to authorize PoB by logging in.

^2Session Mode^7
- Requires authorization on pathofexile.com.
- You can search, compare, and quickly import items without leaving Path of Building.
- You can select an item and search it directly.
- You can generate and perform searches for the private leagues you are participating.

^xFF9922No Session Mode^7
- Doesn't require authorization.
- You cannot search and compare items in Path of Building.
- You can generate weighted search URLs but have to visit the trade site and manually import items.
- You can only generate weighted searches for public leagues. (Generated searches can be modified
on trade site to work on other leagues and realms)]]

	-- Buyout selection
	self.tradeTypes = {
		"Instant buyout",
		"Instant buyout and in person",
		"In person (online in league)",
		"In person (online)",
		"Any (includes offline)"
	}

	self.controls.tradeTypeSelection = new("DropDownControl"):DropDownControl({ "TOPLEFT", self.controls.poesessidButton, "BOTTOMLEFT" },
		{ 0, row_vertical_padding, 188, row_height }, self.tradeTypes, function(index, value)
			self.tradeTypeIndex = index
		end)
	-- remember previous choice
	self.controls.tradeTypeSelection:SetSel(self.tradeTypeIndex or 1)

	-- Fetches Box
	self.maxFetchPerSearchDefault = 2
	self.controls.fetchCountEdit = new("EditControl"):EditControl({ "TOPRIGHT", nil, "TOPRIGHT" }, { -12, 19, 150, row_height }, "", "Fetch Pages", "%D", 3, function(buf)
		self.maxFetchPages = m_min(m_max(tonumber(buf) or self.maxFetchPerSearchDefault, 1), 10)
		self.tradeQueryRequests.maxFetchPerSearch = 10 * self.maxFetchPages
		self.controls.fetchCountEdit.focusValue = self.maxFetchPages
	end)
	self.controls.fetchCountEdit.focusValue = self.maxFetchPerSearchDefault
	self.tradeQueryRequests.maxFetchPerSearch = 10 * self.maxFetchPerSearchDefault
	self.controls.fetchCountEdit:SetText(tostring(self.maxFetchPages or self.maxFetchPerSearchDefault))
	function self.controls.fetchCountEdit:OnFocusLost()
		self:SetText(tostring(self.focusValue))
	end
	self.controls.fetchCountEdit.tooltipFunc = function(tooltip)
		tooltip:Clear()
		tooltip:AddLine(16, "Specify maximum number of item pages to retrieve per search from PoE Trade.")
		tooltip:AddLine(16, "Each page fetches up to 10 items.")
		tooltip:AddLine(16, "Acceptable Range is: 1 to 10")
	end

	-- Stat sort popup button
	-- if the list is nil or empty, set default sorting, otherwise keep whatever was loaded from xml
	if not self.statSortSelectionList or (#self.statSortSelectionList) == 0 then
		self.statSortSelectionList = { }
		initStatSortSelectionList(self.statSortSelectionList)
	end
	self.controls.StatWeightMultipliersButton = new("ButtonControl"):ButtonControl({ "TOPRIGHT", self.controls.fetchCountEdit, "BOTTOMRIGHT" }, { 0, row_vertical_padding, 150, row_height }, "^7Adjust search weights", function()
		self.itemsTab.modFlag = true
		self:SetStatWeights()
	end)
	self.controls.StatWeightMultipliersButton.tooltipFunc = function(tooltip)
		tooltip:Clear()
		tooltip:AddLine(16, "Sorts the weights by the stats selected multiplied by a value")
		tooltip:AddLine(16, "Currently sorting by:")
		for _, stat in ipairs(self.statSortSelectionList) do
			tooltip:AddLine(16, s_format("%s: %.2f", stat.label, stat.weightMult))
		end
	end
	self.sortModes = {
		StatValue = "(Highest) Stat Value",
		StatValuePrice = "Stat Value / Price",
		Price = "(Lowest) Price",
		Weight = "(Highest) Weighted Sum",
	}
	-- Item sort dropdown
	self.itemSortSelectionList = {
		self.sortModes.StatValue,
		self.sortModes.StatValuePrice,
		self.sortModes.Price,
		self.sortModes.Weight,
	}
	self.controls.itemSortSelection = new("DropDownControl"):DropDownControl({ "TOPRIGHT", self.controls.StatWeightMultipliersButton, "TOPLEFT" }, { -8, 0, 170, row_height }, self.itemSortSelectionList, function(index, value)
		self.pbItemSortSelectionIndex = index
		for row_idx, _ in pairs(self.resultTbl) do
			self:UpdateControlsWithItems(row_idx)
		end
	end)
	self.controls.itemSortSelection.tooltipText =
[[Weighted Sum searches will always sort using descending weighted sum
Additional post filtering options can be done these include:
Highest Stat Value - Sort from highest to lowest Stat Value change of equipping item
Highest Stat Value / Price - Sorts from highest to lowest by estimated Stat Value per currency
Lowest Price - Sorts from lowest to highest price of retrieved items
Highest Weight - Displays the order retrieved from trade]]
	-- avoid calling selFunc to avoid updating controls before they are initialised
	self.controls.itemSortSelection:SetSel(self.pbItemSortSelectionIndex, true)
	self.controls.itemSortSelectionLabel = new("LabelControl"):LabelControl({ "TOPRIGHT", self.controls.itemSortSelection, "TOPLEFT" }, { -4, 0, 56, 16 }, "^7Sort By:")

	-- Realm selection
	self.controls.realmLabel = new("LabelControl"):LabelControl({ "LEFT", self.controls.setSelect, "RIGHT" }, { 18, 0, 20, row_height - 4 }, "^7Realm:")
	self.controls.realm = new("DropDownControl"):DropDownControl({ "LEFT", self.controls.realmLabel, "RIGHT" }, { 6, 0, 150, row_height }, self.realmDropList, function(index, value)
		self.pbRealmIndex = index
		if self.pbRealm ~= self.realmIds[value] then
			self.pbRealm = self.realmIds[value]
			self:PullCXData()
		end
		local function setLeagueDropList()
			self.itemsTab.leagueDropList = copyTable(self.allLeagues[self.pbRealm])
			self.controls.league:SetList(self.itemsTab.leagueDropList)
			-- invalidate selIndex to trigger select function call in the SetSel
			self.controls.league.selIndex = nil
			self.controls.league:SetSel(self.pbLeagueIndex)
		end
		if self.allLeagues[self.pbRealm] then
			setLeagueDropList()
		else
			self.tradeQueryRequests:FetchLeagues(self.pbRealm, function(leagues, errMsg)
				if errMsg then
					self:SetNotice(self.controls.pbNotice, "Error while fetching league list: "..errMsg)
					return
				end
				local sorted_leagues = { }
				for _, league in ipairs(leagues) do
					if league ~= "Standard" and league ~= "Hardcore" then
						t_insert(sorted_leagues, league)
					end
				end
				t_insert(sorted_leagues, "Standard")
				t_insert(sorted_leagues, "Hardcore")
				self.allLeagues[self.pbRealm] = sorted_leagues
				setLeagueDropList()
			end)
		end
	end)
	self.controls.realm:SetSel(self.pbRealmIndex)
	self.controls.realm.enabled = function()
		return #self.controls.realm.list > 1
	end

	-- League selection
	self.controls.leagueLabel = new("LabelControl"):LabelControl({ "TOPRIGHT", self.controls.realmLabel, "TOPRIGHT" }, { 0, row_height + row_vertical_padding, 20, row_height - 4 }, "^7League:")
	self.controls.league = new("DropDownControl"):DropDownControl({ "LEFT", self.controls.leagueLabel, "RIGHT" }, { 6, 0, 150, row_height }, self.itemsTab.leagueDropList, function(index, value)
		self.pbLeagueIndex = index
		self.pbLeague = value
	end)
	self.controls.league:SetSel(self.pbLeagueIndex)
	self.controls.league.enabled = function()
		return #self.controls.league.list > 1
	end

	if self.pbRealm == "" then
		self:UpdateRealms()
	end

	local activeJewelSockets = {
		["Weapon 1"] = { }, ["Weapon 2"] = { }, ["Weapon 1 Swap"] = { }, ["Weapon 2 Swap"] = { }, ["Weapon 1 Set 3"] = { }, ["Weapon 2 Set 3"] = { }, ["Helmet"] = { },
		["Body Armour"] = { }, ["Gloves"] = { }, ["Boots"] = { },
		["Belt"] = { }, ["Ring 1"] = { }, ["Ring 2"] = { }, ["Ring 3"] = { },
	}
	-- loop all slots, set any active jewel sockets
	for index, slot in pairs(self.itemsTab.slots) do
		if index:find("Jewel Socket") and slot.shown() then
			t_insert(activeJewelSockets[slot.parentSlot.slotName], slot)
		end
	end
	for _, jewel in pairs(activeJewelSockets) do -- sort Jewel #1 > Jewel #2
		t_sort(jewel, function(a, b)
			return a.label < b.label
		end)
	end

	-- Individual slot rows
	local slotTables = {}
	for _, slotName in ipairs(baseSlots) do
		if self.itemsTab.slots[slotName].shown() then
			t_insert(slotTables, { slotName = slotName })
		end
		-- add jewel sockets to slotTables if exist for this slot
		if activeJewelSockets[slotName] then
			for _, jewelSocket in pairs(activeJewelSockets[slotName]) do
				t_insert(slotTables, { slotName = jewelSocket.label, fullName = jewelSocket.slotName }) -- actual slotName doesn't fit/excessive in slotName on popup but is needed for exact matching later
			end
		end
	end
	local activeSocketList = { }
	for nodeId, slot in pairs(self.itemsTab.sockets) do
		if not slot.inactive then
			t_insert(activeSocketList, nodeId)
		end
	end
	table.sort(activeSocketList)
	local activeUniqueJewelSocket
	for _, nodeId in ipairs(activeSocketList) do
		if not activeUniqueJewelSocket and not self.itemsTab.build.spec.nodes[nodeId].containJewelSocket then
			activeUniqueJewelSocket = nodeId
		end
		t_insert(slotTables, { slotName = self.itemsTab.sockets[nodeId].label, nodeId = nodeId })
	end

	self.controls.authenticateButton = new("ButtonControl"):ButtonControl({ "TOPLEFT", self.controls.characterImportAnchor, "TOPLEFT" }, { 0, 0, 200, 16 }, "^7Authorize with Path of Exile", function()
		main.api:FetchAuthToken(function()
			if main.api.authToken then
				self.charImportStatus = "Authenticated"

				main.lastToken = main.api.authToken
				main.lastRefreshToken = main.api.refreshToken
				main.tokenExpiry = main.api.tokenExpiry
				main:SaveSettings()

				TradeQueryClass:SetNotice(self.controls.pbNotice, "")
			else
				self.charImportStatus = colorCodes.WARNING.."Not authenticated"
			end
		end)
		local clickTime = os.time()
		self.charImportStatus = function() return "Logging in... (" .. m_max(0, (clickTime + 30) - os.time()) .. ")" end
	end)
	self.controls.authenticateButton.shown = function()
		return self.charImportMode == "AUTHENTICATION"
	end

	self.controls.sectionAnchor = new("LabelControl"):LabelControl({ "LEFT", self.controls.tradeTypeSelection, "LEFT" }, { 0, row_vertical_padding, 0, 0 }, "")
	top_pane_alignment_ref = {"TOPLEFT", self.controls.sectionAnchor, "TOPLEFT"}
	local scrollBarShown = #slotTables > 21 -- clipping starts beyond this
	-- dynamically hide rows that are above or below the scrollBar
	local hideRowFunc = function(self, index)
		if scrollBarShown then
			local rowWithPadding = row_height + row_vertical_padding
			-- this many items fit in the scrollBar "box" so as the offset moves, we need to dynamically show what is within the boundaries
			local maxItemsInView = math.floor(self.controls.scrollBar.height / rowWithPadding) - 2
			if (index <= maxItemsInView and (self.controls.scrollBar.offset < (rowWithPadding * (index - 1) + row_vertical_padding))) or
				-- the second and in this applies if we have more than 44 slots because we need to hide the next "page" of rows as they go above the line, e.g. #23 could be above or below the "box"
				(index >= maxItemsInView + 1 and (self.controls.scrollBar.offset > rowWithPadding * (index - maxItemsInView) and self.controls.scrollBar.offset < rowWithPadding * (index - 1))) then
				return true
			end
		else
			return true
		end
		return false
	end
	for index, slotTbl in pairs(slotTables) do
		self.slotTables[index] = slotTbl
		self:PriceItemRowDisplay(index, top_pane_alignment_ref, row_vertical_padding, row_height)
		self.controls["name"..index].shown = function()
			return hideRowFunc(self, index)
		end
	end

	self.controls.otherTradesLabel = new("LabelControl"):LabelControl(top_pane_alignment_ref, { 0, (#slotTables + 1) * (row_height + row_vertical_padding), 100, 16 }, "^8Other trades:")
	self.controls.otherTradesLabel.shown = function()
		return hideRowFunc(self, #slotTables+1)
	end
	local row_count = #slotTables + 1
	self.slotTables[row_count] = { slotName = "Megalomaniac", unique = true, alreadyCorrupted = true, selectedJewelNodeId = activeUniqueJewelSocket }
	self:PriceItemRowDisplay(row_count, top_pane_alignment_ref, row_vertical_padding, row_height)
	self.controls["name"..row_count].y = self.controls["name"..row_count].y + (row_height + row_vertical_padding) -- Megalomaniac needs to drop an extra row for "Other Trades"
	self.controls["name"..row_count].shown = function()
		return hideRowFunc(self, row_count)
	end

	row_count = row_count + 1
	self.slotTables[row_count] = { slotName = "Heart of the Well", unique = true, selectedJewelNodeId = activeUniqueJewelSocket }
	self:PriceItemRowDisplay(row_count, top_pane_alignment_ref, row_vertical_padding, row_height)
	self.controls["name"..row_count].y = self.controls["name"..row_count].y + (row_height + row_vertical_padding)
	self.controls["name"..row_count].shown = function()
		return hideRowFunc(self, row_count)
	end

	row_count = row_count + 1
	self.slotTables[row_count] = { slotName = "Against the Darkness", unique = true, selectedJewelNodeId = activeUniqueJewelSocket }
	self:PriceItemRowDisplay(row_count, top_pane_alignment_ref, row_vertical_padding, row_height)
	self.controls["name"..row_count].y = self.controls["name"..row_count].y + (row_height + row_vertical_padding)
	self.controls["name"..row_count].shown = function()
		return hideRowFunc(self, row_count)
	end

	row_count = row_count + 1
	self.slotTables[row_count] = { slotName = "Pale Sovereign's Demand", unique = true, alreadyCorrupted = true, selectedJewelNodeId = activeUniqueJewelSocket }
	self:PriceItemRowDisplay(row_count, top_pane_alignment_ref, row_vertical_padding, row_height)
	self.controls["name"..row_count].y = self.controls["name"..row_count].y + (row_height + row_vertical_padding)
	self.controls["name"..row_count].shown = function()
		return hideRowFunc(self, row_count)
	end

	-- fix case where the row count is reduced from the last time the popup was
	-- opened, which would leave extra row controls in the menu
	for k, v in pairs(self.controls) do
		local number = k:match("(%d+)")
		if number and tonumber(number) > row_count then
			self.controls[k] = nil
		end
	end

	row_count = row_count + 2

	local effective_row_count = row_count - ((scrollBarShown and #slotTables >= 19) and #slotTables-19 or 0) + 2 + 2 -- Two top menu rows, two bottom rows, slots after #19 overlap the other controls at the bottom of the pane
	self.effective_rows_height = row_height * (effective_row_count - #slotTables + (18 - (#slotTables > 37 and 3 or 0))) -- scrollBar height, "18 - slotTables > 37" logic is fine tuning whitespace after last row
	self.pane_height = (row_height + row_vertical_padding) * effective_row_count + 3 * pane_margins_vertical + row_height / 2
	local pane_width = 915 + (scrollBarShown and 25 or 0)

	self.controls.scrollBar = new("ScrollBarControl"):ScrollBarControl({ "TOPRIGHT", self.controls["StatWeightMultipliersButton"], "TOPRIGHT" }, { 0, 25, 18, 0 }, 50, "VERTICAL", false)
	self.controls.scrollBar.shown = function() return scrollBarShown end

	self.controls.fullPrice = new("LabelControl"):LabelControl({ "BOTTOM", nil, "BOTTOM" }, { 0, -row_height - pane_margins_vertical - row_vertical_padding, pane_width - 2 * pane_margins_horizontal, row_height }, "")
	self.controls.close = new("ButtonControl"):ButtonControl({ "BOTTOM", nil, "BOTTOM" }, { 0, -pane_margins_vertical, 90, row_height }, "Done", function()
		main:ClosePopup()
	end)

	self.controls.pbNotice = new("LabelControl"):LabelControl({ "BOTTOMRIGHT", nil, "BOTTOMRIGHT" }, { -row_height - pane_margins_vertical - row_vertical_padding, -pane_margins_vertical, 300, row_height }, "")

	-- used in PopupDialog:Draw()
	local function scrollBarFunc()
		self.controls.scrollBar.height = self.pane_height-100
		self.controls.scrollBar:SetContentDimension(self.pane_height-100, self.effective_rows_height)
		self.controls.sectionAnchor.y = -self.controls.scrollBar.offset
	end

	local function onRateLimit(backoff)
		self.backoffFinish = get_time() + backoff
		self.countDown = coroutine.create(function()
			while self.backoffFinish  do
				local now = get_time()
				if self.backoffFinish < (now + 0.5) then
					self.backoffFinish = nil
					self:SetNotice(self.controls.pbNotice, "")
					return
				end
				local msg = s_format("Rate limited. Retrying after %s seconds...",  self.backoffFinish - now)
				self:SetNotice(self.controls.pbNotice, colorCodes.WARNING..msg)
				coroutine.yield()
			end
		end)
	end
	main.onFrameFuncs["TradeQueryRequests"] = function()
		self.tradeQueryRequests:ProcessQueue(onRateLimit)
		if self.countDown then
			coroutine.resume(self.countDown)
			if coroutine.status(self.countDown) == "dead" then
				self.countDown = nil
			end
		end
	end
	self:PullCXData()
	main:OpenPopup(pane_width, self.pane_height, "Trader", self.controls, nil, nil, "close", (scrollBarShown and scrollBarFunc or nil))
end

-- Popup to set stat weight multipliers for sorting
function TradeQueryClass:SetStatWeights(previousSelectionList)
	previousSelectionList = previousSelectionList or {}
	local controls = { }
	local statList = { }
	local sliderController = { index = 1 }
	local popupHeight = 500

	local listYOffset = 45
	-- account for top gap, bottom button size and gap, and a gap before buttons
	local listHeight = popupHeight - 45 - 30 - 10

	controls.ListControl = new("TradeStatWeightMultiplierListControl"):TradeStatWeightMultiplierListControl({ "TOPLEFT", nil, "TOPRIGHT" },
		{ -410, 45, 400, listHeight }, statList, sliderController)

	for _, stat in ipairs(data.powerStatList) do
		if not stat.ignoreForItems and stat.label ~= "Name" then
			t_insert(statList, {
				label = "0      :  "..stat.label,
				stat = {
					label = stat.label,
					stat = stat.stat,
					transform = stat.transform,
					weightMult = 0,
				}
			})
		end
	end

	controls.SliderLabel = new("LabelControl"):LabelControl({ "TOPLEFT", nil, "TOPRIGHT" }, { -410, 20, 0, 16 }, "^7" .. statList[1].stat.label .. ":")
	controls.Slider = new("SliderControl"):SliderControl({ "TOPLEFT", controls.SliderLabel, "TOPRIGHT" }, { 20, 0, 150, 16 }, function(value)
		if value == 0 then
			controls.SliderValue.label = "^7Disabled"
			statList[sliderController.index].stat.weightMult = 0
			statList[sliderController.index].label = s_format("%d      :  ", 0)..statList[sliderController.index].stat.label
		else
			controls.SliderValue.label = s_format("^7%.2f", 0.01 + value * 0.99)
			statList[sliderController.index].stat.weightMult = 0.01 + value * 0.99
			statList[sliderController.index].label = s_format("%.2f :  ", 0.01 + value * 0.99)..statList[sliderController.index].stat.label
		end
	end)
	controls.SliderValue = new("LabelControl"):LabelControl({ "TOPLEFT", controls.Slider, "TOPRIGHT" }, { 20, 0, 0, 16 }, "^7Disabled")
	controls.Slider.tooltip.realDraw = controls.Slider.tooltip.Draw
	controls.Slider.tooltip.Draw = function(self, x, y, width, height, viewPort)
		local sliderOffsetX = round(184 * (1 - controls.Slider.val))
		local tooltipWidth, tooltipHeight = self:GetSize()
		if main.screenW >= 1338 - sliderOffsetX then
			return controls[stat.label.."Slider"].tooltip.realDraw(self, x - 8 - sliderOffsetX, y - 4 - tooltipHeight, width, height, viewPort)
		end
		return controls.Slider.tooltip.realDraw(self, x, y, width, height, viewPort)
	end
	sliderController.SliderLabel = controls.SliderLabel
	sliderController.Slider = controls.Slider
	sliderController.SliderValue = controls.SliderValue

	for _, statBase in ipairs(self.statSortSelectionList) do
		for _, stat in ipairs(statList) do
			if stat.stat.stat == statBase.stat then
				stat.stat.weightMult = statBase.weightMult
				stat.label = s_format("%.2f :  ", statBase.weightMult)..statBase.label
				if statList[sliderController.index].stat.stat == statBase.stat then
					controls.Slider:SetVal(statBase.weightMult == 1 and 1 or statBase.weightMult - 0.01)
				end
			end
		end
	end

	controls.finalise = new("ButtonControl"):ButtonControl({ "BOTTOM", nil, "BOTTOM" }, { -90, -10, 80, 20 }, "Save", function()
		main:ClosePopup()

		-- used in ItemsTab to save to xml under TradeSearchWeights node
		local statSortSelectionList = {}
		for stat, statTable in pairs(statList) do
			if statTable.stat.weightMult > 0 then
				t_insert(statSortSelectionList, statTable.stat)
			end
		end
		if (#statSortSelectionList) > 0 then
			--THIS SHOULD REALLY GIVE A WARNING NOT JUST USE PREVIOUS
			self.statSortSelectionList = statSortSelectionList
		end
		for row_idx in pairs(self.resultTbl) do
			self:UpdateControlsWithItems(row_idx)
		end
    end)
	controls.cancel = new("ButtonControl"):ButtonControl({ "BOTTOM", nil, "BOTTOM" }, { 0, -10, 80, 20 }, "Cancel", function()
		if previousSelectionList and #previousSelectionList > 0 then
			self.statSortSelectionList = copyTable(previousSelectionList, true)
		end
		main:ClosePopup()
	end)
	controls.reset = new("ButtonControl"):ButtonControl({ "BOTTOM", nil, "BOTTOM" }, { 90, -10, 80, 20 }, "Reset", function()
		local previousSelection = { }
		if isSameAsDefaultList(self.statSortSelectionList) then
			previousSelection = copyTable(previousSelectionList, true)
		else
			previousSelection = copyTable(self.statSortSelectionList, true) -- this is so we can revert if user hits Cancel after Reset
		end
		self.statSortSelectionList = { }
		initStatSortSelectionList(self.statSortSelectionList)
		main:ClosePopup()
		self:SetStatWeights(previousSelection)
	end)
	main:OpenPopup(420, popupHeight, "Stat Weight Multipliers", controls)
end

-- Method to set the notice message in upper right of PoB Trader pane
function TradeQueryClass:SetNotice(notice_control, msg)
	if msg:find("No Matching Results") then
		msg = colorCodes.WARNING .. msg
	elseif msg:find("Error") then
		msg = colorCodes.NEGATIVE .. msg
	end
	notice_control.label = msg
end

-- Adds to the notice instead of replacing it; nil or empty notes are ignored.
function TradeQueryClass:AppendNotice(notice_control, note)
	if not note or note == "" then
		return
	end
	local current = notice_control.label or ""
	self:SetNotice(notice_control, current ~= "" and current .. " " .. note or note)
end

-- Applies the Query Options' rune and anoint choices to found items.
-- Assume the user will add quality if they buy the item
function TradeQueryClass:NormaliseResultQuality(items)
	for _, entry in ipairs(items) do
		local item = new("Item"):Item(entry.item_string)
		if item.base then
			item:NormaliseQuality()
			entry.item_string = item:BuildRaw()
		end
	end
end

function TradeQueryClass:ApplyAugmentBehaviour(items, slotName)
	local generator = self.tradeQueryGenerator
	if generator.lastAugmentBehaviour == "Copy Current" or generator.lastAnointBehaviour == "Copy Current" then
		for _, entry in ipairs(items) do
			local item = new("Item"):Item(entry.item_string)
			-- avoid interacting with badly parsed stuff
			if item.base and item.type then
				self.itemsTab:CopyAnointsAndAugments(item, true, true, slotName)
				entry.item_string = item:BuildRaw()
			end
		end
	elseif generator.lastAugmentBehaviour == "Remove" then
		for _, entry in ipairs(items) do
			local item = new("Item"):Item(entry.item_string)
			-- sockets are kept as-is so the user can see e.g. exceptional or corrupted sockets
			local validRunes = self.itemsTab:GetValidRunesForItem(item)
			for runeIdx, rune in ipairs(item.runes or {}) do
				if not self.itemsTab:IsSocketBoundRune(item, rune, validRunes) then
					item.runes[runeIdx] = "None"
				end
			end
			item:UpdateRunes()
			entry.item_string = item:BuildRaw()
		end
	elseif generator.lastAnointBehaviour == "Remove" then
		for _, entry in ipairs(items) do
			local item = new("Item"):Item(entry.item_string)
			item.enchantModLines = {}
			entry.item_string = item:BuildRaw()
		end
	end
	return items
end

-- Method to reduce the full output to only the values that were 'weighted'
function TradeQueryClass:ReduceOutput(output)
	local smallOutput = {}
	for _, statTable in ipairs(self.statSortSelectionList) do
		smallOutput[statTable.stat] = data.powerStatList.GetFromOutput(output, statTable)
		if statTable.stat == "FullDPS" and not output.FullDPS then
			smallOutput.TotalDPS = data.powerStatList.GetFromOutput(output, { stat = "TotalDPS" })
			smallOutput.TotalDotDPS = data.powerStatList.GetFromOutput(output, { stat = "TotalDotDPS" })
			smallOutput.CombinedDPS = data.powerStatList.GetFromOutput(output, { stat = "CombinedDPS" })
		end
	end
	return smallOutput
end

local function getTradeStatValue(output, statTable, useFullDpsFallback)
	if useFullDpsFallback then
		return data.powerStatList.GetFromOutput(output, { stat = "TotalDPS" }, true) +
			data.powerStatList.GetFromOutput(output, { stat = "TotalDotDPS" }, true) +
			data.powerStatList.GetFromOutput(output, { stat = "CombinedDPS" }, true)
	end
	return data.powerStatList.GetFromOutput(output, statTable, true)
end

local function getTradeStatRatio(baseOutput, newOutput, statTable)
	local useFullDpsFallback = statTable.stat == "FullDPS" and not (baseOutput.FullDPS and newOutput.FullDPS)
	local baseStat = getTradeStatValue(baseOutput, statTable, useFullDpsFallback)
	local newStat = getTradeStatValue(newOutput, statTable, useFullDpsFallback)
	if baseStat == math.huge then
		return newStat == math.huge and 1 or 0
	elseif newStat == math.huge then
		return data.misc.maxStatIncrease
	elseif baseStat == 0 then
		if newStat == 0 then
			return 1
		end
		return newStat > 0 and data.misc.maxStatIncrease or 0
	end
	return m_min(newStat / ((baseStat ~= 0) and baseStat or 1), data.misc.maxStatIncrease)
end

function TradeQueryClass:ComputeStatDetails(baseOutput, newOutput)
	local details = {}
	for _, statTable in ipairs(self.statSortSelectionList) do
		local statRatio = getTradeStatRatio(baseOutput, newOutput, statTable)
		local percentChange = (statRatio - 1) * 100
		if statTable.transform then
			percentChange = (statTable.transform(statRatio) - statTable.transform(1)) * 100
		end
		t_insert(details, {
			label = statTable.label,
			stat = statTable.stat,
			percentChange = percentChange,
			weightMult = statTable.weightMult or 0,
		})
	end
	return details
end

function TradeQueryClass:GetResultScorePercent(evaluation)
	if not evaluation or not evaluation.statDetails then
		return nil
	end
	local totalWeight = 0
	local scorePercent = 0
	for _, detail in ipairs(evaluation.statDetails) do
		local weightMult = detail.weightMult or 0
		totalWeight = totalWeight + weightMult
		scorePercent = scorePercent + (detail.percentChange or 0) * weightMult
	end
	return totalWeight > 0 and scorePercent / totalWeight or nil
end

-- Method to evaluate a result by getting it's output and weight
function TradeQueryClass:GetResultEvaluation(row_idx, result_index, calcFunc, baseOutput)
	local result = self.resultTbl[row_idx][result_index]
	if not calcFunc then -- Always evaluate when calcFunc is given
		calcFunc, baseOutput = self.itemsTab.build.calcsTab:GetMiscCalculator()
		local onlyWeightedBaseOutput = self:ReduceOutput(baseOutput)
		if not self.onlyWeightedBaseOutput[row_idx] then
			self.onlyWeightedBaseOutput[row_idx] = { }
		end
		if not self.lastComparedWeightList[row_idx] then
			self.lastComparedWeightList[row_idx] = { }
		end
		-- If the interesting stats are the same (the build hasn't changed) and result has already been evaluated, then just return that
		if result.evaluation and tableDeepEquals(onlyWeightedBaseOutput, self.onlyWeightedBaseOutput[row_idx][result_index]) and tableDeepEquals(self.statSortSelectionList, self.lastComparedWeightList[row_idx][result_index]) then
			return result.evaluation
		end
		self.onlyWeightedBaseOutput[row_idx][result_index] = onlyWeightedBaseOutput
		self.lastComparedWeightList[row_idx][result_index] = self.statSortSelectionList
	end

	local slotTbl = self.slotTables[row_idx]
	local jewelNodeId = slotTbl.nodeId or slotTbl.selectedJewelNodeId
	if slotTbl.slotName == "Megalomaniac" then
		local addedNodes = {}
		for nodeName in (result.item_string.."\r\n"):gmatch("Allocates (.-)\r?\n") do
			local node = self.itemsTab.build.spec.tree.notableMap[nodeName:lower()]
			if node and node.recipes ~= nil then
				addedNodes[node] = true
			end
		end

		local fullNewOutput = calcFunc({ addNodes = addedNodes })
		local output = self:ReduceOutput(fullNewOutput)
		local weight = self.tradeQueryGenerator.WeightedRatioOutputs(baseOutput, output, self.statSortSelectionList)
		local statDetails = self:ComputeStatDetails(baseOutput, fullNewOutput)
		result.evaluation = {{ output = output, weight = weight, statDetails = statDetails }}
	else
		local slotName = jewelNodeId and "Jewel " .. tostring(jewelNodeId) or slotTbl.slotName
		local item = new("Item"):Item(result.item_string)

		local fullNewOutput = calcFunc({ repSlotName = slotName, repItem = item })
		local output = self:ReduceOutput(fullNewOutput)
		local weight = self.tradeQueryGenerator.WeightedRatioOutputs(baseOutput, output, self.statSortSelectionList)
		local statDetails = self:ComputeStatDetails(baseOutput, fullNewOutput)
		result.evaluation = {{ output = output, weight = weight, statDetails = statDetails }}
	end
	return result.evaluation
end

-- Method to update controls after a search is completed
function TradeQueryClass:UpdateDropdownList(row_idx)
	local dropdownLabels = {}
	local dropdown = self.controls["resultDropdown".. row_idx]

	if not dropdown or not self.resultTbl[row_idx] or not self.sortedResultTbl[row_idx] then return end

	for result_index = 1, #self.sortedResultTbl[row_idx] do
		local pb_index = self.sortedResultTbl[row_idx][result_index].index
		local result = self.resultTbl[row_idx][pb_index]
		if result then
			local price = result.owned and s_format(" %s(in build)", colorCodes.POSITIVE)
				or s_format(" %s(%s %s)", colorCodes["CURRENCY"], tostring(result.amount), result.currency)
			local item = new("Item"):Item(result.item_string)
			local eval = result.evaluation
			if self.itemsTab.build then
				eval = self:GetResultEvaluation(row_idx, pb_index)
			end
			local scorePercent = eval and self:GetResultScorePercent(eval[1])
			local scoreDetail = scorePercent and s_format("%s%+.1f%%", scorePercent >= 0 and colorCodes.POSITIVE or colorCodes.NEGATIVE, scorePercent)
			t_insert(dropdownLabels, {
				label = colorCodes[item.rarity] .. item.name .. price,
				detail = scoreDetail,
				strikethrough = scorePercent and scorePercent < 0,
			})
		end
	end
	dropdown.selIndex = 1
	dropdown:SetList(dropdownLabels)
end
function TradeQueryClass:ResetResultRow(rowIdx)
	self.itemIndexTbl[rowIdx] = nil
	self.sortedResultTbl[rowIdx] = nil
	self.resultTbl[rowIdx] = nil
	self.totalPrice[rowIdx] = nil
	self:UpdateDropdownList(rowIdx)
	self.controls.fullPrice.label = "^7Total Price: " .. self:GetTotalPriceString()
end
function TradeQueryClass:UpdateControlsWithItems(row_idx)
	local sortMode = self.itemSortSelectionList[self.pbItemSortSelectionIndex]
	local sortedItems, errMsg, reason = self:SortFetchResults(row_idx, sortMode)
	self.cxFallbackRows[row_idx] = nil
	if errMsg == "MissingConversionRates" then
		-- sorted again by price once rates arrive, see ResortCXFallbackRows
		self.cxFallbackRows[row_idx] = true
		local because = reason and " (" .. reason .. ")" or ""
		self:SetNotice(self.controls.pbNotice, "^4Currency rates unavailable" .. because .. ". Falling back to Stat Value sort.")
		sortedItems, errMsg = self:SortFetchResults(row_idx, self.sortModes.StatValue)
	elseif errMsg then
		self:SetNotice(self.controls.pbNotice, "Error: " .. errMsg)
		return
	else
		self:SetNotice(self.controls.pbNotice, "")
	end

	self.sortedResultTbl[row_idx] = sortedItems
	if not sortedItems[1] then
		self:ResetResultRow(row_idx)
		self:SetNotice(self.controls.pbNotice, "^4No compatible items found for this slot.")
		return
	end
	local pb_index = sortedItems[1].index
	self.itemIndexTbl[row_idx] = pb_index
	self.controls["priceButton".. row_idx].tooltipText = "Sorted by " .. self.itemSortSelectionList[self.pbItemSortSelectionIndex]
	self:SetFetchResultReturn(row_idx, pb_index)
	self:UpdateDropdownList(row_idx)
end

-- Method to set the current result return in the pane based of an index
function TradeQueryClass:SetFetchResultReturn(row_idx, index)
	local result = self.resultTbl[row_idx] and self.resultTbl[row_idx][index]
	if not result then
		return
	end
	self.totalPrice[row_idx] = self:GetResultPrice(result)
	self.controls.fullPrice.label = "^7Total Price: " .. self:GetTotalPriceString()
end

-- Method to sort the fetched results
function TradeQueryClass:SortFetchResults(row_idx, mode)
	local calcFunc, baseOutput
	local function getResultWeight(result_index)
		if not calcFunc then
			calcFunc, baseOutput = self.itemsTab.build.calcsTab:GetMiscCalculator()
		end
		local sum = 0
		for _, eval in ipairs(self:GetResultEvaluation(row_idx, result_index)) do
			sum = sum + eval.weight
		end
		return sum
	end
	--- @return table<integer, number>? divPrices
	--- @return string? reason why prices could not be compared
	local function getPriceTable()
		local rates, reason = self.currencyExchange:GetLeagueRates(self.pbRealm, self.pbLeague)
		if not rates then
			return nil, reason
		end
		--- @type table<integer, number>
		local divPrices = {}
		for idx, item in ipairs(self.resultTbl[row_idx]) do
			local price = self:GetResultPrice(item)
			if item.owned then
				divPrices[idx] = 0
			elseif not price then
				return nil, "listing without a price"
			else
				local divs = self:ConvertCurrencyToDivs(price.currency, price.amount)
				if not divs then
					return nil, "no rate for '" .. tostring(price.currency) .. "'"
				end
				divPrices[idx] = divs
			end
		end
		return divPrices
	end
	local newTbl = {}
	if mode == self.sortModes.Weight then
		for index, _ in pairs(self.resultTbl[row_idx]) do
			t_insert(newTbl, { outputAttr = index, index = index })
		end
		return newTbl
	elseif mode == self.sortModes.StatValue  then
		for result_index = 1, #self.resultTbl[row_idx] do
			t_insert(newTbl, { outputAttr = getResultWeight(result_index), index = result_index })
		end
		table.sort(newTbl, function(a,b) return a.outputAttr > b.outputAttr end)
	elseif mode == self.sortModes.StatValuePrice then
		local priceTable, reason = getPriceTable()
		if priceTable == nil then
			return nil, "MissingConversionRates", reason
		end
		-- log10 of a zero price (items already in the build) is -inf, which would put a free item
		-- on top however bad it is. Free items are priced like the cheapest paid result instead,
		-- so their stats decide and they win ties.
		local minPaidPrice
		for _, price in pairs(priceTable) do
			if price > 0 and (not minPaidPrice or price < minPaidPrice) then
				minPaidPrice = price
			end
		end
		minPaidPrice = minPaidPrice or 1
		for result_index = 1, #self.resultTbl[row_idx] do
			-- generally, because we are filtering our results to only the top
			-- contenders, we will end up with a small spread of result weights.
			-- this is however not true for prices as *decent* items might start
			-- at a couple of div while perfect items are worth hundreds of
			-- divs. I think the best option here is weight - k * log10(price)
			-- to prioritise good items while only slightly punishing high
			-- prices. another option would be weight / log10(price), but it
			-- still seems to overrate very cheap items that are bad

			-- scaling factor for price
			local k = 0.1
			t_insert(newTbl,
				{ outputAttr = getResultWeight(result_index) - k * math.log(m_max(priceTable[result_index], minPaidPrice), 10), index =
				result_index })
		end
		table.sort(newTbl, function(a,b)
			if a.outputAttr ~= b.outputAttr then
				return a.outputAttr > b.outputAttr
			end
			return priceTable[a.index] < priceTable[b.index]
		end)
	elseif mode == self.sortModes.Price then
		local priceTable, reason = getPriceTable()
		if priceTable == nil then
			return nil, "MissingConversionRates", reason
		end
		for result_index, price in pairs(priceTable) do
			t_insert(newTbl, { outputAttr = price, index = result_index })
		end
		table.sort(newTbl, function(a,b) return a.outputAttr < b.outputAttr end)
	else
		return nil, "InvalidSort"
	end
	return newTbl
end

-- ensure we only take in items that parse properly to avoid crash issues and fit in the
-- provided slotName
---@param itemEntries table
---@param slotName string
function TradeQueryClass:FilterToSafeItems(itemEntries, slotName)
	local itemsSafe = {}
	for _, entry in ipairs(itemEntries) do
		local item = new("Item"):Item(entry.item_string)
		if item.base and ((not slotName) or self.itemsTab:IsItemValidForSlot(item, slotName)) then
			t_insert(itemsSafe, entry)
		end
	end
	return itemsSafe
end

-- Items already in the build cost nothing to use, so they compete with trade listings at a price of
-- zero: a search can then show that something you already own is the best option.
function TradeQueryClass:GetOwnedItemEntries()
	local entries = {}
	for _, item in ipairs(self.itemsTab:GetUnequippedItems()) do
		t_insert(entries, { owned = true, itemId = item.id, id = "build:" .. item.id, item_string = item:BuildRaw() })
	end
	return entries
end

---Fills a row with the trade items that fit the slot, plus the build's own items that fit.
---@param prepareTradeItems? fun(items: table[]): table[] adjusts trade items only; owned ones are used as they are
function TradeQueryClass:ShowRowResults(rowIdx, tradeItems, slotName, prepareTradeItems)
	local results = self:FilterToSafeItems(tradeItems, slotName)
	if prepareTradeItems then
		results = prepareTradeItems(results)
	end
	local owned = self:FilterToSafeItems(self:GetOwnedItemEntries(), slotName)
	for _, entry in ipairs(owned) do
		t_insert(results, entry)
	end
	self.resultTbl[rowIdx] = results
	self:UpdateControlsWithItems(rowIdx)
	if owned[1] then
		self:AppendNotice(self.controls.pbNotice, s_format("^7Includes %d item%s from your build (free).", #owned, #owned == 1 and "" or "s"))
	end
end

function TradeQueryClass:GetSelectedResult(rowIdx)
	local index = self.itemIndexTbl[rowIdx]
	return index and self.resultTbl[rowIdx] and self.resultTbl[rowIdx][index]
end

-- Price of a result for the total, or nil when it costs nothing (owned) or has no price.
function TradeQueryClass:GetResultPrice(result)
	if not result or result.owned or not result.currency or not result.amount then
		return nil
	end
	return { currency = result.currency, amount = result.amount }
end

-- Method to generate pane elements for each item slot
function TradeQueryClass:PriceItemRowDisplay(row_idx, top_pane_alignment_ref, row_vertical_padding, row_height)
	local controls = self.controls
	local slotTbl = self.slotTables[row_idx]
	local activeSlotRef = slotTbl.nodeId and self.itemsTab.activeItemSet[slotTbl.nodeId] or self.itemsTab.activeItemSet[slotTbl.slotName]
	local nodeId = slotTbl.nodeId or slotTbl.selectedJewelNodeId
	local activeSlot = nodeId and self.itemsTab.sockets[nodeId] or
						slotTbl.slotName and (self.itemsTab.slots[slotTbl.slotName] or
						slotTbl.slotName == "Watcher's Eye" and self:findValidSlotForWatchersEye() or
						slotTbl.fullName and self.itemsTab.slots[slotTbl.fullName]) -- fullName for Abyssal Sockets
	local function getSelectedSlot()
		local selectedNodeId = slotTbl.nodeId or slotTbl.selectedJewelNodeId
		return selectedNodeId and self.itemsTab.sockets[selectedNodeId] or activeSlot
	end
	local nameColor = slotTbl.unique and colorCodes.UNIQUE or "^7"
	controls["name" .. row_idx] = new("LabelControl"):LabelControl(top_pane_alignment_ref, { 0, row_idx * (row_height + row_vertical_padding), 165, row_height - 4 }, nameColor .. slotTbl.slotName)
	controls["bestButton" .. row_idx] = new("ButtonControl"):ButtonControl({ "LEFT", controls["name" .. row_idx], "LEFT" }, { 165 + 8, 0, 80, row_height }, "Find best", function()
		---@param query table A table of filters
		local function requestQueryHandler(context, query, errMsg)
			if errMsg then
				self:SetNotice(context.controls.pbNotice, colorCodes.NEGATIVE .. errMsg)
				return
			else
				self:SetNotice(context.controls.pbNotice, "")
			end
			if main.api.authToken == nil then
				local url = self.tradeQueryRequests:buildUrl(self.hostName .. "trade2/search", self.pbRealm, self.pbLeague)
				url = url .. "/" .. tradeHelpers.B64GzipEncode(dkjson.encode(query))
				controls["uri"..context.row_idx]:SetText(url, true)
				return
			end
			local searches, planNote = self:BuildPriceSearches(query)
			self.lastQueries[row_idx] = searches[1].query
			local priceButton = context.controls["priceButton"..context.row_idx]
			self.tradeQueryRequests:SearchAll(self.pbRealm, self.pbLeague, searches, function(items, found, errMsg)
				priceButton.label = "Price Item"
				local selectedSlot = getSelectedSlot()
				self:ShowRowResults(context.row_idx, items, selectedSlot and selectedSlot.slotName, function(tradeItems)
					self:NormaliseResultQuality(tradeItems)
					return self:ApplyAugmentBehaviour(tradeItems, context.slotTbl.slotName)
				end)
				local notice = context.controls.pbNotice
				if not items[1] then
					self:AppendNotice(notice, colorCodes.NEGATIVE .. (errMsg or "No Matching Results Found") .. " on trade.")
					errMsg = nil
				end
				self:AppendNotice(notice, formatSearchSummary(searches, found))
				self:AppendNotice(notice, planNote)
				self:AppendNotice(notice, errMsg and colorCodes.NEGATIVE .. errMsg)
			end, {
				onSearch = function(index)
					priceButton.label = #searches > 1 and s_format("Searching %d/%d...", index, #searches) or "Searching..."
				end,
				callbackQueryId = function(queryId)
					local url = self.tradeQueryRequests:buildUrl(self.hostName .. "trade2/search", self.pbRealm, self.pbLeague, queryId)
					controls["uri"..context.row_idx]:SetText(url, true)
				end,
			})
		end
		local context = {
			slotTbl = slotTbl,
			controls = controls,
			row_idx = row_idx,
			-- lets Query Options show which searches a max price turns into
			pricePlan = function(maxExalted) return self:GetExactPricePlan(maxExalted) end,
		}
		self.tradeQueryGenerator:RequestQuery(activeSlot, context, self.statSortSelectionList, requestQueryHandler)
	end)
	controls["bestButton"..row_idx].shown = function() return not self.resultTbl[row_idx] end
	controls["bestButton"..row_idx].enabled = function() return self.pbLeague end
	controls["bestButton"..row_idx].tooltipText = [[Creates a weighted search to find the highest Stat Value items for this slot.
Note that even if you are authenticated, you can click this button again to show the search link.
If you have additional requirements that the trade tool doesn't cover (e.g. Adorned Magic jewels),
you can add them, copy the link here, and press "Price Item" to evaluate the items.]]
	controls["bestButton" .. row_idx].onHover = function()
		local button = controls["bestButton" .. row_idx]

		local x, y = button:GetPos()
		local buttonWidth, _ = button:GetSize()

		local nodeId = slotTbl.nodeId

		if not nodeId then return end

		local boxSize = 250
		-- anchor bottom to top of button
		local viewerY = y - boxSize - 4
		local viewerX = x - boxSize / 2 + buttonWidth / 2
		itemSlotHelper.DrawViewer(self.itemsTab, nodeId, viewerX, viewerY, boxSize, boxSize)
	end
	local pbURL
	controls["uri" .. row_idx] = new("EditControl"):EditControl({ "TOPLEFT", controls["bestButton" .. row_idx], "TOPRIGHT" }, { 8, 0, 514, row_height }, nil, nil, "^%C\t\n", nil, function(buf)
		local subpath = buf:match(self.hostName .. "trade2/search/(.+)$") or ""
		local paths = {}
		for path in subpath:gmatch("[^/]+") do
			table.insert(paths, path)
		end
		controls["uri"..row_idx].validURL = #paths == 2 or #paths == 3
		if controls["uri"..row_idx].validURL then
			pbURL = buf
		elseif buf == "" then
			pbURL = ""
		end
		if not activeSlotRef and slotTbl.nodeId then
			self.itemsTab.activeItemSet[slotTbl.nodeId] = { pbURL = "" }
			activeSlotRef = self.itemsTab.activeItemSet[slotTbl.nodeId]
		end
	end, nil)
	controls["uri"..row_idx]:SetPlaceholder("Paste trade URL here...")
	if pbURL and pbURL ~= "" then
		controls["uri"..row_idx]:SetText(pbURL, true)
	end
	controls["uri"..row_idx].tooltipFunc = function(tooltip)
		tooltip:Clear()
		if controls["uri"..row_idx].buf:find('^'..self.hostName..'trade2/search/') ~= nil then
			tooltip:AddLine(16, "Control + click to open in web-browser")
		end
	end
	controls["priceButton" .. row_idx] = new("ButtonControl"):ButtonControl({ "TOPLEFT", controls["uri" .. row_idx], "TOPRIGHT" }, { 8, 0, 100, row_height }, "Price Item",
		function()
			controls["priceButton"..row_idx].label = "Searching..."
			self.tradeQueryRequests:SearchWithURL(controls["uri"..row_idx].buf, function(items, errMsg, query)
				if errMsg then
					self:SetNotice(controls.pbNotice, "Error: " .. errMsg)
				else
					self:SetNotice(controls.pbNotice, "")
					self.lastQueries[row_idx] = query
					local selectedSlot = getSelectedSlot()
					self:ShowRowResults(row_idx, items, selectedSlot and selectedSlot.slotName)
				end
				controls["priceButton"..row_idx].label = "Price Item"
			end)
		end)
	controls["priceButton"..row_idx].enabled = function()
		local isAuthorized = main.api.authToken ~= nil
		local validURL = controls["uri"..row_idx].validURL
		local isSearching = controls["priceButton"..row_idx].label == "Searching..."
		local selectedJewelSlot = slotTbl.selectedJewelNodeId and self.itemsTab.sockets[slotTbl.selectedJewelNodeId]
		local hasRequiredJewelSlot = not slotTbl.unique or selectedJewelSlot and not selectedJewelSlot.inactive
		return isAuthorized and validURL and not isSearching and hasRequiredJewelSlot
	end
	controls["priceButton"..row_idx].tooltipFunc = function(tooltip)
		tooltip:Clear()
		if not main.api.authToken then
			tooltip:AddLine(16, "You must log in to use the search feature")
		elseif not controls["uri"..row_idx].validURL then
			tooltip:AddLine(16, "Enter a valid trade URL")
		elseif slotTbl.unique and (not slotTbl.selectedJewelNodeId or not self.itemsTab.sockets[slotTbl.selectedJewelNodeId] or self.itemsTab.sockets[slotTbl.selectedJewelNodeId].inactive) then
			tooltip:AddLine(16, "Requires an active Jewel Socket")
		end
	end
	local clampItemIndex = function(index)
		return m_min(m_max(index or 1, 1), self.sortedResultTbl[row_idx] and #self.sortedResultTbl[row_idx] or 1)
	end
	controls["changeButton" .. row_idx] = new("ButtonControl"):ButtonControl({ "LEFT", controls["name" .. row_idx], "LEFT" }, { 165 + 8, 0, 80, row_height }, "<< Search", function()
		self:ResetResultRow(row_idx)
	end)
	controls["changeButton"..row_idx].shown = function() return self.resultTbl[row_idx] end
	controls["resultDropdown" .. row_idx] = new("DropDownControl"):DropDownControl({ "TOPLEFT", controls["changeButton" .. row_idx], "TOPRIGHT" }, { 8, 0, 351, row_height }, {}, function(index)
		self.itemIndexTbl[row_idx] = self.sortedResultTbl[row_idx][index].index
		self:SetFetchResultReturn(row_idx, self.itemIndexTbl[row_idx])
	end)
	controls["resultDropdown"..row_idx].enableDroppedWidth = true
	controls["resultDropdown"..row_idx].maxDroppedWidth = 600
	self:UpdateDropdownList(row_idx)
	controls["resultDropdown"..row_idx].tooltipFunc = function(tooltip, dropdown_mode, dropdown_index, dropdown_display_string)
		local sortedRow = self.sortedResultTbl[row_idx]
		if not sortedRow or not sortedRow[dropdown_index] then
			return
		end
		local pb_index = sortedRow[dropdown_index].index
		local result = self.resultTbl[row_idx] and self.resultTbl[row_idx][pb_index]
		if not result then
			return
		end
		local item = new("Item"):Item(result.item_string)
		tooltip:Clear()
		local tooltipSlot = slotTbl.selectedJewelNodeId and self.itemsTab.sockets[slotTbl.selectedJewelNodeId] or activeSlot
		self.itemsTab:AddItemTooltip(tooltip, item, tooltipSlot)
		tooltip:AddSeparator(10)
		local eval = result.evaluation
		if eval and eval[1] and eval[1].statDetails then
			local scorePercent = self:GetResultScorePercent(eval[1])
			local scoreColor = scorePercent and scorePercent >= 0 and colorCodes.POSITIVE or colorCodes.NEGATIVE
			tooltip:AddLine(16, "^7Score Breakdown:")
			for _, detail in ipairs(eval[1].statDetails) do
				local color = detail.percentChange >= 0 and colorCodes.POSITIVE or colorCodes.NEGATIVE
				tooltip:AddLine(16, s_format("  %s%s: %+.1f%%^7 (weight: %.2f)", color, detail.label, detail.percentChange, detail.weightMult))
			end
			if scorePercent then
				tooltip:AddLine(16, s_format("  %sOverall: %+.1f%%", scoreColor, scorePercent))
			end
			tooltip:AddSeparator(10)
		end
		if result.owned then
			tooltip:AddLine(16, "^7Price: free (already in your build)")
			return
		end
		tooltip:AddLine(16, string.format("^7Price: %s %s", result.amount, result.currency))
	end
	controls["importButton" .. row_idx] = new("ButtonControl"):ButtonControl({ "TOPLEFT", controls["resultDropdown" .. row_idx], "TOPRIGHT" }, { 8, 0, 100, row_height }, function()
		local result = self:GetSelectedResult(row_idx)
		return result and result.owned and "Equip Item" or "Import Item"
	end, function()
		local result = self:GetSelectedResult(row_idx)
		-- already in the build: equip it rather than adding a duplicate
		local item = result.owned and self.itemsTab.items[result.itemId]
		if not item then
			self.itemsTab:CreateDisplayItemFromRaw(result.item_string)
			item = self.itemsTab.displayItem
			-- pass "true" to not auto equip it as we will have our own logic
			self.itemsTab:AddDisplayItem(true)
		end
		-- Autoequip it
		local jewelNodeId = slotTbl.nodeId or slotTbl.selectedJewelNodeId
		local slot = jewelNodeId and self.itemsTab.sockets[jewelNodeId] or self.itemsTab.slots[slotTbl.slotName]
		if slot and (jewelNodeId or slotTbl.slotName == slot.label) and slot:IsShown() and self.itemsTab:IsItemValidForSlot(item, slot.slotName) then
			slot:SetSelItemId(item.id)
			self.itemsTab:PopulateSlots()
			self.itemsTab:AddUndoState()
			self.itemsTab.build.buildFlag = true
		end
	end)
	controls["importButton"..row_idx].tooltipFunc = function(tooltip)
		tooltip:Clear()
		local result = self:GetSelectedResult(row_idx)
		local item_string = result and result.item_string
		if item_string then
			-- TODO: item parsing bug caught here.
			-- item.baseName is nil and throws error in the following AddItemTooltip func
			-- if the item is unidentified
			local item = new("Item"):Item(item_string)
			local tooltipSlot = slotTbl.selectedJewelNodeId and self.itemsTab.sockets[slotTbl.selectedJewelNodeId] or activeSlot
			self.itemsTab:AddItemTooltip(tooltip, item, tooltipSlot, true)
		end
	end
	controls["importButton"..row_idx].enabled = function()
		local result = self:GetSelectedResult(row_idx)
		return result and result.item_string ~= nil
	end
	-- Whisper so we can copy to clipboard
	controls["whisperButton" .. row_idx] = new("ButtonControl"):ButtonControl({ "TOPLEFT", controls["importButton" .. row_idx], "TOPRIGHT" }, { 8, 0, 155, row_height }, function()
			local itemResult = self:GetSelectedResult(row_idx)

			if not itemResult then return "" end
			if itemResult.owned then return "In your build" end

			local price = self.totalPrice[row_idx] and
				self.totalPrice[row_idx].amount .. " " .. self.totalPrice[row_idx].currency

			-- we also check the price type so we can prefer instant buyout over
			-- whisper
			if itemResult.whisper and (itemResult.priceType ~= "~b/o") then
				return price and "Whisper for " .. price or "Whisper"
			else
				return price and "Search for " .. price or "Search"
			end

		end, function()
			local itemResult = self:GetSelectedResult(row_idx)
			if  itemResult.whisper and (itemResult.priceType ~= "~b/o") then
				Copy(itemResult.whisper)
			else
				local exactQuery = dkjson.decode(self.lastQueries[row_idx])
				-- use trade sum to get the specific item. both min and max
				-- weight on site uses floats but only shows integer in the api
				-- e.g. weight of 172.3 shows up as 172 in the api
				if exactQuery.query.stats[1].type == "weight" then
					exactQuery.query.stats[1].value = { min = floor(itemResult.weight, 1) - 1, max = round(itemResult.weight, 1) + 1 }
				end
				-- also apply trader name. this should make false positives
				-- extremely unlikely. this doesn't seem to take up a filter slot
				exactQuery.query.filters = exactQuery.query.filters or { }
				exactQuery.query.filters.trade_filters = exactQuery.query.filters.trade_filters or { filters = { } }
				exactQuery.query.filters.trade_filters.filters = exactQuery.query.filters.trade_filters.filters or { }
				exactQuery.query.filters.trade_filters.filters.account = { input = itemResult.trader }

				local exactQueryStr = dkjson.encode(exactQuery.query)

				local encodedUrl = s_format("https://www.pathofexile.com/trade2/search/%s/%s", self.pbLeague, tradeHelpers.B64GzipEncode(exactQueryStr))

				Copy(encodedUrl)
				OpenURL(encodedUrl)
			end
		end)

	controls["whisperButton" .. row_idx].tooltipFunc = function(tooltip)
		tooltip:Clear()
		tooltip.center = true
		local itemResult = self:GetSelectedResult(row_idx)
		if not itemResult then
			return
		end
		local text = itemResult.owned and "This item is already in your build, use Equip Item" or
			itemResult.whisper and "Copies the item purchase whisper to the clipboard" or
			"Opens the search page to show the item"
		tooltip:AddLine(16, text)
	end
	-- there is nobody to buy an owned item from
	controls["whisperButton" .. row_idx].enabled = function()
		local itemResult = self:GetSelectedResult(row_idx)
		return itemResult and not itemResult.owned
	end
end

-- Method to update the Total Price string sum of all items
function TradeQueryClass:GetTotalPriceString()
	local text = ""
	-- sum up prices
	local prices = { }
	for _, entry in pairs(self.totalPrice) do
		if prices[entry.currency] then
			prices[entry.currency] = prices[entry.currency] + entry.amount
		else
			prices[entry.currency] = entry.amount
		end
	end

	-- try to sort by the value of each currency, i.e. 1 mirror > 9999 div, 1 chaos > 123 ex
	-- if currency data isn't available, just sort by currency name
	local currencies = {}
	for currency, _ in pairs(prices) do
		table.insert(currencies, currency)
	end
	local currencyMap = self.currencyExchange:GetLeagueRates(self.pbRealm, self.pbLeague) or {}
	table.sort(currencies, function(a, b)
		if currencyMap[a] and currencyMap[b] then
			return currencyMap[a] > currencyMap[b]
		else
			return a > b
		end
	end)
	for _, currency in ipairs(currencies) do
		local value = prices[currency]
		text = text .. tostring(value) .. " " .. currency .. ", "
	end
	if text ~= "" then
		text = text:sub(1, -3)
	end
	return text
end

-- Method to update realms and leagues
function TradeQueryClass:UpdateRealms()
	local function setRealmDropList()
		self.realmDropList = {}
		for realm, _ in pairs(self.realmIds) do
			t_insert(self.realmDropList, realm)
		end
		self.controls.realm:SetList(self.realmDropList)
		-- invalidate selIndex to trigger select function call in the SetSel
		-- DropDownControl doesn't check if the inner list has changed so selecting the first item doesn't count as an update after list refresh
		self.controls.realm.selIndex = nil
		self.controls.realm:SetSel(self.pbRealmIndex)
	end

	-- use trade leagues api to get trade leagues including private leagues is valid.
	for _, realmId in pairs (self.realmIds) do
		self.tradeQueryRequests:FetchLeagues(realmId, function(leagues, errMsg)
			if errMsg then
				self:SetNotice(self.controls.pbNotice, "Using Fallback Error while fetching league list: "..errMsg)
			end
			self.allLeagues = {}
			for _, league in ipairs(leagues) do
				if not self.allLeagues[realmId] then self.allLeagues[realmId] = {} end
				t_insert(self.allLeagues[realmId], league)
			end
			setRealmDropList()

		end)
	end

	-- perform a generic search to make sure the authorization is valid.
	self.tradeQueryRequests:PerformSearch("poe2", "Standard", [[{"query":{"status":{"option":"online"},"stats":[{"type":"and","filters":[]}]},"sort":{"price":"asc"}}]], function(response, errMsg)
		if errMsg then
			-- a 403 here likely means that the user has an outdated scope
			if errMsg == "Response code: 403" then
				main.api:ResetDetails()
				errMsg = errMsg.."\nPlease re-authenticate"
			end
			self:SetNotice(self.controls.pbNotice, "Error: " .. tostring(errMsg))
		end
	end)
end
