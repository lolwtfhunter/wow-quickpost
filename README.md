# AH QuickPost

Two independent features in one addon: quick Auction House posting, and
quick mailing of flagged items to an alt. Neither depends on the other.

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
  directly on a character. Create as many profiles as you want, switch this
  character between them instantly (no reload needed), and mark one as the
  default for brand-new characters. One profile can cover several
  characters - assign it to any character by name right from the Options
  panel, even one you aren't logged into right now, or just switch each
  character to the same profile name while playing it. Characters sharing a
  profile share its settings live: change the duration on one and every
  character on that profile sees the change immediately.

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
- `/qp options` - open the Options panel.

`/ahqp` and `/quickpost` also work as aliases for `/qp`.

## AH QuickMail (mailing items to an alt)

Flag items anywhere - while out gathering, looting a dungeon, wherever - then
at any mailbox, attach all of them to outgoing mail in one click and send
them off to whichever alt you use as a bank or auction character.

- Hover any item and press a key (default `HOME`) to flag or unflag it for
  mailing. Works anywhere, not just at a mailbox. Flags are per-character,
  stored by item ID (not bag slot), so they survive inventory shuffling and
  cover anything you pick up later too - and they persist across sessions
  until you unflag them.
- Flagged items get a small gold dot on their bag slot (best-effort - works
  on Blizzard's default bag buttons and any bag addon that still reuses
  Blizzard's button code/mixins) plus a "Flagged for Mail" tooltip line,
  which works regardless of bag addon since there's no way to hook a fully
  custom bag UI's icon drawing.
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
- **Profiles**: the default recipient lives in a named profile (its own
  independent system from AH QuickPost's profiles above - same idea, no
  shared data). Switch, create, delete, and assign profiles to any
  character from this same Options panel, so e.g. all your gathering alts
  can share one "Mail to Bank" profile without setting the recipient on
  each one individually.
- If you have more flagged items than fit in one message, Fill Mail attaches
  as many as it can and tells you how many are left over. Send that message,
  open a new one to the same recipient, and press Fill Mail again to pick up
  where it left off - repeat until everything's sent.

### Commands

- `/qm fill` - same as the Fill Mail button (must be at the Send Mail tab).
- `/qm clear` - clear all mail flags on this character.
- `/qm flagged` - print how many items are currently flagged (and their item IDs).
- `/qm debug` - print which bags get scanned and exactly what Fill Mail finds right now.
- `/qm profile` or `/qm profile list` - show the current profile, all profiles, the default, and every character's assignment.
- `/qm profile switch <name>` - switch this character to a profile (creating it if new).
- `/qm profile delete` - delete the current profile (refuses if it's the only one).
- `/qm profile default` - mark the current profile as the default for brand-new characters.
- `/qm profile assign <CharName[-Realm]> <ProfileName>` - put any character (even one not logged in) onto a profile.
- `/qm options` - open the Options panel.

`/ahqm` also works as an alias for `/qm`.
