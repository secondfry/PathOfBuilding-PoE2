describe("CurrencyRates", function()
	local currencyRates = require("Classes.CurrencyRates")
	local DIVINE = "Metadata/Items/Currency/CurrencyModValues"
	local CHAOS = "Metadata/Items/Currency/CurrencyRerollRare"
	local EXALT = "Metadata/Items/Currency/CurrencyAddModToRare"
	local ALCH = "Metadata/Items/Currency/CurrencyUpgradeToRare"
	local shortById = { [DIVINE] = "divine", [CHAOS] = "chaos", [EXALT] = "exalted", [ALCH] = "alch" }

	local function rates(markets)
		for _, market in ipairs(markets) do
			market.league = market.league or "Standard"
		end
		return currencyRates.ComputeRates(markets, shortById).Standard
	end

	describe("ShortNamesById", function()
		it("maps exchange ids to trade ids through display names, skipping separators", function()
			local static = { result = { { entries = {
				{ id = "sep", text = "" },
				{ id = "chaos", text = "Chaos Orb" },
				{ id = "not-currency", text = "Some Fragment" },
			} } } }

			local result = currencyRates.ShortNamesById(static, { [CHAOS] = "Chaos Orb" })

			assert.are.same({ [CHAOS] = "chaos" }, result)
		end)
	end)

	describe("ComputeRates", function()
		it("prices by traded volume, not by the most extreme trade", function()
			local result = rates({ {
				market_pair = { CHAOS, DIVINE },
				-- one odd 1:1 trade, while ~26 chaos per divine actually traded
				lowest_ratio = { [CHAOS] = 1, [DIVINE] = 1 },
				volume_traded = { [CHAOS] = 2600, [DIVINE] = 100 },
			} })

			assert.are.equal(100 / 2600, result.chaos)
		end)

		it("values currencies traded only against exalted", function()
			local result = rates({
				{ market_pair = { EXALT, DIVINE }, volume_traded = { [EXALT] = 1000, [DIVINE] = 20 } },
				{ market_pair = { ALCH, EXALT }, volume_traded = { [ALCH] = 300, [EXALT] = 300 } },
			})

			assert.are.equal(0.02, result.exalted)
			assert.are.equal(0.02, result.alch)
		end)

		it("values a hub without a divine market through another hub", function()
			local result = rates({
				{ market_pair = { EXALT, DIVINE }, volume_traded = { [EXALT] = 1000, [DIVINE] = 20 } },
				{ market_pair = { CHAOS, EXALT }, volume_traded = { [CHAOS] = 100, [EXALT] = 200 } },
			})

			assert.are.equal(2 * 0.02, result.chaos)
		end)

		it("uses the most traded market when a currency has several", function()
			local result = rates({
				{ market_pair = { EXALT, DIVINE }, volume_traded = { [EXALT] = 1000, [DIVINE] = 20 } },
				{ market_pair = { CHAOS, DIVINE }, volume_traded = { [CHAOS] = 2500, [DIVINE] = 100 } },
				-- alch: 10 traded against divine, 400 against exalted -> exalted market wins
				{ market_pair = { ALCH, DIVINE }, volume_traded = { [ALCH] = 10, [DIVINE] = 1 } },
				{ market_pair = { ALCH, EXALT }, volume_traded = { [ALCH] = 400, [EXALT] = 200 } },
			})

			assert.are.equal(0.5 * 0.02, result.alch)
		end)

		it("falls back to the ratio midpoint for markets without volume", function()
			local result = rates({ {
				market_pair = { EXALT, DIVINE },
				lowest_ratio = { [EXALT] = 10, [DIVINE] = 1 },
				highest_ratio = { [EXALT] = 40, [DIVINE] = 1 },
			} })

			assert.are.equal(math.sqrt(1 / 10 * 1 / 40), result.exalted)
		end)

		it("leaves out leagues where nothing could be valued", function()
			local result = currencyRates.ComputeRates({ {
				league = "Standard",
				market_pair = { EXALT, DIVINE },
				lowest_ratio = { [EXALT] = 0, [DIVINE] = 1 },
			} }, shortById)

			assert.is_nil(result.Standard)
		end)
	end)

	describe("SplitBudget", function()
		-- divines per unit: 50 exalted per divine, chaos 2.5 ex, alch 1 ex, regal 0.6 ex, chance 4 ex
		local rates = { divine = 1, exalted = 0.02, chaos = 0.05, alch = 0.02, regal = 0.012, chance = 0.08 }

		it("gives every listing currency its own maximum", function()
			local plan = currencyRates.SplitBudget(rates, 5)

			assert.are.same({
				{ currency = "exalted", max = 5 },
				{ currency = "chaos", max = 2 },
				{ currency = "chance", max = 1 },
				{ currency = "alch", max = 5 },
				{ currency = "regal", max = 8 },
			}, plan)
		end)

		it("includes divine from 0.9 divine, in tenths", function()
			local plan = currencyRates.SplitBudget(rates, 45)

			assert.are.same({ currency = "divine", max = 1 }, plan[2])
			assert.are.same({ currency = "divine", max = 1.3 }, currencyRates.SplitBudget(rates, 64)[2])
		end)

		it("explains when there is nothing to split by", function()
			local plan, reason = currencyRates.SplitBudget({ divine = 1 }, 5)

			assert.is_nil(plan)
			assert.are.equal("no exalted rate", reason)
		end)

		it("formats a plan for display", function()
			assert.are.equal("5 exalted, 1.3 divine", currencyRates.FormatPlan({
				{ currency = "exalted", max = 5 },
				{ currency = "divine", max = 1.3 },
			}))
		end)
	end)
end)
