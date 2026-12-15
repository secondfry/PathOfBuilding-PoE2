describe("Missing resistance", function()
	before_each(function()
		newBuild()
	end)

	local function outputWith(mods)
		build.configTab.input.customMods = mods
		build.configTab:BuildModList()
		runCallback("OnFrame")
		return build.calcsTab.mainOutput
	end

	it("sums how far each elemental resistance is below its cap", function()
		local output = outputWith("+30% to Fire Resistance\n+500% to Cold Resistance")

		assert.are.equal(output.MissingFireResist + output.MissingColdResist + output.MissingLightningResist, output.MissingElementalResist)
		assert.are.equal(0, output.MissingColdResist)
		assert.is_true(output.MissingFireResist > 0)
	end)

	it("does not count chaos resistance as elemental", function()
		local before = outputWith("").MissingElementalResist
		local after = outputWith("+40% to Chaos Resistance").MissingElementalResist

		assert.are.equal(before, after)
	end)
end)

describe("powerStatList.GetChangeRatio", function()
	local life = { stat = "Life" }
	local origMaxStatIncrease

	before_each(function()
		-- other specs change it without restoring
		origMaxStatIncrease = data.misc.maxStatIncrease
		data.misc.maxStatIncrease = 2
	end)

	after_each(function()
		data.misc.maxStatIncrease = origMaxStatIncrease
	end)
	local missing = { stat = "MissingElementalResist", transform = function(value) return -value end, changeScale = 100 }

	local function ratio(statTable, baseValue, newValue)
		return data.powerStatList.GetChangeRatio({ [statTable.stat] = baseValue }, { [statTable.stat] = newValue }, statTable)
	end

	it("compares by ratio, at most the max stat increase", function()
		assert.are.equal(1.5, ratio(life, 100, 150))
		assert.are.equal(data.misc.maxStatIncrease, ratio(life, 100, 1000))
	end)

	it("scores an improving negative stat above 1", function()
		assert.are.equal(2, ratio(life, -20, 0))
	end)

	it("compares change-scaled stats by absolute change, even from 0", function()
		assert.are.equal(1.4, ratio(missing, 0, 40))
		assert.are.equal(0.8, ratio(missing, 20, 0))
	end)

	it("lets resistance mods matter for a build that is capped now", function()
		local generator = new("TradeQueryGenerator")
		local weights = { { stat = "MissingElementalResist", transform = missing.transform, changeScale = 100, weightMult = 1 } }
		local capped = { MissingElementalResist = 0 }
		-- the search compares against the slot holding a blank item, which loses the current item's resistances
		local blankItem = generator.WeightedRatioOutputs(capped, { MissingElementalResist = 60 }, weights)
		local withResistMod = generator.WeightedRatioOutputs(capped, { MissingElementalResist = 30 }, weights)

		assert.is_true(withResistMod > blankItem)
	end)
end)
