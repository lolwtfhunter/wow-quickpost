# AH QuickPost - project notes

WoW addon with three independent features: AH QuickPost (Auction House
posting), AH QuickMail (flag items anywhere, quick-mail them to an alt),
and AH QuickVendor (flag items anywhere, auto-sell them to a vendor). See
README.md for what the addon actually does. This file is operational notes
for working on the repo itself, not user-facing documentation.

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
  it's been caught twice already (once missing `AHQuickMail.lua`, once
  missing `AHQuickVendor.lua`) because the step predated those files. Keep
  it in sync with the `.toc`'s file list every time a new source file is
  added - this is a recurring mistake, double-check it explicitly.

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

## Profiles (all three modules)

`AHQuickPost.lua`, `AHQuickMail.lua`, and `AHQuickVendor.lua` each have
their own independent, hand-rolled profile system (no shared code between
them, per the no-cross-dependency rule below) with the same shape:

- `rootDB.profiles["Name"] = { ...settings... }` - the actual settings
  table each module's code reads/writes (`db.duration`, `db.recipient`,
  etc.) is one of these, not `rootDB` itself.
- `rootDB.charProfile["Name-Realm"] = "ProfileName"` - which profile each
  character uses. This lives in the account-wide DB (not a per-character
  SavedVariable), specifically so a profile can be assigned to a
  character that isn't even logged in right now - the Options panel's
  "Assign profile to character" box writes directly into this map.
- `rootDB.defaultProfile` - which profile a brand-new (never-seen) character
  starts on.
- `rootDB.knownChars` - every character name that has ever logged in with
  the addon, auto-tracked, used only to populate the Options panel's
  character list.
- The module-local `db` variable is a plain Lua upvalue, declared once
  with `local db = rootDB.profiles[...]` and later *reassigned* (not
  re-declared) by `SwitchProfile`/`DeleteProfile`. Every function defined
  below that point that references `db` sees the switch immediately,
  because Lua upvalues are live references to the variable slot, not
  snapshots - this is what makes switching profiles take effect with no
  `/reload`. If you ever add a new top-level `local db = ...` anywhere in
  any of the three files, you'll break this (it'd shadow the upvalue
  instead of reassigning it) - don't.
- The Profiles section's UI is a Blizzard `UIDropDownMenuTemplate` dropdown
  (`UIDropDownMenu_Initialize`/`_SetText`/`_CreateInfo`/`_AddButton`) that
  lists `GetProfileNames()` and calls `SwitchProfile` on selection, plus a
  row of plain buttons (New/Rename/Delete/Make Default/Assign to
  Character) that each open a `StaticPopupDialogs` entry (editbox or
  confirm-only) instead of a permanent inline text box - this is what
  keeps the panel to one dropdown + one button row rather than a sprawl of
  always-visible controls. The three files' dropdown frames and
  `StaticPopupDialogs` keys are all prefixed per-module
  (`AHQuickPostProfileDropdown`/`AHQUICKPOST_*_PROFILE`, `AHQuickMail...`,
  `AHQuickVendor...`) since both namespaces are global and would otherwise
  collide. The dialogs are registered inside `BuildProfileSection` itself
  (not at file scope) specifically so their `OnAccept`/`OnShow` handlers
  can close over `notifyChanged`/`Refresh` directly.
- **This client's popup skin exposes the StaticPopup edit box as
  `self.EditBox` (capitalized), not the lowercase `self.editBox`** that
  `OnShow`/`OnAccept` handlers reference on most clients - confirmed via an
  in-game error (`attempt to index field 'editBox' (a nil value)`) whose
  traceback showed `Blizzard_StaticPopup_Game/GameDialog.lua`, this
  client's revamped popup template. Fixed by a small per-file
  `GetPopupEditBox(self)` helper (`return self.EditBox or self.editBox`)
  used everywhere a dialog needs its edit box, instead of `self.editBox`
  directly - keep using that helper in any new dialog added later, on any
  of the three files.
- Every settings panel also has a "Save Settings" button at the bottom.
  It's not load-bearing - every setting already writes to `db` the instant
  it's set (click, Enter, or tab-away) - it exists only to force-commit
  whatever's still sitting in a text box that hasn't fired its commit event
  yet, and to print an explicit confirmation naming the active profile and
  character. Keep this pattern (and the button) in any new module added
  alongside these three.

## Default keybinds already in use

Pick an unused key for any new per-item flag/action: `END` (QuickPost's
post key), `HOME` (QuickMail's flag key), `DELETE` (QuickVendor's flag
key). All three are only ever auto-assigned once, the very first time that
binding has never been set (`rootDB.defaultBindSet` guards it per module),
and the player can always rebind them anyway - but a clashing *default*
would silently overwrite one of these on first login for a new module.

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
