# The Cut

<p align="center"><img src="images/cover.png" width="800" alt="The Cut"></p>

**Rob everything. Pay Méndez. Every 20 minutes.**

Captain Aldo Méndez, a corrupt cop, owns you now. Every 20 minutes he takes half of everything you have and gives you
a job. Pay him and do the job, or his cops come for you. Get busted or killed and he takes it all.

A story mode mod for [VISE](https://github.com/letilav0/VISE).

## Why The Cut

- **A harder game.** Story mode gets easy once you have money and gear. With Méndez on your back there is always a
  clock, always a cost, and a bust or death really hurts. The richer you get, the more often the police raid your
  safehouse.
- **Money that matters.** Normally your millions just pile up. Here half of it goes every 20 minutes, so every
  robbery counts and you can never sit still.
- **More of the game.** Robbing banks, jewelers, pawn shops and gang hideouts all over the map, and laundering
  through fishing, hunting, racing, the gym, pool, golf and more, keeps you trying things you would otherwise skip.
- **A goal to chase.** Rob all 96 places in one cycle without getting busted or killed to make The Cut.

## How it plays

**Méndez's rounds**

- Every 20 minutes Méndez takes **50%** of everything you have: dirty money first, then cash, then bank. He always
  takes at least $10,000.
- Each round he gives you a **job**: rob one of the 10 places nearest to you. The job is done when that place goes
  on timeout.
- Only missions and the pause map stop his clock.

**His cops**

- If you can't pay, or you missed his job, he calls his cops: the game's own 5-star police. They always know where
  you are, and they aim better every 2 minutes (heat 1 to 4, shown at the top of the screen).
- If you can afford his payment when the timer ends, he takes it by himself.
- To call off his cops, pay him **75%** of everything from the app. A new round and job start.
- Busted or killed outside a mission: Méndez takes everything and the whole cycle starts over.

**Raids**

- Every so often the police raid your safehouse. You get **5 minutes** to get there (marker, route and a circle on the
  map).
- Once you're inside the circle the 5-star police come, and they always know where you are. When they reach you,
  **hold out for 1:30** without leaving the circle (you get 10 seconds to get back in).
- Survive and the raid is over: your stars clear. Too late, or out of the circle too long, and they take
  **everything**: cash, bank and dirty money.
- Raids come after 60 minutes of play, 10 minutes sooner for every $1,000,000 you have (at least every 10 minutes).
  Missions, menus and Méndez's cops stop that clock, and his own clock stops during a raid.

**Dirty money**

- Every piece of loot in your stash bags, carried by you or your partner or in any car's trunk (garages too), becomes
  **dirty money** 30 seconds after you last add to them. You can't sell it to a fence.
- Cash and bank money stays yours.
- Finish an **activity** to launder all of your dirty money into your bank. Each activity launders once per round.
- The 11 activities: fishing, hunting, racing, the gym, pool, kayak, jet ski, bicycle, basketball, golf and mini
  golf. When you've done them all, the list starts over.

**The cycle**

- 96 places to rob: banks, jewelers, pawn shops and gang hideouts.
- A robbed place stays shut until you've robbed them all. Then everything reopens and a new cycle starts.
- A place only counts as robbed when you got loot near it, so drive-bys, fights and robberies by other people don't
  count.
- Cut bank vaults open yourself: [F] at the vault door starts the blowtorch, the alarm goes off 10-30 seconds later,
  and the trolleys inside hold marked cash (18 vaults: 17 banks and a jewelry store).

**The map and the phone**

- Every place is on the pause map under its own **The Cut** filter, grouped by area. Places still to rob have the red
  icon; robbed places have a green one.
- The **The Cut** phone app shows your dirty money (tap it for the activities), Méndez's payment and timer, his job
  (tap it to start or end it as a mission, with the game's marker and route), and every place by type and distance
  (pick one to set your GPS).
- Each story save keeps its own cycle, robberies, money and timer.
- Tap **Developer** at the bottom of the app 10 times to open its test tools (call the cops, start a raid, mark places
  robbed, reset everything and more).

## Install

1. Install [VISE](https://github.com/letilav0/VISE) 1.1.0 or later with its own installer. The Cut needs its Luau
   script plugin.
2. Copy the `scripts` and `plugins` folders into your game folder (the one that contains `vise.ini`) and let them
   merge.
3. Start the game, load your story save, open your phone and tap **The Cut**.

If something doesn't work, open an issue here on GitHub.

## Files

| File | In the game folder | What it does |
| --- | --- | --- |
| `scripts/the_cut_core.luau` | `scripts\` | The mod: rounds, jobs, cops, raids, loot, activities, map |
| `scripts/the_cut.luau` | `scripts\` | The phone app |
| `scripts/the_cut_vault_heist.luau` | `scripts\` | Vault heists (blowtorch, alarm, cash trolleys) |
| `scripts/lib/the_cut_vault_*.luau`, `the_cut_prompt_helpers.luau` | `scripts\lib\` | Vault list, settings and world prompts |
| `scripts/lib/the_cut_places.luau` | `scripts\lib\` | The places to rob |
| `scripts/lib/phone_clone_pool.luau`, `phone_glyphs.luau` | `scripts\lib\` | Phone screen and lettering |
| `scripts/media/*` | `scripts\media\` | Icons, art and font atlas |
| `plugins/cyclelock.asi` | `plugins\` | Keeps robbed places shut, reports robberies |
| `plugins/worldwatch.asi` | `plugins\` | Passes the game's activity and arrest reports to the mod |
| `plugins/fitness_events.asi` | `plugins\` | Reports finished workouts |
| `plugins/loottake.asi` | `plugins\` | Takes loot out of your bags |

The plugin sources are in `src`. Build one with the VISE SDK and MinGW-w64:

```
x86_64-w64-mingw32-g++ -O2 -std=c++17 -shared -static -static-libgcc -static-libstdc++ -I<VISE>/sdk/include src/cyclelock.cpp -o cyclelock.asi
```

## Credits

- [VISE](https://github.com/letilav0/VISE) by letilav0: the mod loader and script runner The Cut is built on.
- [VIPhoneApp](https://github.com/grosskeks/VIPhoneApp) by Grosskeks: the phone handset code and screen allocator
  (CC BY 4.0).
- Ober Driver by armaku: the phone's lettering atlas (MIT), set in the **Inter** typeface (SIL Open Font License 1.1,
  see `scripts/media/Inter-LICENSE.txt`).
- [Merge Da Bags / Hitch Your Stash](https://github.com/NaveeleaL/VItamins) by NaveeleaL: how to read stash bags and
  the worth of each kind of loot (MIT).
- VC Network by boink821-ux: the layout of the game's remove request that `loottake.asi` sends.
- Completionist VI: the lists of places.
- [Vault Heist](https://github.com/Hiro1137/vault-heist) by Hiro1137: the vault heists, built in (MIT, see
  `scripts/media/VaultHeist-LICENSE.txt`).

## License

MIT (see LICENSE). Parts from others keep their own licenses, as listed under Credits.
