-- Adopt memory units built under the original mod.
--
-- THE PROBLEM. A Factorio mod's `storage` table is keyed to its internal mod name. This fork has a
-- different internal name, so when a player swaps the original for it, every unit already in the world
-- becomes an orphan: the entity survives (identical prototype names) and the items in its visible chest
-- slots survive, but the mod has no record of the unit at all. The result is a dead box with a blank
-- panel, and worse, saving in that state can drop the original mod's data for good.
--
-- THE WAY OUT. The count is not only in the other mod's storage. Both mods publish each unit's total to
-- a hidden constant combinator beside it, so the network can read it - and a combinator is a world
-- entity, not mod data. We can read the signal back out and rebuild `unit_data` from it exactly.
--
-- So the swap needs nothing from the player: no emptying, no packing, no manual steps.
--
-- LIMIT worth knowing: the combinator's value is clamped to 2147483647 when written (a circuit signal is
-- a 32-bit int), so a unit holding more than ~2.1 billion items recovers 2.1 billion. Anything at that
-- scale is reported explicitly rather than quietly rounded.

local shared = require "shared"

local combinator_shift_x = 2.25
local combinator_shift_y = 1.75

local function read_combinator_total(combinator)
	if not (combinator and combinator.valid) then return nil end
	local control = combinator.get_control_behavior()
	if not control then return nil end
	local section = control.get_section(1)
	if not section then return nil end
	local slot = section.get_slot(1)
	if not (slot and slot.value and slot.value.name) then return nil end
	return slot.value.name, slot.value.quality or "normal", slot.min or 0
end

local function adopt_orphaned_units()
	storage.units = storage.units or {}

	local adopted, recovered, without_combinator, clamped = 0, 0, 0, 0

	for _, surface in pairs(game.surfaces) do
		for _, entity in pairs(surface.find_entities_filtered{name = "memory-unit"}) do
			if not storage.units[entity.unit_number] then
				local position = entity.position

				-- Reuse the hidden entities the original left behind rather than stacking new ones on
				-- top of them; only create what is genuinely missing.
				local combinator = surface.find_entity(
					"memory-unit-combinator",
					{position.x + combinator_shift_x, position.y + combinator_shift_y})
				local powersource = surface.find_entity("memory-unit-powersource", position)

				local item, quality, total = read_combinator_total(combinator)

				if not combinator then
					combinator = surface.create_entity{
						name = "memory-unit-combinator",
						position = {position.x + combinator_shift_x, position.y + combinator_shift_y},
						force = entity.force_index,
						quality = entity.quality,
					}
					if combinator then
						combinator.operable = false
						combinator.destructible = false
					end
				end

				if not powersource then
					powersource = surface.create_entity{
						name = "memory-unit-powersource",
						position = position,
						force = entity.force_index,
						quality = entity.quality,
					}
					if powersource then powersource.destructible = false end
				end

				local inventory = entity.get_inventory(defines.inventory.chest)
				local unit_data = {
					entity = entity,
					powersource = powersource,
					combinator = combinator,
					inventory = inventory,
					count = 0,
					quality = "normal",
					lag_id = math.random(0, 3),
				}

				if item and prototypes.item[item] then
					local held = inventory.get_item_count{name = item, quality = quality}
					unit_data.item = item
					unit_data.quality = quality
					unit_data.stack_size = prototypes.item[item].stack_size
					unit_data.comfortable = unit_data.stack_size * #inventory / 2
					-- The combinator carries visible + stored. What belongs in `count` is the remainder
					-- after what is physically sitting in the chest, or it would be counted twice.
					unit_data.count = math.max(0, total - held)
					recovered = recovered + unit_data.count
					if total >= 2147483647 then clamped = clamped + 1 end
				elseif not item then
					without_combinator = without_combinator + 1
				end

				storage.units[entity.unit_number] = unit_data

				-- Draw the alt-mode number and set power draw NOW. The mod's own update loop only
				-- refreshes these when something changes, so without this an adopted unit shows a blank
				-- roof until the first item moves in or out - which reads as "it did not work".
				if unit_data.item then
					shared.update_display_text(unit_data, entity,
						shared.compactify(unit_data.count + inventory.get_item_count{
							name = unit_data.item, quality = unit_data.quality}))
					shared.update_power_usage(unit_data, unit_data.count)
				end

				adopted = adopted + 1
			end
		end
	end

	if adopted > 0 then
		game.print{"memory-unit-continued.adopted", adopted, recovered}
		if without_combinator > 0 then
			game.print{"memory-unit-continued.adopted-no-signal", without_combinator}
		end
		if clamped > 0 then
			game.print{"memory-unit-continued.adopted-clamped", clamped}
		end
	end

	return adopted
end

-- Runs whenever the mod set changes, which includes the load where this fork first appears - exactly the
-- moment the orphans exist. Cheap when there is nothing to do: one entity scan, then nothing.
remote.add_interface("deep-storage-unit-continued", {
	-- Manual re-run if something went wrong and a player would rather retry than reload a backup:
	--   /c remote.call("deep-storage-unit-continued", "adopt_orphaned_units")
	adopt_orphaned_units = adopt_orphaned_units,
})

-- Returned, not registered. control.lua calls this from the on_configuration_changed handler it already
-- has; registering a second handler here would silently replace that one.
return adopt_orphaned_units
