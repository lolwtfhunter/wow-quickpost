# AH QuickPost

Hover an item at the Auction House and press a key (default `END`) to post it
immediately - priced automatically, undercut by a configurable amount. Works
standalone - no other addon required.

## Features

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
- Built-in Options panel (`/qp options`) with on-screen descriptions and
  tooltips for every setting - set the post key(s), auction duration, and
  undercut amount without editing saved variables by hand.

## Requirements

None. [Auctionator](https://www.curseforge.com/wow/addons/auctionator) and/or
[Auctioneer (Auc-Advanced)](https://www.curseforge.com/wow/addons/auctioneer)
are used for pricing if installed, but AH QuickPost scans the Auction House
itself otherwise.

## Commands

- `/qp post` - post whatever item is currently under your cursor.
- `/qp duration <1|2|3>` - set auction duration (12h/24h/48h).
- `/qp undercut <copper>` - set how much to undercut the scanned price by.
- `/qp options` - open the Options panel.

`/ahqp` and `/quickpost` also work as aliases for `/qp`.
