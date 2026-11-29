local mod = get_mod("Disco Aquila")
local InputUtils = require("scripts/managers/input/input_utils")

local localizations = {
	mod_description = {
		en = "Disco Aquila will bring music and light to the darkness of Tertium",
	},
  da_lights_rainbow = {
    en = "Random rainbow",
  },
  da_lights_fixed = {
    en = "Fixed colours",
  },
  da_preview_track = {
    en = "Preview",
  },
  da_preview_track_button = {
    en = "Play / stop sample",
  },
  da_no_tracks_button = {
    en = "Show reason",
  },
  da_no_tracks = {
    en = "No tracks found. Add audio files to mods/Disco Aquila/audio/",
  },
  da_play_once = {
    en = "Play only one song at a time",    
  },
  da_play_desc = {
    en = "Will only play one song no matter how many drones are active"
    },
  da_select_song = {
    en = "Select song to edit"
  },
  da_song_settings = {
    en = "Song Settings"
    },
  da_song_volume = {
    en = "Volume"
  },
  da_apply_master_volume = {
    en = "Use Master Volume control"
  },
  da_master_volume = {
    en = "Master Volume"
  },
  da_print_song = {
    en = "Print song name to chat window",
    },
  da_song_bpm = {
    en = "BPM"
  },
  da_remove_filter = {
    en = "Remove echo filter from broadcast"
    },
  SelectAudio = {
    en = "Select Audio"
  },
  da_random_lights = {
    en = "Random Rainbow Lighting"
  },
  da_random_light_desc = {
    en = "turning this on will ignore the below colour choice"
    },
  da_light_one = {
    en = "Colour of Light One"
  },
  da_light_two = {
    en = "Colour of Light Two"
  },
  da_mute_drone = {
    en = "Mute the propaganda"
  },
  da_stealth_mode = {
    en = "Run with no lights"
    },
  da_suppress_game_music = {
    en = "Silence in-game music while active"
  },
  da_suppress_game_music_desc = {
    en = "Mutes the game's own music (not other sound) while a drone disco is running, then restores it"
  },
  da_share_hear_others = {
    en = "Play other players' tracks",
  },
  da_share_hear_others_desc = {
    en = "When another player deploys a Nuncio-Aquila, play the track, BPM and light colours that player's Disco Aquila picked. Requires Astropath.",
  },
  da_share_max_download_mb = {
    en = "Maximum download size (MB)",
  },
  da_share_max_download_mb_desc = {
    en = "Tracks from other players larger than this are not downloaded. Their drones keep that player's lights and BPM and play one of your tracks instead. Tracks you already have play at any size.",
  },
  da_share_announce = {
    en = "Share my track",
  },
  da_share_announce_desc = {
    en = "Announce the track picked for your next Nuncio-Aquila, with its BPM and light colours, to other players with Astropath, and send the track to players who do not have it.",
  },
  da_debug = {
    en = "Debug messages",
  },
  da_debug_desc = {
    en = "Show messages in chat about track sharing and about what each Nuncio-Aquila plays. The messages are also written to the log.",
  },
  Brasso = {
    en = "Brasso"
  },
  Caramelldansen = {
    en = "Caramelldansen"
  },
  FettyWapJBL = {
    en = "Fetty WAP JBL Speaker"
  },
  RAMRANCH = {
    en = "RAM RANCH"
  },
  SeriousSam = {
    en = "Serious Sam"
  },
  SoundOfDaPolice = {
    en = "Sound Of Da Police"
  },
  Kirby = {
    en = "Kirby Dream Land Theme"
  },
  DisposalUnitImperiumMix = {
    en = "Disposal Unit Imperium Mix"
  },
  LightoftheImperium = {
    en = "Light of the Imperium"
  },
  GangnamStyle = {
    en = "Gangnam Style"
  },
}
local string = string
local string_split = string.split
local string_sub = string.sub
local string_format = string.format
local string_trim = string.trim
local string_upper = string.upper
local ipairs = ipairs
local inputUtils = InputUtils
local inputUtils_apply_color_to_input_text = inputUtils.apply_color_to_input_text

local function readable(text)
    local readable_string = ""
    local tokens = string_split(text, "_")
    for i, token in ipairs(tokens) do
        local first_letter = string_sub(token, 1, 1)
        token = string_format("%s%s", string_upper(first_letter), string_sub(token, 2))
        readable_string = string_trim(string_format("%s %s", readable_string, token))
    end

    return readable_string
end

local color_names = Color.list
for i, color_name in ipairs(color_names) do
    local color_values = Color[color_name](255, true)
    local text = inputUtils_apply_color_to_input_text(readable(color_name), color_values)
    localizations[color_name] = {
        en = text
    }
end

return localizations