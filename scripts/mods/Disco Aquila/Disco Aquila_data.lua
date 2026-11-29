local mod = get_mod("Disco Aquila")

local TrackOptions = mod:io_dofile("Disco Aquila/scripts/mods/Disco Aquila/modules/TrackOptions")

mod.track_options = TrackOptions

local tracks = TrackOptions.list_tracks()

TrackOptions.tracks = tracks
TrackOptions.migrate(tracks)

local widgets = {
	{
		setting_id = "da_play_once",
		type = "checkbox",
		tooltip = "da_play_desc",
		default_value = false,
	},
	{
		setting_id = "da_mute_drone",
		type = "checkbox",
		default_value = false,
	},
	{
		setting_id = "da_suppress_game_music",
		type = "checkbox",
		tooltip = "da_suppress_game_music_desc",
		default_value = false,
	},
	{
		setting_id = "da_stealth_mode",
		type = "checkbox",
		default_value = false,
	},
	{
		setting_id = "da_remove_filter",
		type = "checkbox",
		default_value = false,
	},
	{
		setting_id = "da_print_song",
		type = "checkbox",
		default_value = false,
	},
	{
		setting_id = "da_apply_master_volume",
		type = "checkbox",
		default_value = false,
		sub_widgets = {
			{
				setting_id = "da_master_volume",
				type = "numeric",
				default_value = TrackOptions.DEFAULT_VOLUME,
				range = { 1, 100 },
				decimals_number = 0,
			},
		},
	},
}

widgets[#widgets + 1] = {
	setting_id = "da_debug",
	type = "checkbox",
	tooltip = "da_debug_desc",
	default_value = false,
}

if get_mod("Astropath") then
	widgets[#widgets + 1] = {
		setting_id = "da_share_hear_others",
		type = "checkbox",
		tooltip = "da_share_hear_others_desc",
		default_value = true,
	}
	widgets[#widgets + 1] = {
		setting_id = "da_share_max_download_mb",
		type = "numeric",
		tooltip = "da_share_max_download_mb_desc",
		default_value = TrackOptions.DEFAULT_DOWNLOAD_MB,
		range = { TrackOptions.MIN_DOWNLOAD_MB, TrackOptions.MAX_DOWNLOAD_MB },
		decimals_number = 0,
	}
	widgets[#widgets + 1] = {
		setting_id = "da_share_announce",
		type = "checkbox",
		tooltip = "da_share_announce_desc",
		default_value = true,
	}
end

if #tracks > 0 then
	widgets[#widgets + 1] = TrackOptions.build_widgets(tracks)
	widgets[#widgets + 1] = {
		setting_id = "da_preview_track",
		type = "button",
		title = "da_preview_track",
		button_text = "da_preview_track_button",
		button_trigger = "pressed",
		function_name = "preview_selected_track",
	}
else
	widgets[#widgets + 1] = {
		setting_id = "da_no_tracks",
		type = "button",
		title = "da_no_tracks",
		button_text = "da_no_tracks_button",
		button_trigger = "pressed",
		function_name = "report_no_tracks",
	}
end

return {
	name = "Disco Aquila",
	description = mod:localize("mod_description"),
	is_togglable = true,
	allow_rehooking = true,
	options = {
		widgets = widgets,
	},
}
