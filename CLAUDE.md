# AH QuickPost - project notes

WoW addon with four independent features: AH QuickPost (Auction House
posting, plus the Flagged for Auction window), AH QuickMail (flag items
anywhere, quick-mail them to an alt), AH QuickVendor (flag items anywhere,
auto-sell them to a vendor), and AH QuickSuggest (tooltip hints on items
that probably aren't worth keeping). See README.md for what the addon
actually does. This file is operational notes for working on the repo
itself, not user-facing documentation.

## CurseForge release process

**Use the GitHub Action, not the website's manual upload - the manual
upload on authors.curseforge.com does not work for this project.** While
the project status shows "New", dragging/selecting a file on
`authors.curseforge.com/#/projects/1841502/files` does not upload anything
(no error, no progress, nothing happens). This was confirmed in testing -
don't spend time retrying it or assuming it's a one-off fluke.

What does work: `.github/workflows/curseforge-release.yml`, triggered by
pushing a version tag, hits CurseForge's documented Upload API directly
(`https://wow.curseforge.com/api/projects/{id}/upload-file`) and has
succeeded every time it's been tried.

To release a new version:
1. Bump `## Version:` in `AHQuickPost.toc`.
2. Commit and push to `master` as normal.
3. `git tag vX.Y && git push origin vX.Y` - this alone triggers the release.

Key facts the workflow depends on:
- CurseForge project ID: `1841502`.
- CurseForge game-version ID: `17053` - this is CurseForge's entry for
  client version `1.60.1` / interface `16001`, i.e. this client's "Forever"
  flavor. Found via `GET https://wow.curseforge.com/api/game/versions` with
  the project's own API token, filtered to the entry whose `apiVersion`
  matches the `.toc`'s `## Interface` value. If the `.toc` interface
  version ever changes, re-check this ID the same way rather than assuming
  it's unchanged.
- Auth: a repository secret named `CURSEFORGE_API_TOKEN` (Settings >
  Secrets and variables > Actions), a personal API token from
  `https://authors.curseforge.com/account/api-tokens`. Not present anywhere
  in this repo or its history - if it's ever missing/revoked, a new one
  needs to be generated and added as that same secret name.
- The packaging step must copy every `.lua`/`.xml` file the `.toc` lists -
  it's been caught missing a just-added file twice already (`AHQuickMail.lua`,
  then `AHQuickVendor.lua`). Keep it in sync with the `.toc`'s file list
  every time a new source file is added (`AHQuickShared.lua` was added
  proactively, but this is a recurring mistake otherwise) - double-check
  it explicitly.
- **There is no API to delete or archive an old file** - confirmed by
  reading CurseForge's own Upload API docs
  (`authors.curseforge.com/docs/api`, redirects to a support article)
  directly: the only documented operations are `upload-file`, `update-file`
  (can only change an existing file's changelog/releaseType/displayName,
  not remove or archive it), game dependencies/versions, and Maven/
  localization endpoints. Nothing else. Each release leaves the previous
  version's file sitting in the Files list under "Under Review"/
  "Processing" indefinitely - this is expected, not a bug, and isn't worth
  re-investigating. Old files are deleted manually in the web UI
  (`authors.curseforge.com` > this project > Files) as needed; don't
  attempt to automate it in the release workflow.
- **The per-file changelog is built from full commit messages (subject +
  body), not just subjects** - this project's own commit bodies already
  explain the "why" behind each change in real detail, so the workflow's
  "Build changelog" step reuses them verbatim (`git log --pretty=format:"##
  %s%n%n%b"` since the previous tag, with the `Co-Authored-By:` trailer
  stripped) rather than reducing each release to a bare list of one-line
  titles. `changelogType` is `"markdown"` (not `"text"`) so the `##`
  headings actually render as headings on the CurseForge file page. This
  means: **write real, informative commit messages** (as already practiced
  throughout this project) - they are now directly user-facing release
  notes, not just internal history.
- **There is no API to update the CurseForge project's own description/
  About page** - confirmed by the same Upload API docs reading above; the
  documented endpoints only ever touch a FILE's own metadata (changelog,
  display name, release type) or project-level game-version/dependency/
  localization settings, never the project's own markdown description.
  Keeping that page current has to be done by hand in
  `authors.curseforge.com`'s project settings editor (a different part of
  the site than the broken file-upload button above - this part does
  work). `README.md` is the source of truth for what to put there - when
  asked to refresh the CurseForge description, start from README.md's
  current content rather than drafting something new from scratch, and
  keep README.md itself up to date as features change so the two don't
  drift apart.
- **The description editor's content format is controlled by a dropdown
  reading "Markdown" or "WYSIWYG", next to the toolbar - it is NOT an
  HTML field, even though it also has a WYSIWYG rich-text mode.** Pasting
  HTML in (in either mode) renders broken garbage - literal
  `rel="noopener noreferrer"` text, escaped `</a\>` fragments, etc. -
  confirmed by trying it. Write plain Markdown (`#`/`##` headings,
  `**bold**`, `- ` bullets, `[text](url)` links, backtick code spans) and
  paste it in while the dropdown reads **Markdown**, then flip to
  **WYSIWYG** to preview it rendered correctly before Save. The `</>` icon
  next to that dropdown is a snippet search/insert tool, not a source/HTML
  view toggle - don't use it for this.

## SavedVariables / settings persistence

- Settings convention (see the comment at the top of each `.lua` file):
  only ever initialize a field with `db.x = db.x or default`, never a blind
  overwrite. This has always been followed correctly - the actual
  persistence bugs hit so far were elsewhere:
  - `## SavedVariables: A, B` (comma-separated on one line) likely isn't
    parsed correctly on this client's TOC parser - each SavedVariables
    name needs its own `## SavedVariables:` line.
  - Adding `HookScript` (not `SetScript`) for any script type a Blizzard
    template (e.g. `AutoCompleteEditBoxTemplate`) might already use
    internally - `SetScript` silently replaces the template's own handler.
- **Any change to `## SavedVariables`/`## SavedVariablesPerCharacter`
  declarations in the `.toc` needs a full exit-to-character-select-or-
  desktop relog to take effect - `/reload` is not enough.** Mention this
  explicitly whenever such a change ships, since it's easy to forget and
  looks identical to a real persistence bug otherwise.

## Local dev/test setup (this machine)

- Dev repo: `C:\Users\hunter\Documents\WowAddons\AHQuickPost`
- Installed copy the test client actually loads:
  `C:\Program Files (x86)\World of Warcraft\_forever_\Interface\AddOns\AHQuickPost\`
  - Not symlinked - after editing files in the dev repo, copy the changed
    files into the installed folder before testing in-game, and commit the
    same changes to the dev repo.
- Client flavor: "Forever" (private/custom server), product code `wowf`,
  version 1.60.1, build 71139, interface 16001. Several addon behaviors
  (price rounding, auction duration labels, game-version ID above) are
  specific to this flavor - see `IsForeverFlavor()` in `AHQuickPost.lua`.

## Profiles (shared identity, per-module settings)

Profile *identity* - which profile exists, which one each character is on,
which one is default, which characters are known - is centralized in
`AHQuickShared.lua`, loaded first (see the `.toc`'s file order; its
functions must exist before AHQuickPost.lua/AHQuickMail.lua/AHQuickVendor.lua
run their own top-level code). This is what lets the same profile ("Main",
say) be selected from all three feature panels at once, which the user
explicitly asked for after the three were first built with fully
independent per-module profile systems.

- `AHQuickProfilesDB` (new SavedVariable) holds `profileNames` (a set of
  every profile name that exists), `charProfile["Name-Realm"] =
  "ProfileName"` (shared across all three modules - assigning it from any
  one module's "Assign to Character" box affects the other two as well),
  `defaultProfile`, and `knownChars`.
- `AHQuickShared.GetActiveProfileName/GetProfileNames/SwitchProfile/
  RenameProfile/DeleteProfile/AssignProfileToCharacter/SetDefaultProfile/
  CharKey` are the only functions the three feature files call on this
  shared identity - calling them is not a dependency on *each other*, only
  on this neutral shared file, so the "AH QuickMail has no dependency on
  AH QuickPost" rule (see each file's header comment) still holds.
- Each feature file still owns its own *settings content* per profile
  name: `rootDB.profiles["Name"] = { duration, undercut, ... }` for
  AHQuickPost, `{ recipient }` for AHQuickMail, `{ autoSell }` for
  AHQuickVendor. `EnsureProfile(name)` in each file creates/defaults that
  module's own sub-table for a given shared profile name on first use -
  this is why switching to a profile name a given module has never seen
  before doesn't error, it just starts that module's settings fresh for
  that name.
- Each module registers one `AHQuickShared.OnProfileChanged(function(event,
  a, b) ... end)` listener (near the top of the file) that keeps its own
  `db` upvalue in sync whenever the shared active profile changes -
  *from any of the three panels or slash commands*, not just its own - and
  calls `RefreshPanel()` (a forward-declared local, assigned to the
  Options panel's `RefreshAll` once that panel is built) so the visible
  controls update too, even if a different feature's panel was the one
  actually open when the user switched profiles.
- The module-local `db` variable is a plain Lua upvalue, declared once
  with `local db = EnsureProfile(...)` and later *reassigned* (not
  re-declared) inside that `OnProfileChanged` listener. Every function
  defined below that point that references `db` sees the switch
  immediately, because Lua upvalues are live references to the variable
  slot, not snapshots - this is what makes switching profiles take effect
  with no `/reload`. If you ever add a new top-level `local db = ...`
  anywhere in any of the three files, you'll break this (it'd shadow the
  upvalue instead of reassigning it) - don't.
- One-time migration (in both `AHQuickShared.lua` and each feature file):
  before this shared system existed, each of the three files tracked its
  own independent `rootDB.charProfile`/`defaultProfile`/`profiles`
  registry. `AHQuickShared.lua` folds every profile name any of them
  already had into the new shared registry, and seeds each character's
  shared assignment from whichever module already had one recorded
  (preferring AH QuickPost's). Each feature file then separately seeds
  *its own* settings for that shared name from its own prior active
  profile's content, if it has none yet under the new shared name - so
  e.g. a user who had "Main" in QuickPost but only ever used QuickMail's
  default profile still keeps their saved recipient, now filed under
  "Main" in QuickMail too, instead of it silently resetting to blank.
  Both migrations are read-only on `AHQuickPostDB`/`AHQuickMailDB`/
  `AHQuickVendorDB`'s *legacy* fields (`charProfile`, `defaultProfile`) -
  those fields are left in place afterward, just unused going forward.
- `AHQuickShared.BuildProfileSection(panel, anchorTo, dropdownName,
  popupPrefix, displayName, settingsDescription)` builds the whole
  Profiles UI section (a Blizzard `UIDropDownMenuTemplate` dropdown via
  `UIDropDownMenu_Initialize`/`_SetText`/`_CreateInfo`/`_AddButton`, plus a
  row of New/Rename/Delete/Make Default/Assign to Character buttons that
  each open a `StaticPopupDialogs` entry) - called once per feature file's
  `BuildOptionsPanel`, each with its own unique `dropdownName` (a global
  frame name) and `popupPrefix` (a `StaticPopupDialogs` key prefix), since
  both namespaces are global and three calls with the same name/prefix
  would collide.
- **This client's popup skin exposes the StaticPopup edit box as
  `self.EditBox` (capitalized), not the lowercase `self.editBox`** that
  `OnShow`/`OnAccept` handlers reference on most clients - confirmed via an
  in-game error (`attempt to index field 'editBox' (a nil value)`) whose
  traceback showed `Blizzard_StaticPopup_Game/GameDialog.lua`, this
  client's revamped popup template. Fixed by `AHQuickShared.GetPopupEditBox(self)`
  (`return self.EditBox or self.editBox`), used everywhere a dialog needs
  its edit box - keep using it in any new dialog.
- Every settings panel also has a "Save Settings" button at the bottom.
  It's not load-bearing - every setting already writes to `db` the instant
  it's set (click, Enter, or tab-away) - it exists only to force-commit
  whatever's still sitting in a text box that hasn't fired its commit event
  yet, and to print an explicit confirmation naming the active profile and
  character. Keep this pattern (and the button) in any new module added
  alongside these three.
- **Adding `AHQuickProfilesDB` as a new SavedVariable needs a full
  exit-to-character-select-or-desktop relog to take effect, same as any
  other `## SavedVariables` change** - mention this whenever this change
  ships (it already has, in the version that introduced shared profiles).

## Default keybinds already in use

Pick an unused key for any new per-item flag/action: `END` (QuickPost's
post key), `HOME` (QuickMail's flag key), `DELETE` (QuickVendor's flag
key). All three are only ever auto-assigned once, the very first time that
binding has never been set (`rootDB.defaultBindSet` guards it per module),
and the player can always rebind them anyway - but a clashing *default*
would silently overwrite one of these on first login for a new module.

## Flagged items (AH QuickMail/QuickVendor): per-profile storage, mutual exclusion, list UI

- **Flags moved from per-character to per-profile storage.** Each profile's
  own sub-table (`rootDB.profiles[name]`) now has a `.flagged` field
  alongside its other settings (`.recipient` for Mail, `.autoSell` for
  Vendor) - `db.flagged` (where `db` is the usual reassigned-on-switch
  upvalue) is the single source of truth everywhere in both files now;
  there is no more standalone `local flagged` variable. This was an
  explicit user requirement: flags must be shared by every character on a
  profile, never auto-wiped by a reload/update, and only ever cleared by
  deliberate user action (with a confirmation prompt in the GUI).
- `AHQuickMailCharDB.flagged`/`AHQuickVendorCharDB.flagged` (the old
  per-character storage) are **legacy and no longer read/written** except
  once, inside each file's `EnsureProfile`, the very first time a given
  profile name gets a `.flagged` field on that module (`if p.flagged ==
  nil then p.flagged = AHQuickXCharDB.flagged end`) - this seeds a brand-
  new profile from this character's own pre-migration flags rather than
  starting it blank, but never re-seeds afterward (so clearing a profile's
  list down to empty stays empty, exactly the "don't auto-wipe, don't
  auto-reintroduce" behavior that was asked for). `AHQuickMailCharDB`/
  `AHQuickVendorCharDB` are still declared in the `.toc` (not removed) -
  purely to avoid triggering another full-relog requirement for a
  SavedVariables change that isn't otherwise needed.
- **Mutual exclusion between mail and vendor flags** (an item can be
  flagged for one or the other, never both - most recent flagging wins)
  lives in `AHQuickShared.lua`'s `RegisterFlagCategory`/`SetItemFlag`/
  `IsItemFlagged`. Each file registers its *currently active profile's*
  flagged table via an **accessor function**, not the table itself -
  `function() return db.flagged end` - specifically because `db` (and
  therefore which table is "the" flagged table) changes identity on every
  profile switch; a captured table reference would go stale the moment the
  user switched profiles. `AHQuickMail_ToggleFlagHoveredKey`/
  `AHQuickVendor_ToggleFlagHoveredKey` and the Options panel's Add/Remove
  controls all go through `AHQuickShared.SetItemFlag(category, itemID,
  value)` now, never a direct table write - this is what makes the
  exclusion automatic no matter which of the two UIs (or keybinds) did the
  flagging. This is the one deliberate point of contact between AH
  QuickMail and AH QuickVendor; neither calls into the other's file
  directly, both only call this neutral shared one.
- **Flagged Items list UI** is `AHQuickShared.BuildFlaggedItemsSection`,
  built once per module's Options panel: shows every flagged item by
  icon+name (via `GetItemInfo`/`C_Item.GetItemInfo`, refreshing
  automatically via the `GET_ITEM_INFO_RECEIVED` event if an item isn't
  cached yet), each with a Remove button, plus an "Add" edit box that
  accepts a shift-clicked/pasted item link or a typed item ID
  (`Shared.GetItemIDFromInput`, built on `GetItemInfoInstant`). Relies on
  the Options panel's own outer Settings-canvas scroll rather than a
  custom scroll frame, so it just grows with the list - no virtualization,
  no cap on item count.
  - **Shift-click-to-insert only works in a chat edit box by default** -
    Blizzard's `ChatEdit_InsertLink` only ever targets
    `ChatEdit_GetActiveWindow()`. `BuildFlaggedItemsSection` works around
    this by globally reassigning `ChatEdit_InsertLink` once (guarded by a
    module-level `chatEditInsertLinkHooked` flag so two calls - one per
    feature file - don't double-hook) to check a registry of "insertable"
    custom edit boxes first, falling back to the original function
    otherwise. Keep using this pattern (register any new such box into
    `insertableEditBoxes`) rather than re-inventing it per box.
- **Clear All Flags now shows a `StaticPopupDialogs` confirmation**
  (`AHQUICKMAIL_CLEAR_FLAGS`/`AHQUICKVENDOR_CLEAR_FLAGS`) naming the count
  and profile before wiping - added because clearing now affects every
  character sharing that profile, not just the one character it used to.
  The `/qm clear`/`/qv clear` slash commands intentionally still wipe
  immediately with no prompt (a deliberate CLI-style exception, not an
  oversight) - only the GUI button prompts.

## "My profile/flagged items are gone" incident (2026-11-30) - recurred twice, still not 100% root-caused

User reported profile and flagged items missing after a reload, shortly
after the per-profile-flagged-storage update shipped - **this recurred a
second time after a full relog**, even after the first round of fixes
below, so treat this as still only partially resolved, not closed.

Investigated by reading the live SavedVariables files directly off disk
(`WTF\Account\<account>\SavedVariables\AHQuickPost.lua` for the account-
wide DBs, `WTF\Account\<account>\<realm-id>\<Character>\SavedVariables\
AHQuickPost.lua` for the per-character legacy flag tables) rather than
guessing - **confirmed nothing was ever actually deleted**, both times:
the old per-character flagged tables and the account-wide profile
assignment (`AHQuickProfilesDB.charProfile`) stayed present and correct
on disk throughout. The symptom is specifically the *active profile*
resolving to "Default" instead of "Main" in a given UI session, while the
real data sits unused in `AHQuickProfilesDB`/the per-module DBs.

Found one concrete, confirmed bug while digging (round 1): `GetRealmName()`
returns an **empty string** (not `nil`) on this server - the old
`CharKey` was `name .. "-" .. (realm or "?")`, and `"" or "?"` stays `""`
in Lua (empty string is truthy), producing a malformed key like
`"Gibraltar-"` with nothing after the dash, visible directly in the saved
file. Fixed in `AHQuickShared.lua`'s `CharKey`/`NonEmpty` to treat `""`
the same as `nil`, with a one-time migration moving any data already
filed under the old malformed key to the corrected one. This fix is
correct and necessary but **was not sufficient by itself** - the second
recurrence happened with this fix already deployed.

Round 1 root cause (confirmed via screenshot of `/qp profile repair`'s
output, not just inferred): `Character key: Gibraltar-?`, `Active
profile: Default`, `All profiles: Default` - this character's session
had a completely empty `AHQuickProfilesDB` in memory, despite the real
"Main" data being intact on disk. `/qp profile switch Main` recreated
"Main" live and pulled legacy settings/flags back in via the normal
`EnsureProfile` migration path. User was told to then do a full relog "to
make sure it sticks" - **it didn't stick**; after that exact relog, the
SavedVariables file on disk still showed the OLD malformed key
(`"Gibraltar-"`, not the fixed `"Gibraltar-?"`) holding "Main", meaning
neither the CharKey migration nor the PLAYER_LOGIN-based repair (as it
was implemented at the time) had actually run/taken effect during that
specific cold login, even though the logic traces through correctly on
paper and the same code demonstrably works when invoked manually via
`/qp profile repair` while already in-world.

**Working theory (not confirmed, no way to verify without live
instrumentation): a cold full login behaves differently from an
already-in-world `/reload` for when `AHQuickProfilesDB` and/or
`UnitName("player")`/`GetRealmName()` actually become reliable** - this
client has independently confirmed quirks around SavedVariables and
addon load order already (see below), so this is consistent with that
pattern rather than a wild guess, but it has not been directly observed
(e.g. via a print at the exact moment of file-load execution).

Round 2 mitigation (defensive, not a confirmed fix): refactored
`AHQuickShared.lua`'s init/migration logic into a reusable
`InitializeOrRepair()` function that always re-fetches the live
`AHQuickProfilesDB` global (rather than trusting a reference grabbed at
file-load time) and redoes both migrations from scratch - idempotent,
safe to call repeatedly. Called once immediately at file load (as
before), and now **a second time at `PLAYER_ENTERING_WORLD`** (later than
`PLAYER_LOGIN`, and later than this file's own first execution) via
`Shared.RepairProfiles()`'s internals and an automatic silent
`repairFrame` listener that unregisters itself after firing once. If this
recurs a *third* time even after this change, the "cold login vs reload"
theory above is probably wrong and the real mechanism needs actual
in-session instrumentation (e.g. a chat print inside `InitializeOrRepair`
itself showing what `AHQuickPostDB`/`AHQuickProfilesDB` actually look
like at that exact moment) rather than another round of defensive
re-tries.

If this recurs, `/qp profile repair`'s printed output (character key,
active profile, all profiles) plus the raw SavedVariables files (same two
paths above) are the fastest way to gather real evidence, instead of
reasoning about load order in the abstract.

### Round 3 (v2.7): the real second bug - each feature file's own `rootDB` was never re-fetched

After round 2 shipped, a live report (switching to a different character,
"Federal Banker") showed **the active profile name resolved correctly
("Main"), but that profile's actual settings - duration/undercut, mail
recipient - came back as defaults**, not what had been configured on
"Main" from another character. This is a *second, separate* bug from
rounds 1-2, not a recurrence of the identity-resolution one - identity
(`AHQuickShared.lua`'s `AHQuickProfilesDB`) was correct; the *content*
(`AHQuickPostDB`/`AHQuickMailDB`/`AHQuickVendorDB`) was not.

Root cause: `AHQuickPost.lua`/`AHQuickMail.lua`/`AHQuickVendor.lua` each
do `local rootDB = AHQuickPostDB` (etc.) exactly **once**, at file-load
time, and `EnsureProfile(name)` - called both at file load and again from
each file's `OnProfileChanged` listener (fired by round 2's
`PLAYER_ENTERING_WORLD` repair pass) - always read/wrote through that
same original `rootDB` reference. `AHQuickShared.lua`'s `db`/
`AHQuickProfilesDB` had already been fixed to always re-fetch the live
global (round 2); these three files' own `rootDB` had the identical
vulnerability and was never given the same fix, so the *name* self-
corrected on the second pass while the *content* stayed stuck on whatever
`rootDB` pointed to at the very first moment the file executed.

Fixed by applying the exact same "always re-fetch the global, never trust
a reference grabbed earlier" pattern to all three files: `EnsureProfile`
now starts with `rootDB = AHQuickPostDB` (etc.) before anything else, and
each `OnProfileChanged` listener does the same re-fetch before touching
`rootDB.profiles` directly (the rename/delete handling runs before
`EnsureProfile` is called, so it needs its own re-fetch too, not just the
one inside `EnsureProfile`).

### Multi-realm support: `CharKey` keeps the realm, but resolves it defensively

A fix drafted mid-session would have dropped the realm suffix from
`CharKey` entirely (keying purely on character name) to sidestep
`GetRealmName()`'s unreliability on this server - **rejected**: the user
has characters across multiple realms, and a name-only key would silently
merge two different characters who happen to share a name. Kept realm in
the key; instead made resolving *this character's own* realm resilient:
`ResolveMyRealmName()` caches the last realm name `GetRealmName()` ever
successfully returned for this exact character, keyed by
`UnitGUID("player")` (the one identifier WoW guarantees is both stable
and realm-specific), and reuses that cached value whenever `GetRealmName()`
has a bad moment later instead of computing a different ("?") key and
losing track of the character. An explicitly-typed name+realm (e.g.
"Assign to Character") bypasses this entirely and is used as-is - the
GUID cache only ever applies to resolving *this session's own* character.

The round 1/2 migration (moving data off the old malformed key) was also
narrowed: it now only moves the two *specific* bad formats this addon's
own earlier versions produced (`"Name-"`, `"Name-?"`), never a wildcard
`"Name-<anything>"` sweep - a wildcard would wrongly merge two genuinely
different characters sharing a name on different realms, which is exactly
the scenario this fix needs to keep working.

**Verified on a live relog**: round 3's `rootDB` re-fetch fix confirmed
working - switching to a different character ("Federal Banker") showed
"Main"'s real settings, not defaults, for every control **except** two
specific text edit boxes (Undercut, Default recipient), which still came
back as defaults and had to be re-typed.

### Round 4 (v2.8): text fields only ever committed on Enter/tab-away/Save

Not a persistence bug at all, in the end - `EnsureProfile`/`RefreshAll`
were already correctly loading and displaying the real saved value. The
actual cause: `undercutBox`/`recipientBox` only wrote their typed value
into `db` on `OnEnterPressed`/`OnEditFocusLost` (or the Save Settings
button). If the user typed a new value and then switched characters
(closing the panel, or a full relog) without ever triggering one of
those three events, **nothing had actually been written to `db` yet** -
so what got saved to disk, and what every other character on that
profile then saw, was silently still the *old* value, while the box
itself kept showing the new one until the panel was closed. Every other
control (duration buttons, autoSell checkbox, dropdowns) already
committed immediately on click/toggle, which is why only these two text
fields showed the symptom.

Fixed by also committing on `OnTextChanged` (every keystroke) for both
boxes - guarded the same way the existing handlers already are
(`undercutBox`: only a valid `n > 0`, never a momentarily-empty/invalid
value; `recipientBox`: no guard, matching its existing no-guard
semantics on blur/Enter, so clearing it to blank remains a valid way to
unset the default). `recipientBox`'s hook uses `HookScript`, matching
the existing `OnEnterPressed`/`OnEditFocusLost` hooks on it (see the
comment where it's created) - it may be built on
`AutoCompleteEditBoxTemplate`, which likely defines its own
`OnTextChanged` for the suggestion dropdown; `SetScript` would silently
replace that instead of running alongside it.

If a future settings control is added that displays a typed, persistent
value (not a one-shot action box like "Add" or a profile-rename popup),
give it the same `OnTextChanged`-commits pattern from the start rather
than relying on Enter/blur/Save alone - this bug class will recur
otherwise.

### Save Settings button pinned to the bottom of the window, not the scrollable content

Previously parented to `panel` (the scrollable content) and anchored
below the last content element, so it scrolled out of view below a long
flagged-items list - not load-bearing for data loss, but confusing since
it visually implied "did my settings actually save" when it just meant
"scroll down more to find the button". `AHQuickShared.CreateScrollableContent`
now also returns a third value, `bottomBar`: a frame fixed to the bottom
of `outerPanel` (outside the scroll frame entirely - the scroll frame's
own bottom anchor is shrunk to leave room for it), and each file's Save
Settings button is parented to `bottomBar` instead of `panel`. Its
`AddHelpText` permanent label line was dropped too (it would've rendered
anchored to a button now living outside the scrollable area it was
parented into) in favor of a plain hover tooltip, matching how a single
self-explanatory button doesn't need a permanent caption the way a
less-obvious setting does.

## Options panel content must be wrapped in a real scroll frame

This client's Options window (the in-world "Game"/"AddOns" tabbed one,
opened via Escape or the minimap, not just the character-select one) does
**not** auto-scroll a Settings canvas category's content the way some
other clients'/versions' Settings systems do - a panel taller than the
visible window just overflows past the window and over the rest of the
screen instead of scrolling. Confirmed via screenshot: our Flagged Items
list (20 rows) spilled out over the game world and overlapped the
window's own Close button, while Attune's panel (same Options window)
showed a proper scrollbar - Attune implements its own scroll frame rather
than relying on any auto-scroll.

Fixed by wrapping every panel's content in a real scroll frame:
- `AHQuickShared.CreateScrollableContent(outerPanel)` creates a
  `UIPanelScrollFrameTemplate` scroll frame + scroll-child content frame
  inside `outerPanel`, and returns `(content, SetContentHeight)`.
- Each file's `BuildOptionsPanel` creates the real registered frame as
  `local outerPanel = CreateFrame("Frame")`, then does `local panel,
  SetContentHeight = AHQuickShared.CreateScrollableContent(outerPanel)` -
  this *shadows* the `panel` name to mean the scrollable content frame,
  so the entire rest of the function (which already parents everything to
  `panel`) needed zero other changes. Only the tail of the function -
  the `Settings.RegisterCanvasLayoutCategory`/`RegisterCanvasLayoutSubcategory`/
  `InterfaceOptions_AddCategory` calls, `outerPanel.name`/`.parent`, and
  `return` - needed switching from `panel` to `outerPanel`, since those
  specifically need the frame Settings actually shows/hides and sizes to
  the category pane, not the (always-sized-by-us) scroll child.
- **`OnShow` must attach to `outerPanel`, not `panel`/content** - this was
  a bug caught and fixed in the same pass. The Settings system calls
  `:Show()`/`:Hide()` on the exact frame it was given at registration
  (`outerPanel`); a descendant two levels down (`content`, inside the
  scroll frame) never gets its own OnShow fired just because an ancestor
  became visible, so `RefreshAll` would silently never run if left on
  `panel`.
- A plain `Frame` doesn't auto-size to its children, so `content`'s height
  has to be set by hand via `SetContentHeight(...)`, generously. All four
  panels now use a single flat `CONTENT_HEIGHT` constant (no dynamic
  recompute) - as of v2.22, the flagged/ignored item list itself lives in
  its own fixed-height nested scroll box (see
  `Shared.BuildFlaggedItemsSection` below), so it no longer affects the
  outer panel's own required height the way it used to. These constants
  are estimates, not measured - if a panel's content still looks clipped
  or has excessive empty scroll space, bump the relevant constant rather
  than re-deriving it from first principles.

## AH QuickSuggest (v2.12-2.26): tooltip upgrade hints, no class/spec API dependency

Fourth module, same architecture as the other three (own `AHQuickSuggestDB`,
own `EnsureProfile`/`OnProfileChanged`, own Options sub-panel under AH
QuickPost's category, own `/qs` slash command) - the only genuinely new
piece is the upgrade heuristic itself, in `AHQuickSuggest.lua`.

- **Scope is deliberately narrow: equippable gear in your own bags only.**
  No junk-quality auto-flagging, no trade goods/consumables - the user
  explicitly chose "gear only" over "gear + obvious junk" when asked.
  Non-bag contexts (vendor stock, AH listings, trade window, inspecting
  someone else) are excluded by construction: the tooltip hook requires
  finding the hovered itemID in `GetBagIndices()` first (`FindOwnedBagSlot`)
  before doing anything else, which also conveniently gives a real bag/slot
  for the per-instance bind check below.
- **No class or spec API is used anywhere in this heuristic - intentional,
  not a shortcut.** `GetSpecialization`/`GetSpecializationInfo`-style APIs
  are MoP+ and this client's actual era/API surface is uncertain (see "Local
  dev/test setup" above - modern `C_AuctionHouse`/`TooltipDataProcessor`
  exist, but that doesn't guarantee spec APIs do). Instead, `GetMyGearProfile()`
  reads the player's *actual currently-equipped gear* to infer both:
  - **Stat focus** (`myFocus`, "int" or "phys"): sums Intellect vs.
    Strength+Agility across every equipped stat-bearing slot via
    `GetItemStats`; whichever total is higher wins. This also correctly
    handles hybrid classes (Paladin/Druid/Shaman/DK) without ever needing
    to know their spec - a Protection Paladin's gear already favors
    Strength, a Holy Paladin's already favors Intellect.
  - **Armor material** (`myArmorType`): the most common real armor
    subclass (Cloth/Leather/Mail/Plate - `REAL_ARMOR_SUBCLASSES`) across
    the 8 "set" armor slots only (not rings/trinkets/cloak/weapons, which
    are often a different or no subclass even when correctly geared).
  - Both are cached (`myGearCacheValid`) and only recomputed on
    `PLAYER_EQUIPMENT_CHANGED`/`PLAYER_ENTERING_WORLD`, not on every
    tooltip hover.
  - If a brand-new character has nothing equipped yet, both come back
    `nil` and every check downstream treats that as "not enough
    information" (permissive - never blocks a suggestion on a false
    negative, but also never fabricates one).
- **Scoring (`ComputeItemScore`)**: item level (via
  `C_Item.GetDetailedItemLevelInfo`, falling back to `GetItemInfo`'s basic
  ilvl) plus a weighted sum of `GetItemStats` keys - primary stat
  (whichever of INT/STR+AGI `myFocus` says) weight 2, secondary combat
  stats (crit/haste/mastery/versatility/resilience/spirit/spell power/
  attack power) weight 1, stamina weight 0.5, armor value weight 0.05.
  These weights are hand-picked, not derived - if suggestions look wrong
  in practice, tune `ComputeItemScore`'s weights or `UPGRADE_MARGIN`
  (currently 0.92, i.e. an item must score below 92% of the equipped
  item's score to count as "not useful") rather than redesigning the
  approach. When `GetItemStats` returns nothing (or doesn't exist on this
  client at all), every weighted term is 0 and the comparison silently
  degrades to item-level-only - this is intentional, not a bug: it's the
  same simpler heuristic depth the user could have chosen instead, arrived
  at automatically whenever the fuller data isn't available, rather than
  needing a separate code path for it.
- **Multi-slot equip locs** (rings, trinkets, one-hand weapons that could
  go main-hand or off-hand) compare the new item against the *worse* of
  the filled candidate slots, since that's the one you'd actually replace.
  An EMPTY candidate slot short-circuits to "useful, no suggestion" - never
  worth comparing, filling an empty slot is always worth it.
- **`EQUIP_LOC_SLOT_NAMES` resolves slot numbers via `GetInventorySlotInfo(name)`**
  (Blizzard's own named-slot API), not hardcoded numeric slot IDs - an
  equip loc whose named slot doesn't exist on some client flavor (e.g. no
  separate ranged slot) just returns no candidate slots and that item type
  is silently skipped, rather than guessing a wrong numeric ID.
- **Soulbound detection uses per-instance `C_Item.IsBound` on the real
  bag/slot ItemLocation, not `GetItemInfo`'s `bindType` field** -
  `bindType` describes the item *type's* binding rule (e.g. "2" = Bind on
  Equip) forever, even for a specific BoE item that's already bound from a
  past equip-then-unequip. Only the per-instance `IsBound` check reflects
  this item's actual current state. Falls back to `bindType == 1` (Bind on
  Pickup only) if `C_Item.IsBound`/`ItemLocation` aren't available - that
  fallback misses an already-bound-via-equip BoE item, documented as a
  known gap rather than silently assumed correct.
- Skips the suggestion entirely if the item is already flagged for mail or
  vendor (`AHQuickShared.IsItemFlagged`) - already decided, no need to
  pile on. This is the one point of contact with the other two modules'
  data, read-only, same pattern as AH QuickMail/QuickVendor's own mutual
  exclusion already uses `AHQuickShared` as the neutral go-between.
- **v2.13: the suggestion is a bordered callout *frame* anchored below
  GameTooltip, not a plain `AddLine`.** v2.12 shipped with a single colored
  `AddLine` (icon + colored text) appended to the tooltip, but in practice
  it got lost whenever another tooltip addon (price scanners, BiS scorers,
  disenchant/vendor-value lines, etc.) stacked a lot of its own plain text
  above it - see the user's screenshot report after v2.12 shipped. Fixed by
  giving it its own small `BackdropTemplate` frame (`suggestFrame` in
  `AHQuickSuggest.lua`), colored per suggestion type (orange/vendor, blue/
  Auction House), anchored `TOPLEFT`/`TOPRIGHT` to GameTooltip's
  `BOTTOMLEFT`/`BOTTOMRIGHT`. Anchoring to the tooltip's *live* bottom edge
  (rather than a fixed line position) is what actually solves the
  "blends in" problem: no matter how many lines any other addon adds above
  ours, this card always ends up as the very last, clearly bordered thing
  on the tooltip. `OnTooltipItem` unconditionally calls
  `HideSuggestCallout()` first thing (every early-return path leaves it
  hidden), and `GameTooltip:HookScript("OnHide", HideSuggestCallout)`
  catches the rest - necessary because moving the mouse across items in a
  bag window doesn't always fire `OnHide` between items, only a fresh
  `OnTooltipSetItem`. Visually inspired by how addons like Forever Leveling
  BiS attach their own bordered box below the tooltip, but this is an
  independent implementation - own frame, own backdrop, own sizing, no
  shared code or technique copied from it.
- **v2.14: added a second, independent suggestion path for non-gear
  items.** The original feature only ever looked at equippable gear
  (`GetCandidateSlotIDs(equipLoc)` returning something) - the user asked
  for a nudge on everything else too (trade goods, consumables, junk,
  tabards, bags, etc.), with the scope question asked explicitly: "any
  sellable non-gear item not already flagged" (the most aggressive of three
  offered options, not just grey junk). `OnTooltipItem` now branches on
  whether `GetCandidateSlotIDs(equipLoc)` found real equip slots: if so,
  the existing upgrade-heuristic path runs unchanged; if not, the new path
  fires whenever `sellPrice > 0` and the item isn't already flagged (the
  flagged-check already happens earlier in the function, shared by both
  paths). One guardrail added regardless of the "aggressive" scope choice:
  items with `itemClassID == QUEST_ITEM_CLASS_ID` are always excluded, even
  if they have a nonzero sell price - it's never correct to suggest
  vendoring/auctioning something that might still be needed for a quest.
  `ShowSuggestCallout` takes a new `isNonGear` parameter purely to pick
  different wording ("soulbound - not flagged yet, vendor it" vs. "not an
  upgrade - soulbound, so vendor it") - same callout frame, same colors,
  same bind-based vendor-vs-AH branching as the gear path.
- **Release workflow note (per the user, after v2.13 shipped): do not tag
  and push a version until the user has tested it in-game and explicitly
  says to ship it.** Deploy to the live client addon folder and commit
  locally as normal, but hold off on `git tag`/`git push` of the tag (which
  triggers the CurseForge release pipeline) until they confirm. This is now
  saved as a cross-session feedback memory too, not just here.
- **v2.15: brief callout text + a small brand icon.** The user asked for
  the suggestion text to be terse (just the action - "Vendor it" or
  "Auction House" - no "not an upgrade"/"not flagged yet" explanation) and
  for a subtle mark showing the card is AH QuickPost's own, since other
  addons attach similar boxes to tooltips. `isNonGear`-based wording
  branching in `ShowSuggestCallout` was removed entirely (both paths now
  produce identical, brief text - there's no longer a reason to
  distinguish them at the text level). Added `brandIcon`, a small (12x12),
  faded (`SetAlpha(0.55)`) texture of the addon's own icon
  (`INV_Misc_PocketWatch_01`, matching the `.toc`'s `## IconTexture`) in
  the card's top-right corner - `calloutText`'s right anchor moved from
  the frame's own right edge to `brandIcon`'s left edge so the brief text
  never runs under it.
- **v2.16: reverted the v2.13-2.15 detached callout frame entirely, back to
  a plain `AddLine` - the frame never actually displayed for the user.**
  Root cause: the frame's visibility was driven by hooking GameTooltip's
  own `OnHide` (to hide our frame when the tooltip closes), but addons that
  do an async price lookup (Auctionator/SimpleAuction/AucAdv - their
  "Market Price"/"Histogram Price"/etc. lines are visible in the user's own
  screenshots, added *after* the tooltip first shows, once their lookup
  resolves) can trigger their own extra Hide/Show cycle on GameTooltip once
  that data arrives. That fires our `OnHide` hook, hiding the frame - and
  it never comes back, because our own `TooltipDataProcessor.AddTooltipPostCall`
  only fires on the tooltip's initial `SetItem`, not on that later re-show.
  A plain `AddLine` is immune to this: it's part of the tooltip's real line
  content from the moment it's added, so it survives any later `Show()`
  cycle - which is exactly why AH QuickMail's/QuickVendor's own "Flagged
  for..." lines, which use the same plain-`AddLine` technique, were never
  affected by this bug. **Lesson for any future tooltip-attachment idea:
  don't build on GameTooltip's `OnHide` as a show/hide signal when other
  installed addons are known to do async tooltip updates - `AddLine` at
  the original postcall time is the only technique confirmed reliable in
  this environment.**
- **v2.16: all three tooltip lines (AH QuickMail's "Flagged for Mail", AH
  QuickVendor's "Flagged for Vendor", AH QuickSuggest's "Vendor it"/
  "Auction House") now share one format, via a new
  `AHQuickShared.FormatTooltipLine(icon, colorHex, text)`** - icon on the
  left, colored text, a small AH QuickPost "brand" icon
  (`INV_Misc_PocketWatch_01`, matching the `.toc`'s own icon) on the
  right, always. This was the user's explicit ask - they want the
  already-flagged lines to look like part of the same family as the
  suggestion line, not three differently-styled addons. AH QuickVendor's
  line was also renamed from "Flagged to Vendor" to "Flagged for Vendor"
  for wording consistency with AH QuickMail's "Flagged for Mail". This is
  the one new point of contact AH QuickMail/QuickVendor have with
  `AHQuickShared` beyond the existing flag-category registry - purely a
  shared formatting helper, no behavioral coupling.
- **v2.17: the lines weren't bold enough - user pointed at Forever
  Leveling BiS's own shaded, bordered tooltip box as the bar to match.**
  `AHQuickShared.FormatTooltipLine` (v2.16's plain colored line) was
  replaced by `AHQuickShared.AddBoxedTooltipLine(tooltip, presetName, icon,
  text)`, which still does a real `AddLine` under the hood (same
  reliability as always - see the v2.13-2.16 writeup above for why that
  matters), but then:
  - Grabs that specific line's FontString via
    `_G[tooltip:GetName().."TextLeft"..idx]` and upsizes it with
    `GameTooltipHeaderText` (the same big bold font Blizzard uses for the
    item's own name) plus a preset text color.
  - Calls `tooltip:Show()` to force a layout pass *after* the font swap,
    so the tooltip's width/height both account for the bigger text (doing
    this before `Show()` was deliberate - swapping the font after layout
    already happened risks clipping).
  - Drops a colored background texture (`tooltip.AHQuickBoxBG`, created
    once and cached on the tooltip itself, not a separate frame) behind
    that line, sized and positioned directly from the FontString's own
    rect (`fs:GetStringHeight()`, `tooltip:GetWidth()`) rather than a
    second independently-anchored region - this is what keeps it
    collision-free with other addons' own tooltip attachments (e.g.
    Forever Leveling BiS's own box, which attaches *below* the tooltip):
    ours lives entirely inside the tooltip's own rect, inside real
    `AddLine` content, so nothing needs to coordinate around it.
  - `BOX_PRESETS` (`mail` gold, `vendor` orange, `auction` blue) is the
    one place the color scheme lives - the color now means the *action*
    (mail/vendor/auction), not which module triggered it, so AH
    QuickVendor's "Flagged for Vendor" and AH QuickSuggest's "Vendor it"
    intentionally share the `vendor` preset.
  - The background texture is shared/cached per-tooltip
    (`tooltip.AHQuickBoxBG`) rather than per-module, which only works
    because flagging is mutually exclusive and a suggestion never fires on
    an already-flagged item - at most one of the three modules ever wants
    to show a box for a given item, so there's no real contention. A
    `HideBoxedTooltipLineByDefault` hook, registered in
    `AHQuickShared.lua` itself (so it runs first, since file load order is
    Shared, Mail, Vendor, Suggest, and `TooltipDataProcessor` fires
    postcalls in registration order), hides any leftover box by default
    before any module's own conditional logic runs - needed so a module
    that has nothing to say about the current item doesn't leave the
    previous item's box visible.
- **v2.18: the box still wasn't clear enough - the user's own screenshot
  showed it sitting unlabeled right next to Auctionator's own green
  "Suggestion: Auction this item" line, with no way to tell whose
  suggestion was whose.** Two changes to `Shared.AddBoxedTooltipLine`:
  - **A fixed "AH QuickPost" title line** (`BRAND_HEADER`, same brand
    color - `BRAND_R/G/B`, a teal matching the existing chat `PREFIX`
    color - regardless of preset) now sits as the first line *inside* the
    box, above the actual message. The box's background texture now spans
    from this header line's top down through the message line's bottom
    (`headerFS:GetTop() - actionFS:GetBottom()`, both real on-screen
    coordinates since both FontStrings are descendants of the same
    `tooltip`) - two real tooltip lines, one shared background, no
    anchor-conflict juggling (a single `TOPLEFT` anchor plus explicit
    `SetSize`, not multiple corner points that could disagree).
  - **AH QuickSuggest's own message text is now prefixed "Suggestion: "**
    (`"Suggestion: Vendor it"`/`"Suggestion: Auction House"`) so it reads
    as a suggestion, distinct from AH QuickMail's/QuickVendor's "Flagged
    for Mail"/"Flagged for Vendor" wording, which stays as-is (confirmed
    with the user - no new "Auction" flag category exists or was wanted;
    posting is still immediate via AH QuickPost's own keybind, never
    flag-based).
- **v2.19: fixed a real bug - the box could leak onto completely unrelated
  tooltips (world map travel-route waypoints, reported by the user with a
  screenshot; the same gap could equally affect a unit/spell/anything-else
  tooltip).** Root cause: `tooltip.AHQuickBoxBG` and its border textures
  are plain regions parented directly to `GameTooltip`, which Blizzard's
  own `ClearLines()` (called before populating *any* new tooltip content,
  not just items) does not know to hide - and since the background was
  anchored *live* to a `GameTooltipTextLeftN` FontString that Blizzard
  reuses across totally different tooltip content, it kept visually
  following that FontString's new position once shown. The previous
  cleanup hook only ran via the item-only `TooltipDataProcessor` postcall,
  so it never fired for a non-item tooltip. Fixed by hooking
  `GameTooltip:HookScript("OnTooltipCleared", HideBoxedTooltipLineByDefault)`
  instead - `OnTooltipCleared` is the event Blizzard fires on every
  `ClearLines()` call, for every tooltip type, and has existed since
  Vanilla, so this is the correct general-purpose hook point rather than
  one that happened to work for items. **Lesson: any custom region/frame
  parented directly to GameTooltip needs its hide-by-default cleanup tied
  to `OnTooltipCleared` (or `OnHide`, for the fully-closed case), never to
  a tooltip-type-specific postcall - the postcall is fine for deciding
  when to *show* something, but it is the wrong signal for *when to stop*
  showing it.**
- **v2.19: also fixed the box looking "muddy"/unpolished** (reported with
  a screenshot) - the v2.17/2.18 background was a flat tint of the preset
  color at low opacity, which read as a smear rather than a clean card.
  Replaced with a neutral, slightly-lighter-than-the-tooltip panel color
  (`BOX_PANEL_R/G/B/A`, same for every preset) plus a thin 1px border in
  the preset's own color on all four edges (`Edge(...)`, four cached
  textures per tooltip - `AHQuickBoxEdgeTop/Bottom/Left/Right`), each
  anchored to the background texture's own corners via two-point
  TOPLEFT/TOPRIGHT- or TOPLEFT/BOTTOMLEFT-style anchors plus an explicit
  `SetWidth`/`SetHeight` for the 1px dimension. `BOX_PRESETS` no longer
  carries separate `bgR/bgG/bgB` fields - just `r/g/b`, now used for both
  the text color and the border color.
- **v2.20: shrank the box further (smaller icons, smaller/non-header font)
  after the user reported it still occasionally overlapping neighboring
  tooltip lines, and asked for the text/icons to be smaller and more
  subtle.** The action line's icon went from 16px to 13px, the header
  line's brand icon from 14px to 11px, and the action text's font changed
  from `GameTooltipHeaderText` (Blizzard's big item-name font) to an
  explicit `actionFS:SetFont("Fonts\\FRIZQT__.TTF", 12, "OUTLINE")` - fixed
  and modest, not tied to whatever size that named font object happens to
  be. A long key hint (e.g. "(CTRL-CAPSLOCK)") at the old bigger size was
  the main driver of the box's height, which is what was causing the
  overlap - shrinking the font shrinks the box's own height calculation
  too, since that's still derived from the actual FontString's rendered
  `GetTop()`/`GetBottom()`, not a fixed constant. Padding was tightened to
  match (`-8, 4` inset instead of `-10, 6`; `+8` instead of `+12` on
  height; width inset `-20` instead of `-16`).
- **v2.20: added a per-item "ignore" toggle** (`AHQuickSuggestDB`'s
  `db.ignored[itemID] = true`), for items the user wants to keep without
  ever getting a vendor/auction nudge about them, but doesn't want to
  permanently exclude - pressing the same key again (or removing it from
  the new "Ignored Items" list in Options) un-ignores it, so the
  suggestion can come back later. This is deliberately a plain boolean
  table on `AHQuickSuggestDB`'s own profile, *not* registered through
  `AHQuickShared.RegisterFlagCategory`/`SetItemFlag` - that registry
  enforces mutual exclusion (flagging for mail clears vendor and vice
  versa), which is the wrong semantics here: ignoring a suggestion has
  nothing to do with whether an item is flagged for mail/vendor, and
  wiring it through that system would have wrongly entangled the two.
  - `OnTooltipItem` checks `db.ignored[itemID]` right after the existing
    already-flagged check, before any gear/non-gear logic runs - same
    short-circuit shape as the flagged check.
  - New keybind `AHQUICKSUGGEST_TOGGLEIGNORE` (default `INSERT`,
    `AHQuickSuggest_ToggleIgnoreHoveredKey()` in `Bindings.xml`), same
    "hover anywhere + press key" pattern and default-bind-once-at-login
    logic (`rootDB.defaultBindSet`) as AH QuickMail's/QuickVendor's own
    toggle-flag keys. This is AH QuickSuggest's first-ever keybind - the
    file header comment's old "no keybind of its own" line was updated.
  - Options panel gained a key-capture control (exact copy of AH
    QuickVendor's own label/button/clear-button/capture-frame pattern) and
    an "Ignored Items" list reusing
    `AHQuickShared.BuildFlaggedItemsSection` directly - that helper only
    needs a `getFlagged`/`setFlag` pair, it was never actually tied to the
    exclusive-flag registry despite living right next to it, so it works
    here with `getFlagged = function() return db.ignored end` and a
    `setFlag` that just sets/clears the table entry. Content height is now
    dynamic (`BASE_CONTENT_HEIGHT + CountIgnored() * FLAGGED_LIST_ROW_HEIGHT`,
    same formula shape as AH QuickVendor's own flagged-list panel) instead
    of the old fixed `420`.
- **v2.21: box still read as oversized - the user's screenshot showed a
  full-tooltip-width banner around a one-line "Suggestion: Auction House"
  message.** `AddBoxedTooltipLine`'s width calculation changed from
  `tooltip:GetWidth() - N` (always full tooltip width) to hugging the
  wider of the header/action line's own rendered text
  (`math.max(headerFS:GetStringWidth(), actionFS:GetStringWidth()) + 34`,
  capped at the tooltip's width) - a narrow box around just its own
  content, not a wide banner, which also means less chance of its edge
  brushing against whatever other addons put on the lines above/below it.
  Icons shrank again (13px action icon to 12px, 11px brand icon to 10px),
  the header line got its own fixed small font
  (`SetFont("Fonts\\FRIZQT__.TTF", 10)`, previously untouched/default
  size), the action font went from 12pt to 11pt, and padding tightened
  further (`-6, 3` inset instead of `-8, 4`; `+6` instead of `+8` on
  height). If this still isn't small/subtle enough, keep turning these
  same knobs rather than redesigning the approach again - it's proven
  reliable (no leaking, no muddiness) across v2.19-2.21, just needs
  continued fine-tuning on the "how big" question.
- **v2.22: Auction House suggestions now show a vendor-vs-auction price
  difference (+/- gold/silver/copper).** `AHQuickPost.lua`'s own
  `GetScannedPrice(link, itemID)` (Auctionator's last-scanned price first,
  Auctioneer's market value next, AH QuickPost's own standalone live AH
  scan last - whichever's available, read-only, no undercut applied) is
  now also exposed as `AHQuickShared.GetMarketPrice`, assigned right after
  `GetScannedPrice`'s own definition in `AHQuickPost.lua` - that file loads
  before `AHQuickSuggest.lua` per the `.toc` order, so by the time
  `AHQuickSuggest.lua` runs, `AHQuickShared.GetMarketPrice` already exists.
  This is the same pattern `RegisterFlagCategory` already uses (a
  later-loading file adding a field onto the already-created
  `AHQuickShared` table at its *own* load time, not `AHQuickShared.lua`'s).
  `AHQuickSuggest.lua`'s new `BuildPriceDiff(link, itemID, vendorPrice)`
  calls it, subtracts the vendor sell price (already read via
  `GetItemInfo`), and formats the result with its own small
  `FormatMoneyAbs` (same shape as `AHQuickPost.lua`'s `FormatMoney`, kept
  as its own per-file copy rather than shared, per this project's
  established convention for utilities this small). No data for an item
  (neither addon installed, nothing scanned/cached yet) just omits the
  diff row entirely rather than showing a wrong or fake number - this is
  deliberately best-effort, not guaranteed. Soulbound items never get a
  diff (there's no Auction House alternative to compare against for them).
  - `AHQuickShared.AddBoxedTooltipLine` gained an optional 5th parameter,
    `diff = { label, text, isGood }`, rendered as a real
    `tooltip:AddDoubleLine(label, text, ...)` row - a left-aligned label
    and a right-aligned value, which is the native Blizzard mechanism for
    a two-column tooltip row (`_G[tooltipName.."TextRight"..idx]` for the
    right column), not a hand-positioned texture. `isGood` picks green
    (auction beats vendor) vs. red (vendor wins) for the value's color.
  - The box's width calculation branches on whether a diff row is present:
    with one, it spans the tooltip's own full width (`tooltip:GetWidth()`
    already grew to fit the double-line's right column by the time this
    runs, since `tooltip:Show()` happens after all three lines are added -
    the box width just tracks that) instead of hugging the header/action
    text's own narrower width like the plain two-line box does. The user
    asked for this explicitly - a label-plus-right-aligned-value row needs
    the extra horizontal room a hugged box doesn't have.
- **v2.22: the flagged/ignored item list itself (AH QuickMail, AH
  QuickVendor, AH QuickSuggest's Options panels) moved into a nested,
  fixed-height scroll box with its own scrollbar** -
  `Shared.BuildFlaggedItemsSection` now builds a `BackdropTemplate` frame
  (`listFrame`, fixed `180px` tall) containing its own `ScrollFrame`
  (`listScroll`/`listContent`), and item rows parent into `listContent`
  instead of directly into the outer options panel. Before this, a long
  list (the user's screenshot showed AH QuickMail with 68 flagged items)
  made the *entire* panel one continuously growing single scroll list -
  reported by the user as something they didn't want. Now the box's own
  height never changes; only `listContent`'s height (the nested scroll
  child) grows/shrinks with item count, clipped to the fixed box via the
  scrollframe. `footerAnchor` (what callers anchor their next UI element,
  e.g. Save Settings, below) is anchored once to `listFrame`'s own bottom
  edge at panel-build time and never needs to move again - which let all
  three callers (`AHQuickMail.lua`, `AHQuickVendor.lua`,
  `AHQuickSuggest.lua`) drop their old
  `BASE_CONTENT_HEIGHT + Count() * FLAGGED_LIST_ROW_HEIGHT` dynamic
  outer-panel height calc entirely, in favor of one flat constant
  (`CONTENT_HEIGHT`) that no longer needs recomputing on every
  flag/ignore change. Row layout changed to fit inside the narrower nested
  box without any piece poking outside the scrollframe's own clip rect:
  the remove button is now anchored to `row.frame`'s own right edge (it
  used to sit outside `row.frame`, anchored to its right), and the item
  name `FontString` is two-point anchored between the icon and the button
  (`SetPoint("LEFT", icon, ...)` + `SetPoint("RIGHT", removeButton, ...)`)
  instead of a fixed `SetWidth`, so it always fits the available gap
  exactly regardless of the exact box width chosen.
- **v2.23: fixed the diff row rendering outside/below the box's own
  border** (reported by the user with two screenshots - the border
  stopped right after the action line, with the "vs. Vendor: ..." row
  hanging unboxed below it). The box height was computed as
  `headerFS:GetTop() - bottomFS:GetBottom()`, where `bottomFS` was the
  diff row's own left FontString (`_G[tooltipName.."TextLeft"..diffIdx]`)
  when a diff was present - that FontString's own `GetBottom()` doesn't
  reliably reflect a `tooltip:AddDoubleLine()` row's real rendered extent
  the way it does for a plain `tooltip:AddLine()` row, which is why the
  two-line (no-diff) boxes always measured fine but every diff-row box
  came up short. Replaced with a height measured as "how much did the
  tooltip's own total height grow from adding just these lines" -
  `tooltip:GetHeight()` read once right before adding anything and again
  right after - which reflects Blizzard's own real final layout
  regardless of which AddLine-family call produced which row, sidestepping
  the per-FontString measurement entirely.
- **v2.23: the box now always spans the tooltip's own full width**, for
  every box including the plain "Flagged for..." ones - previously only
  boxes with a diff row went full-width, while plain two-line boxes still
  hugged their own short content's width (from v2.21). The user asked for
  these to look uniform instead of some narrow and some wide, with two
  screenshots showing a narrow "Flagged for Mail" box sitting oddly next
  to wide diff-carrying suggestion boxes elsewhere - the per-box width
  branch from v2.21 was removed entirely in favor of one unconditional
  `(tooltip:GetWidth() or 200) - 16`.
- **v2.24: the box now renders one frame deferred, after every other
  addon's own same-frame tooltip postcall has finished**, instead of
  synchronously inline from within AH QuickMail/QuickVendor/QuickSuggest's
  own postcall. v2.23's full-width/height fixes still weren't reliable -
  the user's screenshots kept showing a box that fell short of the
  tooltip's real final width, or (for a recipe item) a height that grew to
  swallow unrelated content added afterward - because a box added while
  running in the *middle* of other addons' postcalls has no way to know
  the tooltip's real final size: other addons (Auctionator, recipe/
  profession info, etc.) can still append more lines - sometimes wider,
  sometimes taller - after it runs. The user suggested moving the box to
  the very bottom of the tooltip instead of fighting this, which is
  exactly what deferring accomplishes:
  - `Shared.AddBoxedTooltipLine` is now a thin wrapper: it captures the
    tooltip's current item link, bumps a per-tooltip generation counter
    (`tooltip.AHQuickBoxGen`), and schedules the real work
    (`RenderBoxedTooltipLine`, the old function body) via a new
    `DeferToNextFrame` helper - `C_Timer.After(0, fn)` where available,
    falling back to a throwaway single-shot `OnUpdate` frame otherwise
    (same defensive fallback as `AHQuickPost.lua`'s own `After` wrapper,
    since `C_Timer` isn't guaranteed on every flavor this addon targets).
  - The deferred callback re-checks, when it actually runs: the tooltip is
    still shown, it's still showing the *same* item (`tooltip:GetItem()`
    unchanged - guards against the player having moved on to something
    else in that one-frame gap), and its own captured generation number
    still matches `tooltip.AHQuickBoxGen` (guards against a second,
    fresher call for the same item having superseded this one in the
    meantime, e.g. a second tooltip pass once more item data streams in -
    without this, both would eventually render and the box would double
    up). Only the single latest, freshest call for the current item
    actually draws anything.
  - Net effect: the box reliably ends up last, at the very bottom of the
    tooltip, sized from the tooltip's true final width/height - no more
    guessing mid-build. The one tradeoff is a single frame's (~16ms)
    delay before the box appears after other addons' own content, not
    perceptible in practice.
- **v2.24: vendor suggestions ("Suggestion: Vendor it") now show their own
  value row too** - `Vendor Price: Xg Ys Zc` in neutral white/grey, not
  green/red, since there's no Auction House alternative to compare a
  soulbound item against (requested by the user after noticing the vendor
  suggestion's box looked empty/value-less next to the auction
  suggestion's green/red diff line). `AddBoxedTooltipLine`'s `diff.isGood`
  now accepts `nil` as a third state (neutral color) alongside `true`/
  `false`, used whenever a value is being shown without any comparison
  being made.
- **v2.25: fixed a fast flicker specific to AH QuickPost's own portion of
  the tooltip** (reported by the user right after v2.24 shipped - they
  liked the box's new position/outline/formatting, just not the
  flickering). Root cause: some addons (live price scanners in
  particular) periodically call `GameTooltip:ClearLines()` and fully
  rebuild the *same* tooltip while the player keeps hovering the same
  unchanged item, to refresh their own live-updating numbers -
  `HideBoxedTooltipLineByDefault` (hooked to `OnTooltipCleared`, see
  above) was hiding the box synchronously on *every* one of those
  refreshes, and the one-frame-deferred re-render from v2.24 then brought
  it back - a hide-then-reappear cycle on every refresh, fast enough to
  read as flicker. Fix: `HideBoxedTooltipLineByDefault` now bumps the same
  `tooltip.AHQuickBoxGen` counter `Shared.AddBoxedTooltipLine` uses, and
  defers its own hide by one frame too, instead of hiding immediately. If
  a postcall runs before that deferred hide fires and calls
  `AddBoxedTooltipLine` again for the same still-hovered item (exactly
  what happens on one of these same-item refreshes), it bumps the counter
  again - the deferred hide then sees a stale generation number and skips
  entirely, so the box just updates in place with no visible gap. A
  genuine switch to a different item with nothing to show still leaves
  the generation unchanged by the time the deferred check runs, so it
  correctly hides in that case.
- **v2.26: v2.25's generation-counter handshake between a deferred show
  and a deferred hide didn't fix the flicker - the user reported it got
  *worse*.** Root cause: some addons' live price scanners rebuild the
  tooltip near-continuously (not on some slow ticker) while hovering one
  unchanged item, which meant competing deferred show/hide callbacks
  racing every single frame - inherently unstable no matter how the race
  itself gets refereed, since both sides were reacting to the same noisy
  per-rebuild event. Replaced with a fundamentally different approach:
  - **Showing is now idempotent.** `Shared.AddBoxedTooltipLine` builds a
    signature string from `(link, presetName, icon, text, diff)` and
    compares it against `tooltip.AHQuickBoxSignature`; a repeat call with
    an identical signature while the box is already shown is a guaranteed
    no-op. A tooltip rebuilding 60 times a second while hovering one
    unchanged item just keeps re-confirming the same already-correct box
    instead of tearing it down and rebuilding it every time.
  - **Hiding no longer reacts to `OnTooltipCleared`/rebuilds at all** -
    `hidePoller`, a single `CreateFrame("Frame")` with a throttled
    `OnUpdate` (`HIDE_POLL_INTERVAL = 0.15` seconds, accumulating
    `elapsed` and resetting it each time the interval's crossed), checks
    whether `GameTooltip:IsShown()` and its current item still matches
    `tooltip.AHQuickBoxLink` (the item the visible box belongs to,
    recorded by `AddBoxedTooltipLine`) - only hides once that's no longer
    true. This decouples hide-timing entirely from how often the tooltip
    happens to rebuild underneath it, so there's no longer anything for a
    rapid rebuild cycle to race against.
  - Net effect: the box only ever actually changes (re-added/resized) when
    its content *genuinely* changes, and only ever hides within ~150ms of
    a *genuine* switch away from its item - not once per tooltip rebuild.
- **v2.27: v2.26 didn't fix the flicker either - the user reported it now
  showed a stable blank box instead.** Both bugs traced back to the same
  design mistake: v2.24-2.26 all deferred the box's *entire render -
  content included* - one frame via `C_Timer.After(0, ...)`, specifically
  so the box would always run after every other addon's same-frame
  postcall (needed for correct final width, and to land at the very
  bottom of the tooltip like the user asked). That guarantee is real, but
  it has a cost nothing in v2.24-2.26 accounted for: Blizzard's
  `ClearLines()` wipes our `AddLine`/`AddDoubleLine` rows *immediately,
  synchronously*, and nothing re-added them until a frame later - so on
  every single tooltip rebuild (which some addons' live price scanners
  trigger near-continuously while hovering one unchanged item), our own
  text was genuinely absent for one frame. That recurring one-frame gap
  *was* the flicker. v2.26's idempotent-show then made this worse in a
  different way: once it decided "signature unchanged, nothing to do," it
  stopped re-adding our lines at all on later rebuilds - so our
  background/border stayed anchored to a tooltip FontString that a later
  rebuild was free to repurpose for different (or blank) Blizzard content,
  since nothing ever reclaimed it. A stable-looking but permanently wrong
  box, not a flicker.
  - **Fix: stop deferring the content.** `Shared.AddBoxedTooltipLine` adds
    the header/action/diff lines synchronously again, every single call -
    exactly like v2.17-2.23 did - so there is never a frame where our text
    is missing, same as Blizzard's own tooltip content never flickers on
    refresh either.
  - "Runs last" (needed for correct final width, and the position at the
    very bottom of the tooltip the user asked for) is kept by moving the
    actual render into `GameTooltip:HookScript("OnShow", ...)` instead of
    a next-frame defer, on the theory that Blizzard's `Set*Item` functions
    call `tooltip:Show()` only once every other addon's postcall content
    is already in, so `OnShow` would fire after everything else, same
    frame, no gap. `hidePoller` (the throttled, rebuild-frequency-
    independent hide from v2.25/2.26) is unchanged and still owns hiding.
- **v2.28: v2.27's `OnShow` fix was itself wrong - the user reported the
  box had vanished from tooltips entirely.** `OnShow` only fires on the
  hidden-to-shown transition, not on a same-item content refresh while the
  tooltip stays visible - which is exactly the repeated case a live price
  scanner causes. So the very first refresh wiped our lines via
  `ClearLines()` as always, but this time nothing ever fired again
  afterward to re-add them - `tooltip.AHQuickPendingBox` kept getting set
  by the postcall on every later refresh too, but with nothing left to
  consume it.
  - **Fix: give up on any single-hook "runs last" guarantee.**
    `AddBoxedTooltipLine` now calls `RenderBoxedTooltipLine` directly and
    synchronously, every single call - no hook, no defer at all for the
    content - so it can never go missing regardless of whether anything
    else fires afterward. This does give up a *strict* guarantee of
    running after every other addon's postcall (rare, cosmetic risk:
    another addon's content could still land after ours and be wider).
    That's corrected separately and cheaply: a `C_Timer.After(0, ...)`
    deferred pass runs once per call, touching *only*
    `tooltip.AHQuickBoxBG`'s width (never any line or text) up to the
    tooltip's final width if it grew after our own render - tracked via
    `tooltip.AHQuickBoxWidth`, recorded at render time. Every border edge
    is anchored to the background texture's own corners (`Edge(...)` in
    `RenderBoxedTooltipLine`), so widening just the background
    automatically stretches all four edges with it - no separate edge
    handling needed.
- **v2.29: v2.28 showed the box again, but the user reported its border
  sometimes stretching down over unrelated native tooltip lines (one
  screenshot showed it enclosing a "Vendors for:"/"From ..." item-sources
  block that isn't ours), plus a slight residual flicker.** Root cause:
  `RenderBoxedTooltipLine`'s height math (`heightAfter - heightBefore`,
  both read via `tooltip:GetHeight()`) assumed `GetHeight()` always
  reflects every `AddLine` call made so far - it doesn't. GameTooltip only
  recomputes its real pixel height on a `:Show()` call. If some *other*
  addon's postcall ran earlier in the chain and added lines via `AddLine`
  without itself forcing `:Show()`, that content sits un-measured - a
  backlog - until something finally calls `:Show()`. Since our own code is
  what calls `:Show()` (to finalize our font settings), we were sometimes
  the first to force that layout recompute - meaning `heightBefore`
  (captured before we'd done so) was stale/too-small, and `heightAfter`
  (captured just after our own `:Show()`) jumped by the earlier postcall's
  backlog *as well as* our own 3 lines, inflating `height` well past our
  own content. Since how much backlog happens to be pending varies
  rebuild to rebuild (timing-dependent), the box's computed size wobbled
  too - the "slight flicker."
  - **Fix:** force the same `tooltip:Show()` layout flush *before*
    measuring `heightBefore` too, not only after adding our own lines - so
    any earlier backlog is already accounted for in `heightBefore`, and the
    delta to `heightAfter` only ever reflects our own 3 lines, regardless
    of what any other postcall did or didn't flush on its own.
- **v2.30: the user reported v2.29 still had a slight residual flicker.**
  v2.29's fix was logically correct but added a *second* `tooltip:Show()`
  call per render (one to flush backlog before measuring, one afterward to
  finalize fonts) - a plausible contributor on its own, if whatever tooltip
  skin/addon is in use re-triggers so much as a subtle fade/flash on every
  `:Show()` call, since that's now happening twice as often per rebuild as
  it needs to. Replaced the whole before/after delta technique with one
  that only ever needs a single `:Show()` call and has no backlog
  dependency to begin with: at the moment of that one `:Show()`, our own
  lines are always the last thing in the tooltip (nothing later in the
  postcall chain has run yet, regardless of whether we're guaranteed to
  stay last overall) - so the tooltip's *own* current bottom edge already
  is the bottom of our content. Height is computed as
  `headerFS:GetTop() - (tooltip:GetTop() - tooltip:GetHeight())` - "how far
  down from our own first line's top is the tooltip's current bottom edge"
  - rather than any before/after reading, so there's nothing for an
  unflushed earlier backlog to corrupt, and only the one `:Show()` call
  this function needed anyway.
- **v2.30 also changed the Auction House vs. Vendor decision itself** (the
  user asked for this explicitly, alongside the flicker report): previously
  a non-soulbound item always got the Auction House suggestion regardless
  of price, with the vendor-vs-auction diff shown only for information.
  `AHQuickSuggest.lua`'s `EvaluateSuggestion(link, itemID, vendorPrice)`
  (replacing the old `BuildPriceDiff`) now decides which suggestion to show
  too: Auction House is only suggested when its price beats the vendor
  price by more than `AH_MIN_DEPOSIT` (100 copper, a flat 1-silver floor
  for the minimum unavoidable posting cost) - a tie, or any edge too thin
  to clear that floor, favors the vendor instead, since vendoring is
  instant and free. `diff.isGood` (the green/red coloring on the value row)
  now reflects this same fee-aware comparison rather than the diff's raw
  sign, so the coloring always agrees with whichever suggestion is actually
  shown.
- **v2.31: the user pinned down v2.30's remaining flicker precisely -
  present on wide tooltips, absent on narrow ones.** That correlation
  pointed straight at the one piece of deferred/next-frame logic v2.30
  still had: a `C_Timer.After(0, ...)` touch-up in `AddBoxedTooltipLine`
  that widened `tooltip.AHQuickBoxBG` a frame later if the tooltip's width
  had grown since our own synchronous render (kept from v2.28, for the
  rare case another addon's postcall appends wider content after ours). A
  wider tooltip generally means more addons contributing content, so its
  width is more likely to still be settling slightly between back-to-back
  rebuilds - meaning that touch-up actually fired and visibly nudged the
  border width on a regular, repeating basis specifically on busy/wide
  tooltips, which is exactly the flicker pattern reported. Removed it
  entirely, along with the now-unused `DeferToNextFrame` helper and
  `tooltip.AHQuickBoxWidth` tracking field - the box's width is now purely
  whatever `tooltip:GetWidth()` already is at the moment of its one
  synchronous render, with nothing left to revisit it a frame later. Trades
  away that rare width-lag edge case entirely in exchange for there being
  no deferred logic left anywhere in this box's rendering path that could
  still be the source of a flicker.
- **v2.32: grey (Poor-quality) items now auto-flag for vendor by default,
  with a per-item escape hatch** (`AHQuickVendor.lua`). `IsFlagged(itemID)`
  used to be a straight `db.flagged[itemID]` lookup; it's now true if
  EITHER that explicit flag is set OR the item is Poor quality (checked via
  `GetItemInfo(itemID)`'s 3rd return, `quality == 0` - same global
  `GetItemInfo` call already used elsewhere in this file/AHQuickSuggest.lua,
  works off a bare itemID, no link needed) AND `db.autoFlagGrey` is on AND
  the itemID isn't in the new `db.greyExcluded` table AND the item isn't
  already flagged for mail instead (`AHQuickShared.IsItemFlagged("mail",
  itemID)` - a grey item the user explicitly chose to mail must never also
  auto-vendor; the existing mail/vendor mutual-exclusion system only guards
  `db.flagged` entries against each other, so this check was added
  separately since the grey rule bypasses that table entirely). Every
  existing consumer of the old `IsFlagged` (the bag-icon red-dot overlay,
  the "Flagged for Vendor" tooltip line, `FindFlaggedStacks` for
  auto-sell/Sell-Flagged-Items) picks this up automatically with no call-site
  changes, since they all already went through this one function. The
  keybind toggle (`AHQuickVendor_ToggleFlagHoveredKey`, default DELETE) now
  branches three ways: an explicitly-flagged item unflags entirely as
  before; a grey item not claimed by mail toggles `db.greyExcluded[itemID]`
  (exempt it from the auto rule, or un-exempt it) rather than touching
  `db.flagged` at all, so it stays governed by the grey rule going forward
  if re-enabled; anything else (non-grey, or grey-but-mailed) falls through
  to the original explicit-flag behavior, including stealing the item back
  from mail. `db.autoFlagGrey` (default true) is a whole-rule off-switch,
  exposed as an options-panel toggle button (next to the existing auto-sell
  toggle) and `/qv autogrey on|off`. The exclusion list itself gets its own
  options-panel section below the explicit flagged-items list, reusing
  `AHQuickShared.BuildFlaggedItemsSection` a second time in this file
  pointed at `db.greyExcluded` (same pattern AHQuickSuggest.lua already
  uses for its separate "ignored items" list) - deliberately not folded
  into the existing flagged-items list UI, since explicit flags and grey
  exclusions are opposite concepts (one *adds* items to vendor, the other
  *removes* specific ones from an automatic rule) and showing them in one
  undifferentiated list would make it unclear which an item meant. Options
  panel `CONTENT_HEIGHT` bumped 480 -> 760 to fit the new toggle and section
  (harmless to overshoot, since this is a scrollable frame). No changes to
  `AHQuickMail.lua` - it only ever reads its own `db.flagged` table, so it
  can't see (and doesn't need to see) the grey-auto-vendor rule; the one
  direction that matters (don't auto-vendor something explicitly mailed) is
  handled entirely from AHQuickVendor's side via `IsItemFlagged("mail", ...)`
  above.
- **v2.33: a flagged item and a suggestion could both try to show a box on
  the same tooltip, and only sometimes.** The user's screenshot showed an
  item with BOTH AH QuickVendor's "Flagged for Vendor" box AND AH
  QuickSuggest's own "Suggestion: Vendor it" box stacked below it - two
  separate bordered boxes, each with its own "AH QuickPost" header, wasting
  space. The old design (see the big comment above
  `Shared.AddBoxedTooltipLine` in `AHQuickShared.lua`) assumed this could
  never happen: `AHQuickSuggest.lua`'s `OnTooltipItem` explicitly skipped
  anything `AHQuickShared.IsItemFlagged("mail"/"vendor", itemID)` already
  returned true for, on the theory that flagging and suggesting were
  mutually exclusive. That broke the moment v2.32 added the grey-item
  auto-vendor rule: `IsItemFlagged("vendor", ...)` only ever reflects AH
  QuickVendor's EXPLICIT `db.flagged` table, not its internal grey-quality
  rule - so a grey item auto-flagged (not explicitly flagged) sailed right
  past that check, and both AH QuickVendor's and AH QuickSuggest's boxes
  rendered. An explicitly-flagged item never hit the bug (the check caught
  it correctly) - which is exactly the "not shown for all items"
  inconsistency the user noticed. Fix has two parts:
  1. `AHQuickSuggest.lua`'s `OnTooltipItem` no longer skips flagged items at
     all - the suggestion computes and shows regardless of mail/vendor flag
     state, per the user's explicit ask ("I would like the suggestion to
     still be present, even if the item is already flagged").
  2. `AHQuickShared.lua`'s box system now MERGES multiple modules' boxes for
     the same item into one, instead of relying on "only one module ever
     wants a box" to avoid collisions. `Shared.AddBoxedTooltipLine` tracks
     whether a box has already been opened THIS SAME tooltip-refresh pass
     (`tooltip.AHQuickBoxPassActive`, a plain boolean - not to be confused
     with `tooltip.AHQuickBoxLink`, which persists across passes for the
     hide-poller's benefit and deliberately isn't reused for this): the
     first call this pass renders a fresh box as before
     (`RenderBoxedTooltipLine`); every later call this same pass appends
     its own action(+diff) row into the box already open
     (`AppendBoxedTooltipLine`, new) - same header, same border, just a
     taller box. The pass marker resets on every `GameTooltip`
     `OnTooltipCleared` (fired at the very start of every tooltip rebuild,
     same item re-shown or not, strictly before any postcall runs) so a
     LATER, separate rebuild of the same flagged item still starts fresh
     rather than appending forever on every refresh a live price scanner
     triggers. This reuses `OnTooltipCleared` for the first time since
     v2.19-2.24's reactive-hide design was removed in v2.25 for causing
     flicker - but that flicker came from visibly hiding/showing textures
     on every fire; this hook only flips an invisible boolean, so it
     carries none of that risk. The box's border color is fixed to
     whichever entry opened it (`tooltip.AHQuickBoxPreset`, set once by
     `RenderBoxedTooltipLine`, read but never overwritten by
     `AppendBoxedTooltipLine`) even when a later entry's own preset
     differs (e.g. vendor orange box, auction-blue suggestion text inside
     it) - a deliberate simplification over a multi-color border. The
     measure-and-resize logic itself (`UpdateBoxFrame`, factored out of the
     old `RenderBoxedTooltipLine` body) is unchanged from v2.30/v2.31's
     technique: both the fresh-render and the append path call
     `tooltip:Show()` then measure from the header's top to the tooltip's
     current bottom edge, still a single `:Show()` per call, nothing
     deferred to a later frame - the merge is purely about not drawing a
     SECOND independent box, not a new rendering technique.
- **v2.34: "Flagged for Mail" didn't say what the mail was FOR.** The user
  asked for it to read more clearly as part of the auction workflow (ship
  to an alt who posts it), not just "it's getting mailed somewhere".
  Changed the one tooltip-box label in `AHQuickMail.lua`'s `OnTooltipItem`
  from `"Flagged for Mail"` to `"Flagged for Mail (Auction/Alt)"` - the
  chat-print messages elsewhere in that file already spell out the full
  context ("open a mailbox and use Fill Mail to attach it"), so only this
  one terse label needed it.
- **v2.35: the suggestion row needed to visibly defer to an already-open
  flag row, and stop looking like one.** Two related asks after v2.33
  merged flagged/suggestion boxes together: (1) the suggestion row should
  stay present but read as secondary once the item's already flagged
  (either mail or vendor, including the grey-auto rule); (2) a vendor
  SUGGESTION ("Suggestion: Vendor it") used the same orange as AH
  QuickVendor's actual "Flagged for Vendor" row, so the two looked like the
  same kind of claim at a glance.
  - `Shared.AddBoxedTooltipLine` (`AHQuickShared.lua`) gained an optional
    trailing `dim` boolean, threaded through `RenderBoxedTooltipLine` and
    `AppendBoxedTooltipLine` into `StyleActionLine`/`StyleDiffLine`, which
    now set a lower alpha (`DIM_ALPHA = 0.55`) on just that one row's text
    (action line + diff label/value) via `FontString:SetTextColor`'s 4th
    arg - the icon, the header, the border, and any other row already in
    the box are untouched. `Shared.HasOpenBoxThisPass(tooltip)` exposes a
    read-only accessor for the same `tooltip.AHQuickBoxPassActive` the pass
    system already tracked internally, letting a module ask "did someone
    else already open a box on this tooltip this pass?" before adding its
    own entry - this is the correct signal to dim on (not re-deriving
    "flagged" from `IsItemFlagged`, which, as v2.33's bug showed, misses
    AH QuickVendor's grey-auto rule entirely).
  - `AHQuickSuggest.lua`'s `AddSuggestionLine` calls
    `AHQuickShared.HasOpenBoxThisPass(tooltip)` first thing (before adding
    its own entry, which would otherwise flip that flag on and give a false
    read), passes the result as `dim` to all three of its own
    `AddBoxedTooltipLine` calls, and now always passes the `"auction"`
    preset (blue) for every suggestion variant, including "Suggestion:
    Vendor it" - a new `SUGGESTION_PRESET` local makes this one easy to
    keep consistent. Blue now means "this is a suggestion" regardless of
    which action it's suggesting; the icon (coin vs. gavel) still shows
    which action that is. Border color for a suggestion-only box (nothing
    else merged in) is blue too now, as a direct consequence of
    `RenderBoxedTooltipLine` fixing the border to whichever entry opened
    the box.
- **v2.36: a new "Flagged for Auction" feature in AH QuickPost itself -
  flag items anywhere, then post them all from a streamlined window that
  opens automatically with the Auction House.** Up to this point AH
  QuickPost had no flagging system at all (pure hover-and-press-a-key,
  immediate posting); AH QuickMail and AH QuickVendor each had their own.
  This adds a third flag category, `"auction"`, registered with
  `AHQuickShared.RegisterFlagCategory` exactly like the other two - the
  existing generic mutual-exclusion loop in `Shared.SetItemFlag` (loops
  `pairs(flagCategories)`) already generalized to three categories with no
  change needed there. Built entirely inside `AHQuickPost.lua` rather than
  a new file, since every posting primitive it needs (`PostSingleEntry`,
  `IsAHOpen`, `StartLiveScan`, `NewAH`, the bag-scanning helpers) already
  lives there as file-local - a separate file would have needed all of
  that re-exposed through `AHQuickShared` for no real benefit.
  - **Storage**: `p.flagged` (itemIDs) and `p.autoShowFlaggedWindow`
    (default `true`, per the user's explicit ask) added to
    `AHQuickPostDB`'s per-profile table in `EnsureProfile`, same convention
    as every other field there (`p.x = p.x or default`, never a bare
    assignment).
  - **Flagging**: a new keybind, default PAGEUP (`AHQUICKPOST_TOGGLEFLAG`,
    `AHQuickPost_ToggleFlagHoveredKey` in `Bindings.xml`) - DELETE/HOME/
    INSERT/END were already taken by Vendor/Mail/Suggest/Post respectively.
    Same bag-icon-overlay (a 4th corner/color: blue, top-left) and boxed
    tooltip line ("Flagged for Auction House") pattern as the other two
    categories, so all three (four, counting AH QuickSuggest's suggestion)
    merge into one tooltip box per AHQuickShared.lua's v2.33 system.
  - **Grey-auto-vendor interaction**: AH QuickVendor's `IsFlagged` (the
    v2.32 grey-quality auto-rule) already deferred to an explicit mail flag
    so a mailed grey item never also auto-vendors; it now ALSO defers to
    `AHQuickShared.IsItemFlagged("auction", itemID)` for the same reason -
    an item the user flagged for the Auction House must never get silently
    auto-vendored instead just because it happens to be grey quality. Both
    the read path (`IsFlagged`) and the toggle-key's own grey-exclusion
    branch condition in `AHQuickVendor.lua` needed this added - easy to
    miss the second one, since the toggle key's branch condition is
    separate logic from the display/sell path, not derived from it.
  - **The Flagged for Auction window** (`CreateFlaggedWindow` et al.): a
    bespoke frame, not `AHQuickShared.BuildFlaggedItemsSection` (that
    component manages a static itemID set with Add/Remove rows - this
    needs live, selectable bag STACKS with a Post action, a different
    shape entirely). One row per flagged itemID's bag stack
    (`FindFlaggedStacks`, copied from AH QuickVendor's own function of the
    same name/shape - itemID-based flagging, but posting always acts on
    one specific bag/slot/`ItemLocation`, same as `PostSingleEntry` already
    requires) rather than one row per itemID, so a split stack shows
    accurately as multiple rows. Opens on `AUCTION_HOUSE_SHOW`/closes on
    `AUCTION_HOUSE_CLOSED` (with an `AuctionFrame` OnShow/OnHide fallback
    for old clients, same dual-path pattern as this file's own `IsAHOpen`),
    gated on `db.autoShowFlaggedWindow`; `AHQuickPost_ToggleFlaggedWindow`
    (bound to `/qp window`) brings it up manually.
  - **Selection and auto-advance**: `selectedIndex` plus `selectedBag`/
    `selectedSlot` (the physical slot, not just an index) are tracked
    across refreshes. `RefreshFlaggedWindow` rescans bags on every call
    (after every post, and after any flag change) and re-picks the
    selection in this order: (1) the same bag/slot if it's still flagged
    and present - a partial post left some of that stack behind, so stay
    on it; (2) whatever's now at the same list INDEX - the posted stack is
    gone and WoW doesn't shuffle bag contents to fill the gap, so
    `FindFlaggedStacks`'s result array simply compacts, meaning the old
    index now holds what WAS the next item, which is exactly the
    auto-advance the user asked for; (3) the first row, if the old index
    is now out of bounds (wraps back to the top after the last item in the
    list gets posted, rather than leaving nothing selected - the user can
    just keep clicking Post until the list is empty); (4) nothing, if the
    list is empty. First-row selection on open falls out of this same
    logic for free (no previous selection, so case 2 fails, case 3 picks
    row 1).
  - **The same post-hovered keybind works on a row in this window**,
    satisfying that part of the ask with zero new hotkey code: each row's
    `OnEnter` calls `GameTooltip:SetBagItem(bag, slot)` for that row's
    exact stack - the real `GameTooltip`, not a lookalike - so
    `AHQuickPost_PostHoveredKey` (unchanged) reads it back via
    `GameTooltip:GetItem()` exactly as if the player were hovering that
    same stack in their actual bags.
  - **No further automation than one click per item is possible** -
    confirmed there's no bulk/queued posting API; `C_AuctionHouse.
    PostItem`/`PostCommodity` is already one call per unique stack, and a
    single call already posts that stack's FULL available quantity in one
    go (capped only by `GetAvailablePostCount`), which is about as
    "chunked" as the API allows. The Post button's auto-advance is the
    practical ceiling for streamlining this without attempting actual
    automation, which this project treats as out of scope regardless.
  - **Gotcha fixed during implementation**: `CreateFrame("Button", ...)`
    with no template does NOT register for clicks by default (unlike
    `UIPanelButtonTemplate`, which does) - without an explicit
    `row:RegisterForClicks("LeftButtonUp", "RightButtonUp")`, clicking a
    row would have silently done nothing.
  - Options panel: a key-capture row for the new flag key (same capture-
    frame pattern as the existing primary/secondary post-key rows, just a
    single slot), an Auto-Show toggle button, a manual "Show Flagged
    Window Now" button, and the flagged-items management list itself
    (`AHQuickShared.BuildFlaggedItemsSection`, same shared component AH
    QuickMail's/QuickVendor's panels use, for viewing/adding/removing flags
    independent of what's currently in bags). `SetContentHeight` bumped
    900 -> 1200 for the new static controls (the list itself is a fixed-
    height nested scroll box, so it doesn't need the height to track the
    flagged count). New slash commands: `/qp window`, `/qp autowindow
    on|off`, `/qp flagged`, `/qp clearflags`.
- **v2.37: the Flagged for Auction window wasn't showing items the user
  had flagged - because v2.36's single new "auction" category was never
  going to overlap with the pre-existing "mail" category the user had
  actually been pressing HOME to set.** The user's own framing of the fix
  reshaped the whole flagging model: by default there should be ONE
  flagging hotkey (not two separate "mail" and "auction" ones), and an
  opt-in "Granular Mail/Auction Keybinds" setting should be the thing that
  reveals a second, third key for people who want Mail-only vs
  Auction-only control. This is NOT a "mode switch" that changes what an
  existing category means - it's a third, independent, always-active flag
  category:
  - **`"mailauction"`** (new) - the combined flag, storage `p.flaggedCombined`
    added to `AHQuickMailDB`'s per-profile table (owned by AH QuickMail
    since it already has the long-standing default keybind - HOME). This is
    what `AHQuickMail_ToggleFlagHoveredKey` (HOME, unchanged binding) now
    writes to by default - a behavior change from "mail-only" to "combined",
    acceptable only because this whole feature is unreleased (never
    tagged/pushed) so there are no real users with existing mail flags to
    disrupt.
  - **`"mail"`** (existing storage/name, unchanged) - now specifically
    Mail-ONLY, a granular-only concept. Its own hotkey
    (`AHQuickMail_ToggleMailOnlyFlagHoveredKey`, action
    `AHQUICKMAIL_TOGGLEFLAG_MAILONLY`, default PAGEDOWN) is NOT auto-bound
    at login - only the first time granular mode is turned on
    (`AHQuickShared.OnGranularModeChanged`), so by default there's exactly
    one flagging hotkey total, not three.
  - **`"auction"`** (existing storage/name from v2.36, unchanged) - now
    specifically Auction-ONLY, also granular-only. Its hotkey
    (`AHQUICKPOST_TOGGLEFLAG`, PAGEUP) is likewise no longer auto-bound at
    login, only when granular mode turns on.
  - **The Flagged for Auction window's filter is a fixed, unconditional
    union** (per the user's own explicit spec) - `mailauction ∪ auction`,
    excluding mail-only and vendor - NOT something that changes based on
    the granular setting. `AHQuickPost.lua`'s `FindFlaggedStacks` (and its
    options-panel count) now check `IsFlaggedForWindow`, which ORs its own
    `db.flagged` ("auction") with `AHQuickShared.IsItemFlagged("mailauction",
    itemID)` (cross-file read of AH QuickMail's combined table). AH
    QuickMail's own mailbox-attach flow (`FindFlaggedStacks` there) is the
    symmetric union the other way - `mailauction ∪ mail` - via its own
    `IsFlagged`, so a combined-flagged item mails AND shows in the Auction
    window, while a Mail-only or Auction-only item shows in exactly one.
  - **Avoiding duplicate tooltip boxes for the same combined flag**: AH
    QuickPost's own tooltip box/bag overlay (blue dot) now check
    `IsAuctionOnlyFlagged` (its own category alone, NOT the union) rather
    than the union check used for the window - otherwise a combined-flagged
    item would get BOTH AH QuickMail's "Flagged for Mail/Auction" box AND
    AH QuickPost's own "Flagged for Auction House" box per the v2.33
    box-merge system, duplicating the same information. AH QuickMail's own
    tooltip text now branches on `IsCombinedFlagged` vs `IsMailOnlyFlagged`
    ("Flagged for Mail/Auction" vs "Flagged for Mail Only"); its bag overlay
    (gold dot) still uses the union `IsFlagged`, since there's no competing
    box/overlay from AH QuickPost for the combined case to collide with.
  - **Generic cross-category helpers added to `AHQuickShared.lua`**:
    `Shared.GetFlaggedTable(name)` and `Shared.CountFlagged(name)`, so a
    module can read another module's registered category's table/count
    without that module exposing its own bespoke accessor - used by AH
    QuickPost to read AH QuickMail's `"mailauction"` table, and by both
    modules' `CountFlagged()` to sum across categories.
  - **The granular toggle itself**: `AHQuickShared.IsGranularMailAuction`/
    `SetGranularMailAuction`/`OnGranularModeChanged`, backed by
    `AHQuickProfilesDB.granularMailAuction` (account-wide, not per-profile -
    a workflow/UI preference, not item data). `SetGranularMailAuction`
    fires registered listeners so AH QuickMail's own granular keybind
    section and AH QuickPost's `EnsureAuctionOnlyKeyBound` both react live.
    AH QuickMail's Options panel owns the actual ON/OFF button (next to the
    combined key row) since granular mode's OTHER new key (Mail-only) lives
    there too; AH QuickPost's panel just explains in a help line that its
    own Auction-only key needs granular mode on, over in AH QuickMail's
    panel, to be useful.
  - **Granular section show/hide in AH QuickMail's Options panel**: rather
    than have the Mail-only key row's own frames know about the separator
    below them, an invisible 1x1 anchor frame (`keySectionEnd`) gets
    `ClearAllPoints`/re-`SetPoint`-ed in `RefreshGranularSection` to sit
    right after whichever row (`granularHelp` when off, `mailOnlyKeyHelp`
    when on) is currently the last visible one; `keySep` stays anchored to
    `keySectionEnd` permanently and never needs to know which state it's
    in. `SetContentHeight` bumped 480 -> 620 to fit the granular rows when
    shown (a fixed constant either way, same as before - the flagged-items
    list below is its own fixed-height nested scroll box regardless).
  - **A forward-declaration scoping gotcha hit twice while wiring this up**:
    a `local function Foo()` declared later in a file is NOT visible to a
    closure written earlier in the same file, even though that closure only
    RUNS later (Lua resolves locals lexically at the point they're written,
    not at call time) - `RefreshGranularSection` (defined before
    `UpdateContentHeight` used to be) and the granular-mode-changed
    callbacks in `AHQuickPost.lua` (defined before `RefreshFlaggedWindow`
    used to be) both silently no-op'd this way until fixed by either
    forward-declaring the target as a plain `local` first and assigning it
    with `Name = function() ... end` later (no `local` on the later line),
    or simply moving the closure's definition to after its target already
    exists.
- **v2.37 (continued): three bugs found in-game right after the flagging
  redesign shipped, all in the Flagged for Auction window.**
  - **Overflowing help text**: a permanent wrapped paragraph below the Post
    Selected button didn't fit inside the window's backdrop and rendered
    past its bottom edge with no background, floating directly over the 3D
    world. Replaced with a small "(?)" button near the title bar with a
    hover-only `GameTooltip`, the same pattern used ever since for new
    help text in this version (see `Shared.AddHelpIcon` below) - this is
    the one existing block that got converted, not just new ones.
  - **Wrong initial selection**: opening the window could highlight a row
    other than the first one, because `selectedBag`/`selectedSlot`/
    `selectedIndex` are plain file-level locals that persist for the
    whole login session, not reset when the window hides. A stack
    selected during an EARLIER Auction House visit this session could
    still be present (just unposted) and still match tier 1 of
    `ReselectAfter`'s reselect logic on a later visit, landing on
    whatever list position it happens to have this time. Fixed by
    resetting all three to `nil` right before every fresh `window:Show()`
    + `RefreshFlaggedWindow()` call (`OnAuctionHouseShown` and the manual
    `AHQuickPost_ToggleFlaggedWindow`), so tiers 1-2 always miss and it
    falls through to "first row" on open, same as a genuinely first-ever
    open always did.
  - **Post-then-fail race**: posting a selected item immediately rescanned
    bags afterward, but the server hadn't actually removed the item from
    its bag slot by the time that scan ran, so the just-posted stack kept
    reappearing (and re-getting selected). A second Post Selected click
    on it then failed with "item is no longer in that bag slot" - a real
    second failure, not a UI glitch, confirmed by the chat log showing
    "Posted X... Auction created... Failed to post X: item is no longer
    in that bag slot" back to back. Considered optimistically removing
    the entry from `currentStacks` in-memory instead of waiting, but
    `ComputeQuantity` can cap a post below the stack's full count
    (Auctionator's per-item-class default quantity setting), so a
    successful post doesn't always empty the slot - only a real rescan
    knows whether the stack is gone or just smaller. Fixed instead by
    deferring that rescan with `C_Timer.After(0.3, ...)` (long enough for
    the bag update to land) and disabling the Post button meanwhile so
    the race isn't re-openable by a quick second click. `RefreshFlaggedWindow`
    was split into `RebuildRows` (pure UI, no bag scan) and `ReselectAfter`
    (the 3-tier reselect logic) specifically so a future optimistic-update
    path could reuse them without a rescan, even though this fix ended up
    not needing that split itself.
- **v2.38: settings simplification pass - consolidated Mail/Auction
  Flagging keybinds into one section, a recipient suggestion dropdown
  with MRU history and known account alts, and new reusable
  `AHQuickShared` helpers for both, done as a less text-heavy pattern
  going forward (not a retrofit of every existing panel).**
  - **Why this mattered**: the user couldn't find the Auction-only
    keybind at all (it lived in AH QuickPost's own panel while Mail-only
    and the combined key lived in AH QuickMail's), and separately asked
    for the Options panels generally to feel less like a wall of text.
  - **`Shared.BuildKeyCaptureRow(panel, anchorTo, labelText, bindingName)`**
    (`AHQuickShared.lua`) factors out the capture-frame/OnKeyDown/
    OnMouseDown/Clear-button pattern that every key row in this addon had
    been hand-copying - label, button, Clear, and a `Refresh()` that
    re-reads the live bound key. Used for all three Mail/Auction flagging
    rows (combined, Mail-only, Auction-only), now all built in AH
    QuickPost's top-level panel's new "Mail/Auction Flagging" section
    instead of split between two panels. AH QuickMail's own panel lost
    that whole block (and its now-dead `CaptureKeyLabel` helper) in favor
    of a one-line pointer to where it moved. Existing key rows elsewhere
    (Vendor, Suggest, Post's own primary/secondary post-key rows) were
    deliberately NOT retrofitted to this helper - only new rows use it.
  - **`Shared.AddHelpIcon(panel, anchorTo, text)`**: a small "(?)" button
    with a hover-only tooltip, no permanent text line - unlike the
    existing `AddHelpText` (still used elsewhere, not being removed),
    which was fine for a panel with one or two options but became the
    "wall of text" complaint once panels grew to a dozen-plus rows. New
    sections in this version use the icon; old `AddHelpText` call sites
    are left alone rather than touching every anchor chain in four files
    for a cosmetic-only change.
  - **Granular section show/hide moved with the keybind rows** - same
    `flagKeySectionEnd` invisible-anchor-frame technique AH QuickMail's
    panel used to use (a 1x1 frame repositioned to sit after whichever
    row is currently last-visible, with the separator permanently
    anchored to IT instead of to any specific row), just relocated to AH
    QuickPost's panel alongside the rows themselves.
  - **Recipient suggestion dropdown** (AH QuickMail's panel, the
    recipient box): `Shared.RecordTextHistory(historyKey, value)` /
    `Shared.GetTextHistory(historyKey)` - an account-wide (not
    per-profile - useful regardless of which profile is active), MRU,
    de-duplicated, capped-at-12 history keyed by an arbitrary string (only
    `"mailRecipient"` exists so far). Recorded on deliberate commits
    (`OnEnterPressed`/`OnEditFocusLost`), deliberately NOT on every
    keystroke (`OnTextChanged`), so partial in-progress typing never
    pollutes the list.
  - **"Include character alts by default"**: there's no Blizzard API to
    enumerate every character on an account - `Shared.
    GetKnownAccountCharacterNames()` instead reuses the EXISTING
    per-character profile-assignment registry this addon already
    maintains (`db.charProfile`, keyed `"Name-Realm"`, populated every
    time any character on the account logs in with this addon installed)
    as the closest available approximation. This means a character that
    has never logged in with the addon present won't appear - an
    inherent ceiling, not a bug, and worth remembering if a listed alt
    set looks incomplete.
  - **`Shared.BuildSuggestionDropdown(parent, anchorTo, getSuggestions,
    onSelect)`**: a small "v" toggle button beside the EditBox opening a
    floating button-list frame (`TOOLTIP` strata, own backdrop) built
    from whatever `getSuggestions()` returns at open time (so it reflects
    live history, not a snapshot from panel-build time) - deliberately
    NOT `UIDropDownMenuTemplate`, which is sized/fonted for a wide
    standalone dropdown rather than a compact popup beside an existing
    narrow field.
  - **Flagged for Auction window row tooltips now show pricing**: hovering
    a row appends "Suggested post price" (and "Total if posted" for a
    stack bigger than 1) to the same `GameTooltip:SetBagItem` hover
    already used for the post-hovered-key passthrough, reusing the EXACT
    `ComputePrice`/`ComputeQuantity` calls `PostSingleEntry` itself posts
    with - never out of sync with what pressing Post would actually do.
    Deposit cost is shown too, but ONLY when `C_AuctionHouse.
    CalculateItemDeposit`/`CalculateCommodityDeposit` are available
    (NewAH clients) - these are safe, non-destructive queries. The old
    (pre-retail) posting API has no equivalent: the deposit is only known
    once the item is actually staged in the sell slot, and this project
    deliberately didn't implement the classic deposit formula from memory
    to approximate it, since a private server could easily have retuned
    those rates - a wrong number would be worse than no number. On an
    old-API client (this project's actual primary target, "Forever",
    interface 16001), expect the price lines but no deposit line.
- **v2.39: the Flagged for Auction window gained a persistent, always-
  visible details panel (price, duration, total, deposit) below the list,
  with the price and duration both editable before posting - replacing
  v2.38's hover-only tooltip preview for the SELECTED item specifically
  (the hover tooltip on every row is unchanged/still there too, for
  glancing at an item before selecting it).**
  - **Why not just extend the hover tooltip**: the user explicitly asked
    for this to not be hover-only, and to support editing the price/
    duration - neither of which a tooltip (which disappears the moment
    the mouse leaves) can do. The old `selectedText` FontString ("Selected:
    X xN") was replaced outright by a small panel: item icon+name, a
    "Price each:" editable `EditBox` (`priceEditBox`), a duration-cycle
    button (`durationButton`, cycles through `GetDurationLabels()` same as
    the main Options panel's duration setting), a total line, and a
    deposit line (same best-effort NewAH-only `ComputeDepositPreview` the
    row hover tooltip already used, factored out and moved earlier in the
    file - see below).
  - **`RefreshDetailsPanel(entry)`** (new, right after `GetSelectedEntry`)
    populates all of this fresh from the entry's own computed suggestion
    - called from `SelectIndex` on every selection change, which is also
    what runs after every bag rescan (`ReselectAfter` always ends by
    calling `SelectIndex`) - so the panel can never show stale data for
    the wrong item. Critically, it's called on EVERY selection change, not
    just the first - so an edit left in the price box for a previously
    selected item never leaks onto a newly selected one; editing is
    explicitly scoped to "whatever's about to be posted right now," not a
    persistent per-item override store (simpler, and matches the actual
    ask - "quickly edit... in case they want to change it").
  - **`RefreshDetailsTotals()`** (new) recomputes just the total/deposit
    lines from whatever's CURRENTLY in the price box/duration button,
    without touching either - wired to the price box's `OnTextChanged` and
    the duration button's `OnClick`, so editing either one updates the
    other derived numbers live without ever overwriting the user's own
    edit.
  - **Posting now reads the override straight back out of these controls**:
    `PostSingleEntry(entry, priceOverride, durationOverride)` gained two
    new optional parameters (nil preserves the exact old behavior - the
    other caller, `AHQuickPost_PostHoveredKey`, passes neither and is
    unaffected) - a positive `priceOverride` is used as-is instead of
    calling `ComputePrice`, and `durationOverride` replaces
    `ResolveDuration`'s result. `PostSelectedEntry` passes
    `flaggedWindow.priceEditBox:GetNumber()` and
    `flaggedWindow.currentDurationIndex` every time - since the box is
    always pre-filled with the computed suggestion (never blank unless
    there's genuinely no price data yet), this is always "whatever's
    showing," whether or not the user actually touched it. A price of 0
    (an untouched box when `ComputePrice` had no data) still falls through
    to the original no-price-data/live-scan-retry path unchanged, since
    `priceOverride and priceOverride > 0` is false for it.
  - **`ComputeDepositPreview` moved from just before `GetRow` (where
    v2.38 first added it, solely for the row hover tooltip) up to right
    after `ResolveDuration`'s own definition**, and gained a third,
    optional `durationOverride` parameter - needed because
    `RefreshDetailsPanel`/`RefreshDetailsTotals` (both much earlier in the
    file than `GetRow`) also need to call it, and Lua resolves a `local
    function`'s visibility lexically from its definition point onward, not
    by call time - this is the same forward-declaration gotcha this
    project has hit (and documented) twice before in the v2.37 entries
    above. The row hover tooltip's own call site is unchanged other than
    now being able to pass a duration if it ever needs to - it still
    doesn't, since a row that isn't selected has no "chosen" duration to
    use.
  - Window height bumped 360 -> 510 to fit the new panel (estimated, not
    measured - same caveat as every other fixed `CONTENT_HEIGHT` constant
    in this project; bump further if it ever looks clipped in-game).
- **v2.40: the price box became a real gold/silver/copper input (icons per
  denomination, like the bag window's own money display), and the details
  panel gained a profit/loss line.**
  - **Gold/silver/copper price input**: the raw-copper `InputBoxTemplate`
    edit box from v2.39 was replaced with Blizzard's own
    `MoneyInputFrameTemplate` (`priceInputFrame`, the same widget Trade,
    Mail's Send Money, and Guild Bank withdraw/deposit all use) - three
    small edit boxes with gold/silver/copper coin icons, exactly what the
    user asked for by pointing at the bag window's own money display.
    Needs an explicit global frame name (`"AHQuickPostFlagPriceInput"`,
    not anonymous) for its child edit boxes to resolve; read and written
    through Blizzard's own `MoneyInputFrame_GetCopper`/
    `MoneyInputFrame_SetCopper` rather than touching the three children
    directly for value access. Only exception: there's no built-in
    `:Enable()`/`:Disable()` on the container frame itself (it's a plain
    `Frame`, not an `EditBox`), so `SetPriceInputEnabled(frame, enabled)`
    (new) enumerates `frame:GetChildren()` and toggles each real
    `EditBox` found - this also sidesteps needing to know Blizzard's exact
    internal child-naming convention at all, since it filters by object
    type instead of by name. Live-updating the total/profit/deposit lines
    as the user types needed the same enumeration technique: `OnTextChanged`
    is an EditBox-only script, so each child edit box gets its own
    `HookScript("OnTextChanged", ...)` (not something settable on the
    container).
  - **Profit/loss line**: a new `profitText` between the total and deposit
    lines shows BOTH real outcomes of posting, not a single blended
    number - `"If sold: +Total"` (green) and, only when a deposit is known,
    `"If unsold: -Deposit"` (red). This is intentional, not a simplification
    away from a true "profit" figure: the deposit is refunded on a sale and
    only actually forfeited if the auction expires unsold, so showing just
    one number would misstate one of the two cases regardless of which
    number was picked. `UpdateTotalsDisplay(w, entry, unitPrice, qty,
    duration, source)` (new, factored out of what were two near-duplicate
    bodies in `RefreshDetailsPanel`/`RefreshDetailsTotals`) computes the
    total, profit/loss, and deposit lines together from whichever of
    price/duration/selection just changed - called from both a fresh
    selection and a live edit, so the three lines can never drift out of
    sync with each other or with what Post will actually do.
  - Window widened 260 -> 280 and heightened 510 -> 560 to fit the money
    input frame and the new profit line (the duration row also moved to
    its own line below the price row, rather than squeezed onto the same
    row as the price box, since the money input widget alone is wider
    than the old raw-copper box was).
- **v2.41: "If sold"/"If unsold" became "Net if sold"/"Net if unsold" -
  the deposit's cost now comes out of the sold figure too, not just the
  unsold one.** v2.40 showed the raw total for "If sold" on the theory
  that the deposit refunds on a successful sale (standard WotLK/Classic
  AH behavior) - the user explicitly asked for the deposit treated as
  spent the moment you post either way, so "If sold" is now `Total -
  Deposit`, not `Total` alone. Whether that matches this particular
  private server's actual deposit-refund behavior is beside the point -
  this is the accounting the user wants displayed, framed as "estimated
  net return." The color now follows the SIGN of the net figure (red if
  the deposit alone would exceed the total - an underpriced or
  near-worthless item) rather than always green, since "net if sold" can
  genuinely be negative for a cheap item with a disproportionate deposit.
- **v2.42: the post-then-fail race (v2.37's first fix attempt) was still
  happening - fixed properly this time with an event-driven wait instead
  of a fixed delay.** The user's own screenshot showed the exact v2.37
  symptom recurring: "Posted X... Auction created... Failed to post X:
  item is no longer in that bag slot" back to back, for two different
  items in the same session. Root cause of why the v2.37 fix (a flat
  `C_Timer.After(0.3, ...)` before rescanning) wasn't enough: 0.3 seconds
  is a GUESS at how long the server takes to actually remove the posted
  item from its bag slot, and on this connection/server it sometimes
  takes longer - a rescan that runs before that happens just re-finds the
  "already posted" stack still sitting there, re-enabling Post Selected
  for a second click that's now guaranteed to fail once the item really
  does disappear a moment later. This is exactly backwards from "wait
  long enough" - no fixed delay is actually safe, since the real wait
  time is server/latency-dependent, not constant.
  - **Fix: `WaitForSlotChange(bag, slot, prevCount, callback)`** (new, just
    above `PostSelectedEntry`) polls the EXACT posted bag/slot (via the
    existing `GetSlotInfo` bag-API shim, not a new one) rather than
    guessing a duration - it registers a `BAG_UPDATE` listener (fires on
    every bag change, possibly more than once per real change, but each
    check is cheap enough that this doesn't matter) and only fires
    `callback` once that specific slot's item count has actually dropped
    below what it was right after posting (or the slot's gone empty
    entirely) - a factual confirmation instead of a timing assumption. A
    generous 8-second fallback timeout still fires `callback` regardless,
    in case the slot never changes for some other reason (defensive, so
    the window can't get stuck disabled forever).
  - `PostSelectedEntry`'s `ok` branch now calls this instead of
    `C_Timer.After(0.3, ...)` - same surrounding logic otherwise (button
    still disabled meanwhile, still can't optimistically remove the entry
    in-memory because `ComputeQuantity` can cap a post below the full
    stack - see the v2.37 writeup above for why).
- **v2.42: AH QuickSuggest wasn't suggesting anything for a wand a hybrid
  class (Paladin, in the reported case) could never actually equip** -
  found by the user while browsing bags, no suggestion box appeared on a
  perfectly good BoE wand. Root cause: `INVTYPE_RANGED`/`RANGEDRIGHT`/
  `THROWN` all map to `"RangedSlot"` in `EQUIP_LOC_SLOT_NAMES` - but for
  hybrid classes that slot holds a Relic (Libram/Idol/Totem/Sigil, its own
  `INVTYPE_RELIC` equip loc) instead of an actual ranged weapon, and
  `IsNotUsefulUpgrade` was comparing the wand's score directly against
  whatever occupied that slot with no check that the two were even the
  same KIND of item. A Relic typically scores very low (few or no stats
  in `GetItemStats`' tracked keys), so the wand's real stats made it look
  like a huge upgrade over the "equipped" Relic - concluding "yes, useful"
  and suppressing the suggestion - when the true situation is the exact
  opposite: this class can NEVER equip a ranged weapon there at all,
  regardless of its stats, since the slot is permanently a Relic slot for
  them.
  - **Fix**: a new check in `IsNotUsefulUpgrade`, before the generic score
    comparison - if the candidate's equip loc is one of the three ranged-
    weapon types (`RANGED_WEAPON_LOCS`, new) and the slot's current
    occupant's OWN equip loc (`GetEquipLocOf`, new - just `GetItemInfo`'s
    9th return) is `"INVTYPE_RELIC"`, the item is unconditionally "not
    useful" (never equippable here, full stop) - same early-return shape
    as the existing armor-material-mismatch check just below it, not a
    new design pattern. This correctly routes an unequippable-for-your-
    class wand/bow/gun/thrown weapon into the same "suggest vendoring/
    auctioning it" path a stat downgrade already takes, instead of
    silently concluding it's fine to keep.
- **v2.43: non-gear items with no vendor value but real Auction House
  value weren't getting a suggestion at all - the user wants a suggestion
  for anything sellable OR auctionable, not just vendor-sellable.**
  Reported with a screenshot of "Waylaid Crate: Apprentice Fabrics" (a
  crafting-bundle item, "Sold by no known merchants" so `sellPrice` from
  `GetItemInfo` is 0) where Auctionator itself showed real market data
  (seen 267 times, ~1g56s) and suggested auctioning it, but AH
  QuickSuggest showed nothing. Root cause: the non-gear path in
  `OnTooltipItem` gated the whole suggestion on `sellPrice > 0` alone -
  an item nobody buys could still be worth a lot on the Auction House,
  and the vendor price was never the only signal that should matter here.
  - Fix: the non-gear gate now also checks `AHQuickShared.GetMarketPrice`
    (the same live/scanned AH price `EvaluateSuggestion` already reads) -
    either a positive vendor price OR a positive market price is now
    enough to show a suggestion. `EvaluateSuggestion` already handled a
    zero vendor price correctly with no change needed (comparing AH price
    against 0 just always favors the Auction House, which is exactly
    right when vendoring isn't even possible).
  - Added a companion guard inside `AddSuggestionLine` itself (so it
    protects the gear path too, not just this one call site): a soulbound
    item with NO vendor value is now skipped entirely rather than showing
    an empty "Suggestion: Vendor it" with no price - it genuinely can't be
    vendored (no value) or auctioned (soulbound), so there's nothing
    actionable to suggest.
  - **Also added while investigating "some items still don't get a
    suggestion"**: `GetItemInfo(link)` returns nothing at all for an item
    whose data isn't cached yet (common for something not inspected this
    session before) - previously this just silently gave up for that
    hover, with nothing to re-trigger a suggestion once the data actually
    arrived a moment later. `RetryOnItemInfoReceived(itemID)` (new,
    forward-declared before `OnTooltipItem` - same scoping gotcha this
    project has hit several times now, since `OnTooltipItem` needs to call
    it before its real body exists further down the file) registers a
    one-shot `GET_ITEM_INFO_RECEIVED` listener and re-runs
    `OnTooltipItem(GameTooltip)` once the matching itemID's data lands -
    but only if the tooltip is still showing that SAME item by then (the
    player may have moved on to something else in the meantime).
- **v2.44: a soulbound weapon below the player's own level requirement
  still wasn't getting a suggestion** - reported with a screenshot of
  "Frightalon" (a level-56 One-Hand Dagger, Soulbound, sell price 5g22s),
  showing Forever Leveling BiS's own "Can't equip: One-Hand Dagger" note
  but no AH QuickSuggest box at all. Root cause: `IsNotUsefulUpgrade` never
  considered an item's own `itemMinLevel` (`GetItemInfo`'s 5th return,
  previously discarded as `_` in `OnTooltipItem`) - it only ever compared
  scores against whatever's currently equipped, which assumes the item in
  question is actually equippable right now. A weapon requiring a level
  above the player's current one is a hard equip-time restriction
  completely independent of score, exactly like the ranged-weapon/Relic-
  slot (v2.42) and armor-material-mismatch checks already do - the
  heuristic just had no equivalent guard for level requirements.
  - Fix: `IsNotUsefulUpgrade(link, equipLoc, itemClassID, itemSubClassID,
    itemMinLevel)` gained a 5th parameter; if `itemMinLevel > 0` and
    `UnitLevel("player") < itemMinLevel`, it returns true (not useful)
    before any score comparison runs, same early-return shape as the
    other two "never equippable here" checks. `OnTooltipItem` now captures
    `itemMinLevel` from `GetItemInfo` instead of discarding it.
- **v2.45: a ring with one empty candidate slot got no suggestion at all,
  even though the other (filled) ring slot held something that outclassed
  it badly** - reported with a screenshot of "Band of the Penitent" (a
  level-61 Finger item, Soulbound, real vendor value), which Forever
  Leveling BiS scored as a severe downgrade (-69%/-75%) against the
  player's actual equipped gear, but which got no AH QuickSuggest box at
  all. Root cause: `IsNotUsefulUpgrade`'s multi-slot loop (rings,
  trinkets, 1h weapons) returned "useful" immediately the moment ANY one
  candidate slot was empty, without ever checking the OTHER slot - so a
  second ring slot sitting open gave any item, however bad, a free pass,
  even with a much better ring equipped in the other slot right there to
  compare against.
  - Fix: the loop no longer short-circuits on an empty slot - it just
    skips contributing a baseline FROM that slot, same as it already did
    when deciding which of several FILLED slots to compare against (the
    worse one). Only when every relevant slot is empty does it fall back
    to "useful, nothing to compare against, fill the gap" - the behavior
    for a true gear gap is unchanged; only the "one slot empty, one slot
    filled with something much better" case is fixed.
  - **Also added while addressing the user's broader ask to widen
    suggestion coverage**: Relics (Librams/Idols/Totems/Sigils) were
    never a supported equip-comparable category at all -
    `GetCandidateSlotIDs("INVTYPE_RELIC")` returned nil (no entry in
    `EQUIP_LOC_SLOT_NAMES`), so `IsNotUsefulUpgrade` treated every Relic
    as "unsupported slot type, no opinion" and fell through to the
    non-gear path - a nudge based purely on sell value, with no regard
    for whether the Relic was actually good gear worth keeping. Added
    `INVTYPE_RELIC = { "RangedSlot" }` (same numeric slot a hybrid
    class's Relic occupies, already established by the v2.42 ranged-
    weapon/Relic-slot fix) so Relics now go through the same equip-
    comparison path as any other gear slot. Added the mirror-image of the
    existing ranged-weapon-vs-Relic-slot guard: a Relic compared against
    a class whose version of that slot actually holds a real ranged
    weapon (Hunter/Warrior/Rogue etc.) is unconditionally "not useful",
    symmetric with v2.42's "ranged weapon vs. a hybrid class's Relic
    slot" check.
- **v2.46: added `/qs debug` after a second "still not seeing a suggestion"
  report** (two screenshots: a ring the user's own BiS addon scored as a
  clear downgrade, plus an unrelated BoE belt with strong Auction House
  value but only a ~1% stat difference) - rather than keep diagnosing from
  tooltip screenshots alone, `IsNotUsefulUpgrade` gained an optional
  `debugOut` table parameter it fills in with every intermediate value
  (candidate slots and what's equipped in each with their scores, inferred
  stat focus/armor type, the hovered item's own score, the exact
  threshold) without changing its actual decision for any normal caller -
  `/qs debug` (hover an item, then run it) calls it with that table and
  prints the real numbers plus a plain-English verdict and reason. Use
  this first the next time a suggestion looks wrong, instead of guessing
  from a screenshot - it reuses the exact same decision path, so it can't
  drift out of sync with what actually happens.
  - The second screenshot (BoE belt, near-even stat sidegrade, big AH
    value) is **not yet addressed** - it may be working as designed
    (`UPGRADE_MARGIN`'s own comment: "near-equal sidegrades are left for
    you to judge, not flagged as junk"), or the user may want a *new*
    signal: an unbound item that's only a marginal/sidegrade upgrade but
    has strong resale value could still be worth a "sell it, you can
    always rebuy later" nudge, which nothing in this file currently does -
    gear suggestions are gated entirely on IsNotUsefulUpgrade today, with
    no secondary path for "useful, but maybe not worth keeping anyway
    given its value." Confirm which of these it is before changing
    anything here - don't assume it's a bug.
- **v2.47: "bait" AH listing detection, stage 1 of 3 (detection + surfacing
  only - no watchlist/tab UI yet, no buying yet).** The user wants to spot
  items where a small number of current AH listings are priced suspiciously
  far below the rest (a mispricing/undercut-war floor, not normal
  competition) and buy them out as arbitrage - described as "notably lower
  than the next lowest listings, with more items" at the normal price.
  Design questions resolved via AskUserQuestion before building, for when
  stages 2-3 happen:
  - The eventual "Bait Auctions" tab (covering items not flagged/owned)
    should use BOTH a user-curated watchlist (scanned in the background,
    throttle-respecting) AND passive analysis of whatever the player
    manually browses/searches - not one or the other.
  - The eventual Buy button buys EVERY listing flagged as bait for that
    item (not just the single cheapest).
  - It should ALWAYS show a confirmation popup (item/quantity/total cost)
    before spending anything - no "buy immediately" option.
  - It should cover BOTH commodities (stackable, one atomic purchase) and
    individual item auctions (gear, one auction = one buy call, can race
    with other buyers) from the start, not commodities-only first.
  - No extra spending cap beyond the confirmation popup itself.
  - Detection heuristic thresholds (how much cheaper, how much less
    quantity) were proposed as sensible tunable defaults rather than
    asked about, consistent with this project's existing convention for
    constants like `UPGRADE_MARGIN`/`AH_MIN_DEPOSIT` - adjust them if they
    look wrong in practice rather than re-deriving them analytically.
  - This stage: `AHQuickPost.lua` gained `GetListingTiers`/`DetectBaitTier`/
    `UpdateBaitCache`/`GetBaitInfo` plus a `baitCache` keyed by itemID.
    Crucially, this reuses the EXACT SAME search-result rows
    `StartLiveScan` already fetches for pricing (that code only ever read
    row 1 and discarded the rest) - reading a few more rows from the same
    query is the whole mechanism, no second scan. The scanFrame event
    handler now runs bait-detection on EVERY commodity/item search-results
    event, not just ones this addon's own `StartLiveScan` requested - this
    is what makes "passive browse" detection free: it opportunistically
    catches whatever the player (or Auctionator, or anything else) happens
    to search/browse, at zero extra query cost, without needing the
    watchlist/tab UI (stage 2) to exist yet.
  - **Defensive design point, worth preserving in any future edit here**:
    `DetectBaitTier` refuses to trust `tiers[1]` as "the cheapest" unless
    `tiers[1].price <= tiers[2].price` actually holds. Since this now runs
    on search results this addon didn't necessarily request itself, there's
    no guarantee the rows it's reading are even price-sorted (a player
    might search sorted by seller, level, time left, etc.) - this one check
    makes a non-price-sorted result set silently detect nothing instead of
    risking a false "bait" positive built on a wrong row-order assumption.
    Don't remove this check even though this addon's OWN scans always
    request a price-ascending sort - the whole point is this code no
    longer only ever sees its own scans.
  - Surfaced for now in the Flagged for Auction window's existing details
    panel only (a new line below the deposit line, blank when nothing's
    detected) - gated on `db.baitDetectEnabled` (default true, `/qp bait
    on|off`). This only ever shows for an item already flagged/selected,
    which is why stages 2-3 (the separate tab, the watchlist, buying) are
    still needed to cover "items you haven't flagged or don't own" per the
    user's original ask - not done yet.
  - **Not yet implemented, by design, in this stage**: the watchlist
    itself (`p.baitWatchlist` exists in `AHQuickPostDB` already, seeded
    empty, unused so far), the "Bait Auctions" tab UI (this window has
    never had a tab system before - introducing one is new ground), and
    any buying at all (`C_AuctionHouse.StartCommoditiesPurchase`/
    `ConfirmCommoditiesPurchase` for commodities, `PlaceBid` per-auction
    for individual item auctions - neither has been used by this addon
    before; both need real in-game testing before trusting them, same as
    everything else, arguably more so since this would be the first time
    this addon ever spends the player's gold automatically rather than
    just posting/selling/mailing their own items).
- **v2.48: bait detection stage 2 - the watchlist and the "Bait Auctions"
  tab, still no buying.** Built on stage 1's `baitCache`/`UpdateBaitCache`
  with no changes to that detection logic itself.
  - **The watchlist scanner reuses `StartLiveScan` directly rather than
    a second query-sending path** - a new `watchlistTicker` (right after
    `StartLiveScan`'s own definition) round-robins through
    `db.baitWatchlist` every 2 seconds while the Auction House is open,
    calling `StartLiveScan(itemID)` for whichever item is next. This
    works because `StartLiveScan` already no-ops if a scan for that item
    is pending or its price cache is still fresh, and the bait cache
    shares the exact same 120-second lifetime as that price cache (both
    populated by the same `scanFrame` event handler) - so there's no
    real risk of the watchlist silently going stale relative to price
    data, and an item that's in both the watchlist and the player's own
    passive browsing never gets double-scanned.
  - **The Flagged for Auction window's first-ever tab system**:
    `CreateFlaggedWindow` gained two small tab buttons ("Flagged" /
    "Bait Auctions") near the top. `window.flaggedModeFrames` (everything
    that already existed) and `window.baitModeFrames` (the one new
    `baitListFrame`) are shown/hidden as groups via `window.SetMode(mode)`
    - the currently-active tab's own button is `:Disable()`d as a cheap
    "you're already here" indicator, rather than building a separate
    highlight texture. Window height bumped 590 -> 620 to fit the new
    tab row without pushing the existing details panel/Post button past
    the backdrop's bottom edge (same "estimate, bump if clipped"
    convention as every other fixed size constant in this project).
  - **The Bait Auctions tab is read-only for now** - its own row
    pool/list (`GetBaitRow`/`RefreshBaitTab`, right before
    `RefreshFlaggedWindow`'s own definition) just lists every live
    `baitCache` entry (icon, name, cheap price, normal price), sorted by
    biggest discount first, with no per-row action - stage 3 adds the
    actual Buy button. Deliberately a SEPARATE row pool/scroll frame from
    the Flagged tab's own (`GetRow`/`RebuildRows`) rather than reusing
    it, since the two tabs show fundamentally different data: live,
    selectable bag stacks vs. a read-only cache snapshot keyed by itemID
    with no bag location at all.
  - **Why the tab doesn't refresh itself live from `UpdateBaitCache`**:
    `UpdateBaitCache` runs inside the `scanFrame` event handler, defined
    far earlier in the file than `RefreshBaitTab`'s forward-declared
    local - calling it directly from there would hit the exact
    forward-declaration lexical-scoping gotcha this project has
    documented several times already (see the v2.37/v2.39 entries
    above). Worked around with a simple poll instead: whenever the Bait
    Auctions tab is the active one, the window's own `OnUpdate` calls
    `RefreshBaitTab()` every 3 seconds - cheap, and avoids needing to
    restructure where either function lives in the file.
  - **The watchlist management UI** (Options panel, right after the
    existing flagged-items list) reuses `AHQuickShared.
    BuildFlaggedItemsSection` pointed at `db.baitWatchlist` - that
    component only ever needed a `getFlagged`/`setFlag` pair, not the
    exclusive-flag registry, so a plain itemID set works here exactly
    like AH QuickVendor's grey-exclusion list and AH QuickSuggest's
    ignored-items list already do. A new "Bait Detection: ON/OFF" toggle
    button (mirrors `/qp bait on|off`) sits just above it.
    `PANEL_CONTENT_HEIGHT` bumped 1320 -> 1500 for the new section.
  - **Still not implemented**: any buying at all (stage 3) - the Bait
    Auctions tab's rows have no button yet, by design, since the actual
    purchase APIs (`C_AuctionHouse.StartCommoditiesPurchase`/
    `ConfirmCommoditiesPurchase`, `PlaceBid`) are still completely
    unused and unverified anywhere in this addon.
- **v2.49: bait detection stage 3 - buying, the final stage.** Each row in
  the Bait Auctions tab now has a "Buy All (bait)" button that buys out
  every one of that item's detected bait listings - per the user's
  already-answered design questions: all of them, not just the cheapest,
  and always behind a confirmation popup showing the real cost, with no
  additional spending cap beyond that popup. **This is the first time
  this addon has ever spent the player's gold automatically** rather than
  just posting/selling/mailing their own items - none of the APIs below
  have been used by this project before, and none have been verified
  against this private server; treat the first real in-game test of this
  stage with real gold as the actual verification, not this writeup.
  - **Commodities and individual item auctions need genuinely different
    purchase flows**, both built out from the start per the user's
    answered design question:
    - **Commodities** (`C_AuctionHouse.StartCommoditiesPurchase`/
      `ConfirmCommoditiesPurchase`) are a two-step API: `Start...`
      requests a live quote, which arrives via `COMMODITY_PRICE_UPDATED`
      - only then does the confirmation popup show, using THAT live
        server-quoted total (not AH QuickPost's own possibly-stale cached
        bait price), and only `Confirm...` actually spends anything.
        `pendingCommodityPurchase` tracks the one in-flight request, matched
        back to its quote by quantity (the assumed event signature,
        `COMMODITY_PRICE_UPDATED(quantity, unitPrice, totalPrice)`, is
        **unverified on this client** - if clicking Buy on a commodity
        bait listing never shows the confirmation popup, checking this
        event's actual argument order/count first is the right place to
        start, before assuming something else is broken). If the event
        never arrives, or arrives in a shape `OnCommodityPriceUpdated`
        doesn't recognize, `pendingCommodityPurchase` could otherwise
        stay stuck forever - an 8-second defensive timeout (`After(8,
        ...)`, matched by request identity so a later, different
        purchase doesn't get wrongly cleared) clears it and tells the
        player to retry instead.
    - **Individual item auctions** (`C_AuctionHouse.PlaceBid`) need no
      separate quote step - the cached `buyoutAmount` from the scan that
      flagged it as bait is already a known, authoritative, server-
      returned value, and `PlaceBid(auctionID, buyout)` both bids and
      wins immediately at that price. The confirmation popup shows
      immediately using that cached price; accepting it calls `PlaceBid`
      once per cached `auctionID` (collected back in stage 1's
      `GetListingTiers`), reporting a success/fail count afterward since
      another buyer may have already taken one mid-flight - each
      `PlaceBid` call is wrapped in its own `pcall` for exactly that
      reason, not because a Lua-level error is expected.
  - **Why the confirmation dialogs build one fully-formatted string
    instead of using `StaticPopupDialogs`' own `%s` template
    substitution**: that substitution only ever forwards two `text_arg`
    values (confirmed by every existing dialog in this project using at
    most 2 `%s`/`%d` slots), but these messages need 3-4 dynamic values
    (quantity, item name, total, unit price) - so `text = "%s"` with the
    whole message pre-built via `string.format` in the calling code is
    used instead, with the actual data (`itemID`/`quantity` or
    `auctionIDs`/`unitPrice`/`name`) passed as the 4th positional arg to
    `StaticPopup_Show`, read back as `OnAccept`'s 2nd parameter - the
    same `data`-passing convention `AHQuickShared.lua`'s own profile
    popups (New/Rename/Delete/Assign) already use, not a new pattern.
  - **`RefreshBaitTab`'s forward declaration had to move much earlier in
    the file than usual** (right before this buying section, not down
    near `RefreshFlaggedWindow`'s own forward declaration) - the buying
    code needs to call it (to refresh the tab after a purchase completes
    or a stale bait entry turns out to be gone) from code that runs
    lexically much earlier in the file than where it used to be declared,
    which would otherwise hit the exact forward-declaration scoping
    gotcha this project has documented several times already. The actual
    assignment (`RefreshBaitTab = function() ... end`, inside the Flagged
    window section) didn't move - only the empty declaration did.
  - **The commodity-purchase events (`COMMODITY_PRICE_UPDATED`,
    `COMMODITY_PURCHASE_SUCCEEDED`, `COMMODITY_PURCHASE_FAILED`) are
    registered on a brand-new frame, not added to the existing
    `scanFrame`** - `scanFrame`'s own `OnEvent` is defined earlier in the
    file than `OnCommodityPriceUpdated`/`RefreshBaitTab` exist, so adding
    a call to either there would hit the same scoping gotcha from a
    different angle. A separate frame, created after everything it needs
    already exists, sidesteps this entirely - same principle as the
    `RefreshBaitTab` forward-declaration move above, different mechanism.
  - Row height in the Bait Auctions tab grew 40 -> 58 to fit the new Buy
    button below the icon/name/price text.
- **v2.50: an estimated total cost shows everywhere bait buying comes up,
  not just inside the confirmation popup** - the user asked for this
  explicitly after v2.49 shipped. `GetBaitQuantity(info)` (new, right
  after `GetBaitInfo`) is the one place "how many units/listings would
  Buy All actually act on" is computed - a commodity's own quantity, or
  one per cached auctionID - shared by every display site so the number
  shown can never drift from what Buy All itself would do.
  - The Flagged tab's `baitText` line and each Bait Auctions tab row's
    `priceText` both now show `x<qty> at <price> each ... est. total
    <qty*price>`, not just the per-unit price - visible before the
    player ever clicks Buy, not only after.
  - For commodities specifically, there's also a visible gap between
    clicking Buy and the confirmation popup appearing (waiting on the
    live `COMMODITY_PRICE_UPDATED` quote) - `BuyAllBaitListings` now
    prints an immediate estimated total from the cached bait price the
    moment the purchase is requested, before that quote arrives. The
    popup itself still uses the server's own live-quoted total once it
    lands, not this estimate - this print is purely so the player sees
    a number right away instead of a silent pause.
  - Bait Auctions tab row height grew 58 -> 72 and `priceText`'s anchor
    changed from growing *up* off the icon's own bottom edge to growing
    *down* off the item name - the longer estimated-total text can wrap
    to two lines now, and the old bottom-anchored setup would have grown
    upward into the icon/name instead of taking more room below. The Buy
    button's own anchor moved down to match, to leave room underneath a
    two-line price block without overlapping it.
- **v2.51: "Didn't sell last time" tooltip note (AH QuickSuggest) for
  items mailed back from an expired, unsold auction.** User's own framing
  of the ask: tell them what didn't sell so they can CONSIDER vendoring
  it, but never restrict re-auctioning it - purely informational, same
  spirit as every other AH QuickSuggest note.
  - **Detection, not tracking the post itself**: rather than hook AH
    QuickPost's own posting code to remember what was listed, this
    watches the MAILBOX instead - `CheckMailboxForUnsoldReturns`
    (`AHQuickSuggest.lua`, registered on `MAIL_SHOW`/`MAIL_INBOX_UPDATE`)
    scans `GetInboxHeaderInfo`/`GetInboxItem` for mail that has an item
    attached, NO money attached, and a sender matching
    `AUCTION_HOUSE_MAIL_SENDERS` (currently just `"Auction House"` - this
    project's client is English-only so far; add other localized sender
    strings here if that ever changes). This combination is reliable
    because a SUCCESSFUL sale never mails the item back to the seller
    (it goes to the buyer) - only an expired, unsold auction does, and
    only without money attached (a sale mails money, never the item).
    This also means the note works even for items posted before this
    feature existed, and doesn't need to correlate with anything AH
    QuickPost itself remembers positing.
  - **Recorded per itemID, not per item instance** - ordinary items have
    no stable per-instance identity this addon can read (no accessible
    GUID), so `db.unsoldReturns[itemID]` is "at least N recent unsold
    returns of this itemID," not "this exact stack." Accepted as an
    honest limitation, same category as the Relic/stale-reference/
    GetRealmName-type gaps already documented elsewhere in this file -
    not worth chasing a per-instance identity for a purely informational
    note.
  - **Session-only de-dup (`seenUnsoldMail`), not persisted**: its only
    job is to stop the same still-sitting mail from being counted again
    on every later `MAIL_INBOX_UPDATE` while it's still unread/untaken -
    keyed partly by mailbox INDEX, which is safe here because the key
    only needs to stay stable while that exact mail stays at that exact
    index (true until it's taken/deleted); it doesn't need to be a
    globally stable ID. Never cleared, but self-bounded by the mailbox's
    own small capacity - not worth adding cleanup logic for.
  - **The note is checked independently of the existing upgrade/sell-
    value suggestion logic**, not nested inside either branch -
    `AddUnsoldReturnLine` runs unconditionally (after the usual `db.
    enabled`/`db.ignored`/own-bags/item-info-cached gates) right before
    `OnTooltipItem` branches into the gear vs. non-gear suggestion paths,
    since "this itemID recently failed to sell" is a fact independent of
    whether it's currently a useful upgrade or has resale value. Reuses
    the existing "vendor" preset (orange) and the box-merge system
    (`AHQuickShared.AddBoxedTooltipLine`/`HasOpenBoxThisPass`) - it can
    combine into the same box as a "Flagged for..." line or a normal
    suggestion, exactly like every other AHQuickSuggest/QuickMail/
    QuickVendor box already does.
  - **Dismissed via the EXISTING ignore key/list (`db.ignored`), not a
    new per-item flag** - deliberate reuse rather than adding a second
    per-item boolean table for a conceptually similar "stop telling me
    this" action. A new Options-panel "Clear Tracking" button
    (`AHQUICKSUGGEST_CLEAR_UNSOLD` popup) wipes `db.unsoldReturns`
    entirely for a clean reset, separate from the ignore list.
  - `/qs debug` gained one more printed line (the item's current
    unsold-return count) for consistency with the rest of that command's
    "show the real numbers" philosophy, even though this feature has no
    complex decision tree of its own to debug.
  - **Not yet verified in-game**: the exact sender string Blizzard uses
    for this specific mail on this client ("Auction House" is the
    assumed default) and whether this client's old-API mailbox ever
    attaches a small residual amount of money alongside the returned
    item in some edge case this heuristic doesn't anticipate. If the note
    never appears after a real unsold-auction return, check the sender
    string actually used (e.g. via `/dump GetInboxHeaderInfo(1)`) before
    assuming something else is broken.
- **v2.52: two fixes, reported together - the Bait Auctions tab didn't
  populate from an ordinary browse search, and a suggestion box's
  right-aligned diff value could render outside its own border.**
  - **Bait Auctions auto-discovery.** The user explicitly didn't want to
    have to search at all - "the only action from the user being one to
    choose to buy them or otherwise." Root cause of "searching all
    auctions doesn't populate the list": the Browse tab's own
    `AUCTION_HOUSE_BROWSE_RESULTS_UPDATED` event only ever gives a
    one-row-per-item SUMMARY (cheapest price, total quantity) - never the
    per-listing depth `DetectBaitTier` needs (at least two distinct price
    tiers to compare), which only a per-item `ITEM_SEARCH_RESULTS_UPDATED`/
    `COMMODITY_SEARCH_RESULTS_UPDATED` query (what `StartLiveScan` already
    sends) provides. Browsing was never going to detect bait directly -
    `scanFrame` simply never saw it at all, since nothing was listening
    for that browse event in the first place.
    - Fix has two parts, both in `AHQuickPost.lua`, right after
      `StartLiveScan`'s own definition: `EnqueueBrowseResults` (new) reads
      `C_AuctionHouse.GetBrowseResults()` on every
      `AUCTION_HOUSE_BROWSE_RESULTS_UPDATED` and feeds each distinct
      itemID into a new ephemeral, deduped FIFO queue (`browseQueue`/
      `browseQueued`, session-only, capped at `MAX_BROWSE_QUEUE = 300` -
      not persisted to `db.baitWatchlist`, since the user didn't ask for
      every browsed item to permanently join their curated watchlist).
      `watchlistTicker`'s existing round-robin scanner (stage 2, v2.48)
      now drains this queue FIRST each tick, before falling back to the
      watchlist - so a per-item deep scan (and therefore real bait
      detection) runs automatically for everything a browse turned up,
      still one scan at a time, same throttle as before.
    - Second part: `StartAutoBrowseQuery` fires `C_AuctionHouse.
      SendBrowseQuery` with an empty/no-filter search automatically on
      `AUCTION_HOUSE_SHOW`, so the player doesn't even need to run a
      browse search manually - opening the Auction House alone now seeds
      the queue above with everything currently listed. **Unverified on
      this client**: `SendBrowseQuery`'s exact filter-table shape (built
      the same defensive way this project's existing search queries
      already are - raw numeric `sortOrder`, not an `Enum.*` constant,
      since this client's enum availability is uncertain) - if the tab
      stays empty with detection on and no watchlist items, confirm this
      call fires without error before assuming the queue/scanner is at
      fault.
  - **Suggestion box right-edge overflow, fixed for good (not another
    round of the v2.24-2.31 flicker saga - no timer, no extra Show()
    call).** User's screenshot showed a boxed tooltip line's "vs. Vendor:"
    diff value rendering well outside the box's own right border, with a
    visible gap of plain tooltip background between them. Root cause:
    `UpdateBoxFrame` (`AHQuickShared.lua`) sized the box's background via
    `bg:SetSize((tooltip:GetWidth() or 200) - 16, height)` - a WIDTH
    NUMBER computed once, at the moment of our own render. A diff row's
    right-aligned value (`tooltip:AddDoubleLine`'s right column) is
    always live-anchored by Blizzard's own tooltip template to the
    tooltip's REAL right edge - which can still grow wider after our own
    box renders, if some other addon's postcall appends more (and wider)
    content afterward (the reported screenshot showed Forever Leveling
    BiS's own separate box plus several extra lines below ours - exactly
    that case). This project already knew and accepted this as a "rare,
    cosmetic risk" (see the v2.31 entry above) in exchange for eliminating
    a worse flicker bug - but it's not actually rare in practice once
    another tooltip addon reliably adds wide content after ours, and it
    looks broken, so it was worth an actual fix rather than leaving it
    accepted.
    - **Fix**: `bg`'s right edge is now a live anchor
      (`bg:SetPoint("TOPRIGHT", tooltip, "TOPRIGHT", -8, 0)`) instead of a
      `SetSize` width, with only `SetHeight` left as an explicit
      dimension. A region anchored by two corner points (here: `TOPLEFT`
      to our header FontString, `TOPRIGHT` to the tooltip's own edge) is
      kept correct by the UI engine's own layout pass every single frame,
      automatically - unlike `SetSize`/`SetWidth`, which is a one-time
      snapshot. This means our box's right border now tracks the SAME
      live tooltip edge the diff value's own right column is anchored to,
      so the two can never drift apart again, no matter how much wider
      the tooltip grows after our own render - with zero new code running
      on any later frame, so none of the v2.24-2.31 flicker mechanisms
      (which were all specifically about re-running OUR OWN render logic
      later) apply here at all. The four border edge textures needed no
      change - they already anchored to `bg`'s own corners rather than a
      width number, so they inherit `bg`'s now-dynamic width for free.
- **v2.53: a scan-status progress bar, and the Bait Auctions tab now
  populates/counts itself in the background regardless of which tab is
  active.** Follow-up to v2.52's auto-discovery: the user wanted to be
  able to tell when the auto-triggered scan finishes, and for detected
  items to already be sitting in the list "for the user to review"
  without needing to babysit or switch tabs to find out.
  - **Progress bar**: `browseScanTotal`/`browseScanDone` (new, right next
    to `browseQueue` in `AHQuickPost.lua`) count "how many itemIDs has
    this AH visit's auto-discovery queued so far" vs. "how many has the
    ticker gotten to" - `done` increments the moment an item is dequeued
    and handed to `StartLiveScan`, an approximation of "fully scanned"
    rather than a confirmed round-trip against the real search-results
    event (tracking that would need per-item completion bookkeeping this
    feature doesn't otherwise need). Both reset - to `#browseQueue`, not
    flatly to 0, so a non-empty leftover queue from a previous visit this
    session can't make `done` outrun `total` - only on a genuinely NEW
    scan pass (`StartAutoBrowseQuery`, i.e. every `AUCTION_HOUSE_SHOW`),
    not on every single browse-results event, since later events during
    the same visit are more of the SAME pass streaming in, not a new one.
  - `RefreshScanStatus` (another forward-declared-early local, same exact
    reason/pattern as `RefreshBaitTab` in the v2.49 entry above - the
    counters live and get updated lexically long before
    `CreateFlaggedWindow` exists) starts as a real no-op function, not
    nil - scanning can start before the window itself is ever created
    (auto-show off, player hasn't opened it manually yet), so a bare nil
    local would error on the very first call rather than just quietly
    doing nothing.
  - The status text + `StatusBar` sit in `CreateFlaggedWindow` between the
    tab buttons and `countText`, parented to `window` directly (not
    either `flaggedModeFrames`/`baitModeFrames` group) so they stay
    visible no matter which tab is active - this is reporting on the
    whole window's own background scan, not either tab's own content.
    Window height bumped 620 -> 650 to fit the new row pushing everything
    below it down (same "estimate, bump if still clipped" convention as
    every other fixed size constant in this project).
  - **Bait Auctions tab now refreshes unconditionally**, not just while
    it's the active tab - `RefreshBaitTab`'s existing 3-second poll
    (`window`'s own `OnUpdate`, added in v2.48) no longer gates on
    `window.mode == "bait"` first. This is pure texture/text/anchor work,
    harmless to do while the tab's own frame is hidden, and means the
    list is already current by the time the player switches over, not
    starting to populate only at that moment.
  - **Live count on the tab button itself** (`"Bait Auctions (3)"`, or
    plain `"Bait Auctions"` at zero) - `window.baitTabButton` is now
    stored on the window (previously a function-local only) so
    `RefreshBaitTab` can update its text directly, giving the player a
    passive signal there's something to review without needing to
    actually switch tabs to find out.
- **v2.54: AH QuickSuggest now shows a value line on EVERY qualifying
  item, including genuine keepers - not just ones worth selling.**
  Reported with a screenshot of "Ragged John's Neverending Cup" (a
  trinket Forever Leveling BiS itself scored "Best in Slot", +36.6/+34%)
  that got no AH QuickSuggest box at all. Investigated via `/qs debug`
  reasoning rather than assumed broken: the item genuinely IS a useful
  upgrade by this addon's own heuristic too (matching BiS's independent
  verdict) - AH QuickSuggest was correctly staying silent on a keeper, by
  its original design ("only ever speaks up to suggest selling something
  NOT worth keeping"). Asked the user directly which of two things they
  wanted before changing anything (same "confirm which of these it is
  before changing anything - don't assume it's a bug" caution as the
  still-unresolved v2.46 case above): verify via `/qs debug` that this was
  working as designed, or deliberately widen the feature's scope to show
  value info on every item regardless. They chose the latter.
  - `AddSuggestionLine` gained an optional `isKeeper` parameter (gear path
    only - non-gear has no "upgrade" concept, so it's always falsy there).
    `OnTooltipItem`'s gear branch no longer `return`s (show nothing) when
    `IsNotUsefulUpgrade` says the item IS useful - it now calls
    `AddSuggestionLine` with `isKeeper = true` instead, which shows the
    exact same value computation as a real suggestion would, just with
    neutral "Worth keeping" wording and no action-key hint (nothing is
    actually being suggested, so a key to press would be misleading).
  - **Also fixed a related, previously-silent gap while making this
    change**: an unbound item with NO live Auction House data at all used
    to show "Suggestion: Auction House" (or, now, "Worth keeping") with
    literally no value line beside it - the vs.-Vendor diff was the only
    value ever shown for an unbound item, and it simply didn't exist yet
    without market data. Now falls back to showing the vendor price alone
    in that case (same fallback the soulbound branch already had),
    consistent with the user's "always show vendor/auction value" ask -
    previously this was treated as acceptable ("no data yet - the line
    just doesn't show"), but that acceptance was really about the
    *comparison* being unavailable, not about dropping the vendor price
    too.
  - `/qs debug`'s final verdict line reworded to match
    ("...'Worth keeping' (value info only, no action) should show"
    instead of implying nothing shows at all).
- **v2.55: the "Didn't sell last time" note (v2.51) wasn't appearing for
  real unsold-auction returns - reported by the user after collecting a
  couple of items back from the mailbox that were definitely unsold
  auctions.** The v2.51 writeup already flagged this exact risk as
  unverified: `AUCTION_HOUSE_MAIL_SENDERS` only ever had `"Auction House"`
  in it, an assumption this private "Forever" server may not actually
  use. Since the items were already fully collected into bags by the time
  this was reported, the mail itself is gone - there's no retroactive way
  to detect those SPECIFIC returns (`CheckMailboxForUnsoldReturns` only
  ever reacts to mail still sitting in the live inbox; it was never meant
  to be a persistent log of past posts, see the v2.51 design rationale
  above) - so this fix is about every FUTURE occurrence, not those two
  items.
  - `CheckMailboxForUnsoldReturns` now also diagnoses the gap instead of
    silently missing it: any mail shaped exactly like an unsold return
    (an item attached, no money, no COD) but from a sender NOT in
    `AUCTION_HOUSE_MAIL_SENDERS` now prints the real sender name/subject
    to chat once per distinct sender+subject (deduped via a separate
    `seenUnknownItemMail` table, so it doesn't spam on every
    `MAIL_INBOX_UPDATE` while the mail sits unread). Next time this
    happens, the real sender string this server uses will show up in
    chat with no `/dump` needed - add it to `AUCTION_HOUSE_MAIL_SENDERS`
    once known. A real false positive (an ordinary player gift with no
    money attached) is possible but unlikely, given how specific "item
    attached, zero money, zero COD" already is.
- **Don't forget the CurseForge packaging step** (see "CurseForge release
  process" above) - adding this file as a fourth one was the exact mistake
  that's bitten this project twice before; `AHQuickSuggest.lua` was added
  to `.github/workflows/curseforge-release.yml`'s `cp` line in the same
  change that added it to the `.toc`, specifically to not make it a third.

## Known UI/compatibility limits

- The bag-slot flag overlays (a small gold dot for AH QuickMail, bottom-
  right; a small red dot for AH QuickVendor, bottom-left - different
  corners so both can show on the same item) only work on Blizzard's
  default container buttons, or bag addons that still reuse Blizzard's
  button update code/mixins (`ContainerFrameItemButton_OnUpdate` or
  `ContainerFrameItemButtonMixin.Update`, both hooked). It cannot work on a
  fully custom-drawn bag UI - there's no general WoW event for "an item
  icon was drawn" to hook. The "Flagged for Mail"/"Flagged to Vendor"
  tooltip lines are the one guaranteed-to-work indicator regardless of bag
  addon - still unconfirmed whether the dots render at all in the user's
  actual bag UI (a prior ask for which bag addon they use went
  unanswered); don't assume the overlay works for them without asking.
