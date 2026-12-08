# AH QuickPost

Four independent features in one addon: quick Auction House posting, quick
mailing of flagged items to an alt, quick-vendoring of flagged items, and a
quiet tooltip hint when something in your bags isn't worth keeping. None of
the four depends on any other, though they do share one thing: **profiles**.
Create a profile in any one of the Options panels (or `/qp`/`/qm`/`/qv`/`/qs
profile switch <name>`) and it's immediately selectable in the others as
well - a single "Main" profile can cover your posting duration/undercut,
your mail recipient, your vendor auto-sell setting, and whether tooltip
suggestions are on, all at once, for this character or any other you
assign it to.

> **Updating from an older version?** This version adds a new shared
> SavedVariable for profiles. A plain `/reload` may not fully pick it up -
> do a full relog (exit to character select, or restart the client) once
> after updating.
>
> **Updating from 2.6 or earlier?** A shared profile's settings (duration/
> undercut, mail recipient, auto-sell) now correctly follow you to every
> character on that profile - previously, switching to a different
> character on the same profile could show that profile's name correctly
> but its settings as blank/default instead of what you'd actually
> configured. Do one full relog per character after updating to pick up
> the fix cleanly.

## AH QuickPost (Auction House)

Hover an item at the Auction House and press a key (default `END`) to post it
immediately - priced automatically, undercut by a configurable amount. Works
standalone - no other addon required.

- One keypress posts the hovered item - no dragging it into a sell slot, no
  typing a price.
- Price comes from Auctionator's scanned-price database if installed, falling
  back to Auctioneer's market value, falling back to AH QuickPost's own live
  Auction House scan if neither is present - undercut by a configurable
  amount (default 1 copper).
- Stack size is capped automatically using Blizzard's own per-item posting
  limit, and Auctionator's configured default quantity per item class if
  Auctionator is installed.
- You can bind a second key to posting in addition to the first (e.g. one key
  on your keyboard and one on a mouse button) - both post the same way.
- Bind on Equip gear/weapons and crafting reagents can each have their own
  duration override (e.g. always the longest duration for BoE gear, always
  the shortest for reagents) instead of the general duration - set to
  "Default" to fall back to the general duration again.
- Built-in Options panel (`/qp options`) with on-screen descriptions and
  tooltips for every setting - set the post key(s), auction duration (and
  its BoE/reagent overrides), and undercut amount without editing saved
  variables by hand.
- **Profiles**: duration/undercut settings live in a named profile instead of
  directly on a character - the same profile list (and the same active
  profile per character) shared with AH QuickMail and AH QuickVendor's
  panels too. A dropdown at the top of the panel lists every profile - pick
  one to switch this character to it instantly (no reload needed). Buttons
  next to it create, rename, or delete profiles, mark one default for
  brand-new characters, and assign the selected profile to any character
  by name - even one you aren't logged into right now - so one profile can
  cover several characters without visiting each of them. Characters
  sharing a profile share its settings live: change the duration on one
  and every character on that profile sees the change immediately.
- **Save Settings** button at the bottom of the panel: everything above
  already saves the instant you set it, but this gives an explicit,
  visible confirmation (and force-commits anything still sitting in a text
  box you haven't tabbed out of) - the same button exists in all three
  panels.

Requirements: none. [Auctionator](https://www.curseforge.com/wow/addons/auctionator)
and/or [Auctioneer (Auc-Advanced)](https://www.curseforge.com/wow/addons/auctioneer)
are used for pricing if installed, but AH QuickPost scans the Auction House
itself otherwise.

### Commands

- `/qp post` - post whatever item is currently under your cursor.
- `/qp duration <1|2|3>` - set the general auction duration.
- `/qp durationboe <1|2|3|default>` - set (or clear) the BoE gear/weapon duration override.
- `/qp durationreagent <1|2|3|default>` - set (or clear) the reagent duration override.
- `/qp undercut <copper>` - set how much to undercut the scanned price by.
- `/qp profile` or `/qp profile list` - show the current profile, all profiles, the default, and every character's assignment.
- `/qp profile switch <name>` - switch this character to a profile (creating it if new).
- `/qp profile delete` - delete the current profile (refuses if it's the only one).
- `/qp profile default` - mark the current profile as the default for brand-new characters.
- `/qp profile assign <CharName[-Realm]> <ProfileName>` - put any character (even one not logged in) onto a profile.
- `/qp profile repair` - print profile diagnostics and force every feature to re-sync its settings/flags for the active profile (safe to run anytime; useful if something looks out of sync).
- `/qp options` - open the Options panel.

`/ahqp` and `/quickpost` also work as aliases for `/qp`.

## AH QuickMail (mailing items to an alt)

Flag items anywhere - while out gathering, looting a dungeon, wherever - then
at any mailbox, attach all of them to outgoing mail in one click and send
them off to whichever alt you use as a bank or auction character.

- Hover any item and press a key (default `HOME`) to flag or unflag it for
  mailing. Works anywhere, not just at a mailbox. Flags are stored by item
  ID (not bag slot), so they survive inventory shuffling and cover
  anything you pick up later too. **Flags belong to the profile, not the
  character** - every character on that profile sees and shares the exact
  same flagged list, and it's never auto-wiped by a reload or an update.
- **An item can be flagged for mail or for vendoring, never both at once -
  whichever you flag it for most recently wins**, automatically clearing
  the other. Flagging something for mail while it's already flagged to
  vendor (or vice versa) just moves it over, no need to unflag it first.
- Flagged items get a small gold dot in the bottom-right corner of their bag
  slot (best-effort - works on Blizzard's default bag buttons and any bag
  addon that still reuses Blizzard's button code/mixins) plus a bold,
  boxed "Flagged for Mail" tooltip line (gold), which works regardless of
  bag addon since there's no way to hook a fully custom bag UI's icon
  drawing. AH QuickVendor's flag (below) uses a different corner and color,
  so an item flagged for both shows both dots at once without overlapping -
  though since flagging is now exclusive, you'll only ever see one in
  practice.
- **Flagged Items list** in the Options panel: every item currently
  flagged for this profile, shown with its icon and name (not just a bare
  item ID), each with its own Remove button. Add an item without it being
  in your bags - shift-click it into the box (or paste its link, or type
  its item ID) and click Add. **Clear All Flags** now asks for
  confirmation first, since it affects every character on the profile.
- Opening the Send Mail tab at a mailbox shows a small "AH QuickMail" panel
  next to it with a live flagged-item count and a **Fill Mail** button, which
  attaches flagged items to the message - one stack per attachment slot,
  starting from the first empty slot so it won't overwrite anything you
  attached by hand.
- Set a default recipient in the Options panel (under AH QuickPost > Mail) -
  it has the same name autocomplete as Blizzard's own Send Mail recipient
  box. It auto-fills the recipient box whenever that box is empty - when the
  Send Mail tab opens, and again each time you press Fill Mail, so sending
  several messages to the same person in a row (once you run out of
  attachment slots) doesn't need retyping the name each time. Typing over it
  at the mailbox for a one-off recipient doesn't change your saved default.
- **Profiles**: the default recipient lives in a named profile - the same
  shared profile list as AH QuickPost's and AH QuickVendor's panels, so
  switching to "Main" here also means you're on "Main" everywhere else. A
  dropdown picks which profile this character uses, with buttons to
  create, rename, delete, mark one default, or assign the selected
  profile to any character by name, so e.g. all your gathering alts can
  share one "Mail to Bank" profile without setting the recipient on each
  one individually.
- If you have more flagged items than fit in one message, Fill Mail attaches
  as many as it can and tells you how many are left over. Send that message,
  open a new one to the same recipient, and press Fill Mail again to pick up
  where it left off - repeat until everything's sent.

### Commands

- `/qm fill` - same as the Fill Mail button (must be at the Send Mail tab).
- `/qm clear` - clear all mail flags for the current profile (no confirmation - use the Options panel's Clear All Flags button for that).
- `/qm flagged` - print how many items are currently flagged (and their item IDs).
- `/qm debug` - print which bags get scanned and exactly what Fill Mail finds right now.
- `/qm profile` or `/qm profile list` - show the current profile, all profiles, the default, and every character's assignment.
- `/qm profile switch <name>` - switch this character to a profile (creating it if new).
- `/qm profile delete` - delete the current profile (refuses if it's the only one).
- `/qm profile default` - mark the current profile as the default for brand-new characters.
- `/qm profile assign <CharName[-Realm]> <ProfileName>` - put any character (even one not logged in) onto a profile.
- `/qm profile repair` - same diagnostics/re-sync as `/qp profile repair` (shared across all three features either way).
- `/qm options` - open the Options panel.

`/ahqm` also works as an alias for `/qm`.

## AH QuickVendor (auto-selling junk to a vendor)

Flag items anywhere - soulbound junk you can't mail, or anything else you've
decided isn't worth mailing or auctioning - then sell them all to a vendor
automatically the moment you open one, or on demand.

- Hover any item and press a key (default `DELETE`) to flag or unflag it for
  vendoring. Works anywhere, not just at a vendor. Flags are stored by item
  ID (not bag slot), same as AH QuickMail's flags. **Flags belong to the
  profile, not the character** - every character on that profile sees and
  shares the exact same flagged list, and it's never auto-wiped by a
  reload or an update.
- **An item can be flagged for mail or for vendoring, never both at once -
  whichever you flag it for most recently wins**, automatically clearing
  the other (see AH QuickMail above).
- Flagged items get a small red dot in the bottom-left corner of their bag
  slot (same best-effort/compatibility caveats as AH QuickMail's gold dot)
  plus a bold, boxed "Flagged for Vendor" tooltip line (orange) - a
  different corner and color from AH QuickMail's flag, so it's visually
  obvious which flag applies to an item at a glance.
- **Flagged Items list** in the Options panel: every item currently
  flagged for this profile, shown with its icon and name (not just a bare
  item ID), each with its own Remove button. Add an item without it being
  in your bags - shift-click it into the box (or paste its link, or type
  its item ID) and click Add. **Clear All Flags** now asks for
  confirmation first, since it affects every character on the profile.
- **Auto-sell**: on by default. The instant you open any vendor, every
  flagged item sells automatically - no extra click needed. Turn it off in
  the Options panel (or `/qv autosell off`) if you'd rather trigger selling
  yourself.
- Opening a vendor also shows a small "AH QuickVendor" panel next to it with
  a live flagged-item count and a **Sell Flagged Items** button, for
  whenever auto-sell is off, or you flagged something new while the vendor
  window was already open.
- **Profiles**: the auto-sell setting lives in a named profile - the same
  shared profile list as AH QuickPost's and AH QuickMail's panels. A
  dropdown picks which profile this character uses, with buttons to
  create, rename, delete, mark one default, or assign the selected
  profile to any character by name.

### Commands

- `/qv sell` - same as the Sell Flagged Items button (must be at a vendor).
- `/qv clear` - clear all vendor flags for the current profile (no confirmation - use the Options panel's Clear All Flags button for that).
- `/qv flagged` - print how many items are currently flagged (and their item IDs).
- `/qv debug` - print which bags get scanned and exactly what Sell Flagged finds right now.
- `/qv autosell on|off` - turn auto-sell-on-vendor-open on or off.
- `/qv profile` or `/qv profile list` - show the current profile, all profiles, the default, and every character's assignment.
- `/qv profile switch <name>` - switch this character to a profile (creating it if new).
- `/qv profile delete` - delete the current profile (refuses if it's the only one).
- `/qv profile default` - mark the current profile as the default for brand-new characters.
- `/qv profile assign <CharName[-Realm]> <ProfileName>` - put any character (even one not logged in) onto a profile.
- `/qv profile repair` - same diagnostics/re-sync as `/qp profile repair` (shared across all three features either way).
- `/qv options` - open the Options panel.

`/ahqv` also works as an alias for `/qv`.

## AH QuickSuggest (is this worth keeping?)

A quiet hint on items sitting in your own bags that probably aren't worth
keeping - never a vendor's stock, an Auction House listing, or anyone
else's gear, only items you actually own right now.

- Hover anything in your bags that isn't already flagged for mail/vendor
  (if it's already flagged, you'll see that instead - see AH QuickMail/AH
  QuickVendor above). If it qualifies (see below), a bold, boxed tooltip
  note appears under an "AH QuickPost" title, so it's unmistakable whose
  note it is even next to other addons' own tooltip additions (a price
  scanner's own suggestion, Forever Leveling BiS's own box, etc.) - same
  boxed treatment as AH QuickMail's/QuickVendor's own flagged lines, so
  all of AH QuickPost's own tooltip notes read as one consistent family:
  - **Soulbound** items show "Suggestion: Vendor it" (and your AH
    QuickVendor flag key, if one's bound), plus the vendor sell price
    itself - they can't be posted to the Auction House anyway, so there's
    nothing to compare it against.
  - **Unbound/sellable** items show "Suggestion: Auction House" instead -
    it's worth more there than at a vendor. If Auctionator, Auctioneer, or
    AH QuickPost's own live price scan already has price data for that
    item, a second line shows exactly how much more (or less) it's worth
    there vs. vendoring it, e.g. "vs. Vendor: +2g 15s 40c" in green (worth
    more at auction) or red (worth less). No data yet for that item? The
    line just doesn't show - never a guessed or fake number.
- **Equippable gear**: only suggested if it's not a useful upgrade over
  what's in the matching slot(s). "Useful upgrade" is a heuristic, not a
  guarantee: item level, plus a stat comparison weighted toward whichever
  of Intellect vs. Strength/Agility your *own currently equipped gear*
  already favors (no class/spec lookup - it reads your actual itemization
  instead, which works for hybrid classes too), plus a check that the
  item's armor material actually matches what you wear. It deliberately
  leaves a margin for close calls/sidegrades rather than flagging them -
  always worth a second look before selling something valuable, especially
  a trinket/proc effect the stat math can't see.
- **Everything else** (trade goods, consumables, junk, tabards, bags,
  etc.): no "upgrade" concept applies, so it's suggested whenever it's
  sellable and not already flagged. Quest items are always excluded.
- Purely informational - it never flags or sells anything itself. You
  still use AH QuickMail's/QuickVendor's own flag keys, or AH QuickPost's
  post key at the Auction House, to actually act on it.
- An item already flagged for mail or vendor doesn't get a suggestion too
  - it's already been decided.
- **Ignore an item's suggestions**: hover any item and press the ignore
  key (default `INSERT`) to stop getting suggestions for that specific
  item - handy for something you're keeping on purpose but isn't worth
  excluding forever. Press the same key again (or remove it from the
  Ignored Items list in Options) to see suggestions for it again anytime.
- **Profiles**: the on/off toggle, ignore key, and ignored items list all
  live in a named profile - the same shared profile list as the other
  three panels.

### Commands

- `/qs on` / `/qs off` - turn tooltip suggestions on or off for the current profile.
- `/qs options` - open the Options panel.

`/ahqs` also works as an alias for `/qs`.
