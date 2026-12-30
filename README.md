# The Cut

**Rob everything. Pay Méndez. Every 20 minutes.**

Captain Aldo Méndez, the corrupt cop, owns you now. Every 20 minutes he takes 50% of all your money (cash and bank, at least $10,000). Can't pay? He takes what you have and calls his cops to relentlessly chase you for 10 minutes with 5 stars. Your savings won't last: keep robbing, keep moving.

## The cycle

* 211 places to rob: 108 stick ups, 35 pawn shops & jewelers, 22 banks, 7 payday loans and 39 gang hideouts, all on the map with their own icon and filter row.
* A robbed place stays shut until the cycle ends (the game's own timeouts can't reopen it). Paint & Spray too, after you sell a car there.
* 13 activities to complete (finish them, quitting doesn't count): fishing, hunting, races, selling a car, cardio and strength workouts, pool, kayak, jet ski, bicycle, basketball, golf and mini golf.
* Rob every place and complete every activity: everything reopens and a new cycle starts.

## Buying time

* Each activity adds 20 minutes to Méndez's timer, once per round, so the activities stay in the loop between the robberies.
* Pay early from the app and you keep the time you had left.
* His timer stops during missions and races, with the map open, and while you do an activity that can still add time.

## The Cut phone app

* Méndez's payment card with the countdown, the activity checklist, and every place by distance (pick one to set your GPS).
* Always-on timer at the top of the screen (orange in the last 5 minutes, red while his cops chase you).
* Bank vault doors open by themselves.
* Each story save keeps its own cycle, robberies, activities and timer.

## Install

Requires [VISE](https://github.com/letilav0/VISE) (GTA VI build 1.0.2.1) with its Luau script plugin. Download the ready-to-install zip from gta6-mods.fr, extract it into your game folder (the folder that contains vise.ini) and let `plugins` and `scripts` merge. Start the game, open your phone twice and tap The Cut.

## Source files

| File | In the game folder |
| --- | --- |
| `the_cut_core.luau`, `the_cut.luau`, `the_cut_vaults.luau` | `scripts\` |
| `the_cut_places.luau`, `the_cut_clone_pool.luau` | `scripts\lib\` |
| `the_cut.png`, `cut_art.png` | `scripts\media\` |
| `cyclelock.cpp` | `plugins\cyclelock.asi` |
| `worldwatch.cpp` | `plugins\worldwatch.asi` |
| `fitness_events.cpp` + `fast_run_hooks.hpp` | `plugins\fitness_events.asi` |

Build a plugin with the VISE Developer SDK and MinGW-w64:
`x86_64-w64-mingw32-g++ -O2 -std=c++17 -shared -static -static-libgcc -static-libstdc++ -I<VISE SDK>/sdk/include cyclelock.cpp -o cyclelock.asi`

## Credits

VIPhoneApp by Grosskeks; Completionist VI; The Ultimate Bank Heist Mod; Cooldown Manager; VISE Menu Fast Run engine; gta6-runtime-hashes (data).

## License

MIT (see LICENSE). Parts from others keep their own licenses: VIPhoneApp parts (the handset code in `the_cut.luau`, `the_cut_clone_pool.luau`) are CC BY 4.0; `fast_run_hooks.hpp` is MIT.
