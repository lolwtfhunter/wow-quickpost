# Quick Post

Hover an item at the Auction House and press a key (default `END`) to post it
immediately - priced automatically from Auctionator's (or Auctioneer's, as a
fallback) last scanned price, undercut by a configurable amount.

## Features

- One keypress posts the hovered item - no dragging it into a sell slot, no
  typing a price.
- Price comes from Auctionator's scanned-price database (falling back to
  Auctioneer's market value if Auctionator has no data), undercut by a
  configurable amount (default 1 copper).
- Stack size is capped automatically using Blizzard's own per-item posting
  limit and Auctionator's configured default quantity per item class, if set.
- Built-in Options panel (`/qp options`) to set the post key, auction
  duration, and undercut amount without editing saved variables by hand.

## Requirements

- [Auctionator](https://www.curseforge.com/wow/addons/auctionator) and/or
  [Auctioneer (Auc-Advanced)](https://www.curseforge.com/wow/addons/auctioneer)
  for price data.

## Commands

- `/qp post` - post whatever item is currently under your cursor.
- `/qp duration <1|2|3>` - set auction duration (12h/24h/48h).
- `/qp undercut <copper>` - set how much to undercut the scanned price by.
- `/qp options` - open the Options panel.
