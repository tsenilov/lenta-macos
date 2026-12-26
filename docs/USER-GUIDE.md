# Lenta user guide

**English** · [Русский](USER-GUIDE.ru.md) · [Project](../README.md)

**Lenta 0.5.46 · build 66**

[Shortcuts](#2-open-select-and-paste) · [Smart collections](#smart-collections) · [Privacy](#9-pause-exclusions-and-retention) · [Google Drive](#10-connect-google-drive-and-another-mac) · [Updates](#13-permissions-and-updates)

## 1. Start with local history

1. On macOS 14 or later, download the app ZIP and SHA256SUMS from the [latest published release](https://github.com/tsenilov/lenta/releases/latest). Open Terminal in the folder containing both files and run `shasum -a 256 -c SHA256SUMS`. Continue only if the ZIP passes with `OK`.
2. Unzip the app, move `Lenta.app` to Applications and open it. If macOS cannot verify the developer, read the [first-launch instructions](../README.md#install) or [build from reviewed source](../CONTRIBUTING.md#build-the-app).
3. Choose **Start recording**. Copy a test sentence, press **⌃⌘V**, select the card and press **Return**. If prompted, finish with **⌘V**.

Local history works offline without an account. [Update checks](#13-permissions-and-updates) contact GitHub by default. Google Drive is optional.

![Cards on the Lenta shelf](media/en/panel-light.png)

On the first regular launch from Applications, Lenta enables launch at login. Lenta stays in the menu bar at login without opening history. To turn it off, go to **Settings → General → Launch Lenta at login**. If approval is required, use the button to open System Settings. Each Mac remembers its own choice.

Lenta captures text, links, supported rich-text formats, images and PDFs. Text is
limited to 2 MB; the supported binary payload is limited to 100 MB in total per capture. Files
other than supported images/PDFs are not general-purpose attachments. Multiple
Finder images become separate cards. Text and several pictures copied together
can form one compound card when the source supplies the actual data.

For a file URL inside `Library/Containers` or `Library/Group Containers`, Lenta uses
only image or PDF data supplied on the same clipboard item. A private path alone
does not create a card. You can save the file to an ordinary folder and copy it in Finder.

Use app exclusions and pause recording for content you do not want remembered.
Concealed/transient password-manager clipboard markers are ignored, but ordinary
unmarked text cannot reliably be identified as a password.

## 2. Open, select and paste

| Action | Default shortcut | Where / status |
|---|---|---|
| Open shelf | ⌃⌘V | Global |
| Open Settings | ⌘, | When Lenta is active, or choose Lenta → Settings… |
| Close Settings | ⌘W | When Settings is the active window. Lenta keeps running |
| Quick search | ⌃⇧⌘V | Global |
| Open favorites | ⌘⌥⇧F | Global |
| Pause/resume recording | ⌘⌥⇧P | Global |
| Paste selected card | Return | Shelf |
| Paste plain text | ⇧Return | Shelf, when the card contains text |
| Paste card 1–9 | ⌘1–9 | Shelf |
| Paste card 1–9 as plain text | ⇧⌘1–9 | Text-bearing cards |
| Preview | Space | Selected card |
| Focus search | ⌘F | Shelf |
| Hide/show sidebar | ⌃⌘S | Shelf |
| Sequential paste, newest first | ⌃⌘B | Global |

Arrow keys select cards; double-click pastes. Space inside the search field types
a space. Click a card to leave text entry. Escape closes the shelf/preview.
**Settings → Shortcuts** lets you change the shelf shortcuts. The two Settings
menu commands above have no entries there. Use digit 1 to set the modifiers
for slots 1–9. Lenta checks for duplicates among the configurable shortcuts. Physical key labels stay Latin when
using the Russian keyboard layout.

Automatic paste waits for the destination to regain focus and for you to release the shortcut keys. On macOS 27.3 or later, **General → Auto-paste** offers two choices. **Allow for All Apps** opens **System Settings → Privacy & Security → System & App Protection Override**, where you can add Lenta and confirm the system-wide grant. To grant access to specific destinations, choose **Choose Apps** in the macOS dialog, then select **At Any Time** beside each desired app for recurring use. [Apple’s explanation of these permissions](https://support.apple.com/en-us/149699).

Earlier macOS versions use Accessibility. If access or the app’s Paste command is unavailable, Lenta copies the card for manual pasting with ⌘V. An image/PDF-only card is not replaced
with its filename by a plain-text shortcut.

If Lenta detects that the target window changed before a paste, the card stays on the clipboard. Select the intended window and press ⌘V. When macOS does not identify a window, Lenta can check only the target application.

## 3. Adjust the shelf

Open the shelf by moving the pointer into a screen corner. Choose an unused corner, a delay and an optional ⌥ modifier in General. This is off by default. The same corner applies to each display. Leave the corner and enter it again to trigger another opening.

In **Settings → General → Appearance**, the default theme follows the system. Open the theme menu to preview the cards. Choose **Golden Gate**, **Eleven** or **Cinnamon Bun** to change the palette, typography and corner shapes immediately. Existing theme choices carry over.

Shared settings sync your choice, including a return to the system appearance, between Macs that support themes. Light mode, dark mode and increased contrast follow each Mac’s settings. Restoring clipboard history leaves your theme alone. Restore a settings backup to recover a saved theme.

Drag the top edge or use the height slider in General settings. Height is 25–50%
of the screen; card width stays fixed. New installs start near square cards;
resizing changes their height. **Default size** resets the shelf height.
The button next to Lenta collapses/restores the sidebar.

Drag the sidebar's right edge to
change its width. Collapsing keeps a 56-point icon rail with clickable History,
Favorites, device and collection destinations, plus Settings pinned at the bottom.
Hover to see a destination name; the current section is highlighted. History,
Favorites, devices and collections share one scrollable list in both sidebar modes.
Settings and status stay below a divider at the bottom. Expand restores the chosen
full width. The shelf, sidebar and settings use native macOS overlay scrollbars
without an opaque gutter. The horizontal indicator has its own lane below the cards.
A regular mouse wheel over the card viewport scrolls it horizontally; over the
sidebar it scrolls the whole destination list vertically. Trackpad axes remain native.
The optional mouse module’s own smoothed wheel frames also follow this routing.

Available settings are visible on their pages. Press **⌘F** to focus the local search in the left pane. Type “plain text”, choose the paste action or slots 1–9 with the arrow keys and press **Return**. The matching row is highlighted without starting shortcut recording. General queries still lead to groups. Escape clears the search.

Hover over **?** next to a settings group for a short tip. Click **?** for the full explanation. Press Esc or click outside to close it.

## 4. Preview and compound content

Press Space, click the magnifier, use the card menu, or hold the left mouse button
on a card for about half a second. Starting a drag cancels the hold. You can resize the preview window.

For text, links and code, you can start typing immediately. Space inserts a
space and Return starts a new line. Choose **Paste** (⌘↩) to send the result
to the original app or **Copy** to put it on the clipboard. Edited text is
sent as plain text. The original card stays intact. To create a separate card,
choose **Text → Edit a copy…** from the original card’s menu.

After editing in preview, choose **Save all text as a new card** to add the entire edit to history as plain text, even if only part is selected. The clipboard stays intact. If sync is on, the new card will reach your other Macs.

Select part of the text and choose **Paste selected** (⌘↩) or the copy button.
Both actions use just the selection. Click in the text to clear the selection
and work with the entire card again.

Press **⌘F** to highlight matches. Use **⌘G** and **⇧⌘G** to move between them.
Escape closes the search bar first. Search preserves your selection. You can navigate the first 5,000 matches.

Press **⌥⌘F** or expand the arrow in the search bar. Replace one match or all matches. Leave the replacement empty to delete the matched text. **⌘Z** undoes a bulk replacement in one step. Narrow your search if there are more than 5,000 matches. Edits stay in the preview and leave the original intact.

Lenta automatically detects Swift, Python, JavaScript, TypeScript, SQL, JSON
and Shell in short code snippets. Syntax colors appear only in the preview.

To paste a link without known tracking parameters, choose **Text → Paste clean
link** in the card menu. This option appears when Lenta recognizes parameters
such as `utm_source` or `gclid`. The original link stays in history.

Escape closes the preview and discards the draft. Space also closes read-only
previews. Photos fit inside the window without cropping.

A compound card shows its text and supplied pictures together. If HTML supplied
only remote image URLs, Lenta explains the missing pictures rather than fetching
them automatically. Plain-text paste uses the text part only.

In an ordinary image preview, the text-selection button starts system Live Text
on supported Macs. Recognition runs on demand. Background searchable OCR is a
separate option described below.

Live Text in the image preview stops when you turn it off or close the window. After an error, turn it off and on to retry.

## 5. Favorites, collections and ordering

After you automatically paste the same card twice, **Frequently pasted** appears
in the sidebar. It shows up to 20 cards, with recent pastes first among ties.
Lenta keeps counts on this Mac for the 256 most recently used cards. Copying
and pressing ⌘V manually do not count. To start over, right-click the section
and choose **Reset paste counts**. Your cards stay in history.

Right-click a card and choose **Rename…** to give it a searchable title of up to 120 characters. Clear the title to remove it. Only the original content is pasted. **Pin** moves a card to the top of the history of the Mac where it was copied. On other Macs, it stays in that device’s section and does not appear in local History. **Unpin** returns it to its regular position. Turn on **Keep repeated copies separately** in General to create a new card for each copy. By default copying the same content on the same Mac updates its existing card.

### Smart collections

![Search for Berlin within the Tickets collection](media/en/smart-search.png)

1. Choose links, the past week and all apps to see links copied in any browser. To limit the collection to one browser, select it as the source.
2. Choose **Save as smart collection…** in Filters and name it. You can also use **+ → Smart collection…** in the sidebar.
3. Check the match count at the bottom of the editor. It includes all loaded histories across devices, even if you opened the editor from Favorites.

   Click the count for up to three recent matches by copy time. Links show the domain without query parameters. Close the examples to keep editing.
4. Open the collection and enter a narrower search, such as “Berlin” inside “Tickets”. The search field and temporary filters refine the results while keeping the saved rule intact. Clear the field or press Esc. If multiple cards are selected, the first Esc clears the selection.
5. To change the rule, use the edit button near the result count or right-click the collection. Relative dates roll forward automatically.

If another Mac changes or deletes the smart collection while you edit it and that change arrives before you save, accept it or save your draft under a new name.

In the smart collection editor, select multiple source apps from **Application**. Open **Advanced** to enter comma-separated domains such as `example.org, example.net`. Subdomains match too. Exclude `ads.example.org` to skip advertising links. You can also exclude apps.

Choose **All conditions** to require every filter, or **Any condition** to match just one. Search text and exclusions always apply. Earlier versions preserve advanced rules when syncing. Viewing their results requires 0.5.37 or later.

Deleting the rule keeps the cards. Matching a smart collection does not prevent automatic cleanup. Pin, favorite or move a card into a regular collection to keep it. Rules, including their search text, sync with collections even on a Mac with independent settings.

When you enter a collection name, Lenta trims spaces and line breaks at both ends.
Spaces within the name stay as entered.

Click a star or drop a card on **Favorites**. Create a collection with the plus
beside **COLLECTIONS**. Its context menu can rename, clear or delete it. Renaming
preserves membership, color and ordering. Deleting a collection keeps its cards.

Reorder cards in this Mac's history, favorites or a collection. The line/gap
indicates before/after insertion, not nesting. Manual card order is local to each
Mac. **Newest first** switches to newest-first without forgetting manual order;
**Restore my ordering** restores it. Collection catalog/order is synchronized.
New cards not yet in a manual order appear first.

Clearing favorites removes stars. Clearing a collection removes membership.
Clearing history protects favorites and cards in collections. These differ from
explicitly deleting a card; read the confirmation for the chosen action.

## 6. Search and filters

In **Settings → Privacy → Spotlight search**, choose This Mac, Favorites, or All devices, then enable showing cards in macOS search results. This setting is local to each Mac and starts off disabled. Press ⌘ Space and enter a query. Selecting a card opens Lenta’s preview. The local system index updates after deletion, scope changes, and disabling the integration. Very long cards are indexed partially. Recognized image text is available when OCR is enabled. Favorites may include cards from all devices. When a field contains only a recognized HTTP or HTTPS URL, Spotlight receives the address without the username, password, query or fragment. The full URL stays in the card. Links embedded in longer text or OCR passages may remain visible. Very long URLs may be omitted.

**⌃⇧⌘V** opens Quick search. Use Up and Down to select a card, Return to paste into the previous app and Escape to close. The first 100 matches are shown. Change the shortcut in Shortcuts settings. Use the scope menu to search everywhere, in favorites, in a regular or smart collection, or in a device’s history. Matches are highlighted.

Hover over a result and click the magnifying glass, or press **⌘Y** for the selected card. If the match is in the text, preview scrolls to it and highlights it. **⌘↵** pastes the full text unless you select a passage yourself. Close the preview to return to your search. **⇧↵** pastes plain text by default and follows the binding in Shortcuts.

Right-click a supported URL with tracking parameters and choose **Paste clean link**. The original card stays intact. **Return** still pastes the original URL.

If there are no direct matches, search tries the other keyboard layout, Russian or English. Your typed query stays unchanged.

If there are still no results, choose **Search for all words**. For example, “Berlin 7842” finds “Booking 7842, flight to Berlin”. All words must occur on the same card and can span its title, source and recognized text. This option is available for 2–16 words up to 1,024 bytes. Saved rules stay intact. Choose **Search for phrase** or change the query to return to phrase search.

In Quick search, open the scope picker and type part of a name. Use the arrow keys and Return to choose a collection or Escape to cancel. Your original search stays intact. If the selected scope has no results, you can choose **Search everywhere**.

Choose **Copied around the same time** from a card’s menu on the shelf to see up to two copies before and after it on the same Mac, regardless of filters. Click a row to preview it or press Escape to return. Merged duplicates use their latest copy time.

Search spans all loaded histories, favorites and collections. Each card appears once. Click the current collection, Favorites or Mac next to **Everywhere** to narrow results without retyping. Clearing the query restores the default scope. In a smart collection, your query refines the saved rule.
Select a section to clear the query or use the arrow in the search field to restore it.
Long text searches run in the background even in small libraries.

The filter menu restricts type, source app and copy period (all/day/week/month).
Active filters remain effective until reset. With no query, they narrow the
selected section. During search they apply within the chosen scope. OCR matches are
included only if the local OCR index is enabled and the card has been indexed.

If an image within the search filters still needs OCR, Lenta shows
**Image search results are still incomplete**. Existing matches stay visible,
and matching images appear as their text becomes available.

Large histories are searched in the background. Wait for the results before using a slot or paste shortcut. A new search cannot paste an item from the previous results.

## 7. Multiple selection and sequential paste

Right-click a text card and open **Text**. **Edit a copy…** creates a new text card and preserves the original. **Transform and paste** changes case, trims whitespace, sorts lines or joins them.

Use `{{date}}`, `{{time}}` or `{{clipboard}}` in a card and choose **Paste as template…**. Substituting clipboard text requires confirmation and replaces the clipboard with the result. Regular paste keeps the variables literal.

For custom fields, try `Hello {{name}}, the total is {{amount}}.` Pasting as a template prompts for up to eight distinct values. Fill in repeated fields once. Your input leaves the template unchanged.

If a card contains just an email address, phone number or street address, the **Text** menu offers a matching action. Choose it to compose a message, confirm a call or view a map. Detection happens on your Mac.

Select multiple cards and choose Actions → Paste text with separator. Choose a new line, comma and space, tab, space, semicolon or custom separator. An empty separator joins the fragments directly. Cards follow the displayed order and keep internal line breaks. Escape clears a group selection first.

Changing the query or filter clears the previous multi-selection. When navigating cards, an arrow selects a single card for paste. Batch deletion uses the selection captured when its confirmation opened.

Command-click adds/removes a card; Shift-click selects a range. With card focus,
⌘A selects all shown cards. **⌘V pastes selected cards together** into the previously
active application; Return/the configured paste shortcut also uses the selection.
Or press ⌘C, focus a destination, and use ordinary ⌘V there. While editing the search
field or a collection name, standard text editing keeps its normal behavior.

Selected cards use display order. Text cards become one joined fragment, separated
by a blank line; available RTF formatting is retained. Image/PDF-only selections
provide separate items/file URLs. Mixed text and attachments provide one rich
RTFD document with a plain-text fallback. The receiver chooses supported formats;
a plain-text field cannot receive an image attachment.

Drag the body of any selected card to move the selection together. The drag badge
shows the number of cards. Text is a joined fragment; image/file groups carry
multiple native drag items. Internal drops retain all selected card identities.
The selection toolbar still supports favorites, collections and explicit deletion.
Bulk deletion includes selected favorites, asks for confirmation and synchronizes.

To fill several fields, select 2–1,000 cards and choose **Actions → Paste one at a time**. Cards follow their order on screen. Focus the first field and press **⌃⌘B**, then move to the next field and repeat. Use the sequential paste menu to check the next card, see how many remain or cancel. Copying in another app resets the sequence.

The **Next** label marks the next card in a manual queue when it is on screen. The shelf keeps its scroll position.

**Sequential paste is a separate global shortcut: ⌃⌘B by default**, customizable in
Shortcuts settings. Copy normally; no collection mode needs enabling. Copy A, B, C,
then focus a destination: repeated ⌃⌘B sends C, B, A. The first command freezes the
current local history order; touches caused by pasting cannot reorder it. A new
observed external copy restarts the sequence. Lenta's own clipboard writes do not.

The small history control shows the remaining count and next card. Its menu can
restart from the newest item. An exhausted sequence does not silently cycle.
Failed/cancelled event delivery does not consume a card, and late callbacks from
an older sequence cannot consume a new occurrence. A sent event is not proof that
the receiving app accepted the content. Clipboard changes before event delivery
cancel that paste instead of sending unexpected content.

The sequence is transient, local and limited to 1,000 entries. Repeated copies
observed during the current process stay separate even when history deduplicates
them; after restart, the existing saved history supplies the fallback order.
Normal recording, exclusions and concealed clipboard rules still apply. The
clipboard monitor currently samples about every 450 ms: intermediate copies
overwritten between samples cannot be recovered.

## 8. Drag into another application

Drag a card to an app that accepts its formats. A receiver may choose
text, the image/file URL or compound RTFD. A text-only field will not accept an
image attachment. The source card remains in Lenta.

Lenta copies image and PDF data directly. For an app that requires
a file URL, drag the card or copy a card originally captured as a file. If the
receiver requests a file URL, Lenta creates a plaintext file in a private
temporary directory and schedules cleanup after about 10 minutes. The receiver
can keep its own copy. Ordinary previews do not create these files.

Hold Control while dragging a card or selected group
up beyond the shelf. The shelf hides to uncover a lower destination field.
Cancel with Escape to restore the shelf.

## 9. Pause, exclusions and retention

Right-click Pause on the shelf or use the menu bar to pause until local midnight or until manually resumed. A pause symbol appears in the menu bar while recording is off.

The pause menu offers 5/15/60 minutes and automatic resume; the timer survives sleep
and restart. Copies made while paused are not imported afterwards.

Right-click a card to exclude its source app from recording. This is available for local cards when Lenta can match an identifier to an installed app. Check the app name, identifier and scope before confirming. Lenta infers the source from the active window, which can be inaccurate. Only future copies are affected. Shared settings apply the rule to other participating devices after sync.

No apps are excluded on a fresh install. Existing exclusions are preserved during updates. In **Settings → Privacy**, add any apps whose copied content should stay out of history. Review this list after updating, especially if you copy passwords.
The shelf and Privacy show when recording resumes. Shortening retention previews
the affected local records. When connected, Lenta waits for remote favorites
and collection changes before cleanup.

In **Data and backups**, choose a retention period or unlimited retention. Expiry is
based on last use and applies to this Mac's ordinary history. Favorites, pinned cards and cards in regular collections are protected from automatic expiry.

Cleanup removes payloads and retains small deletion markers to prevent old peers
from restoring them. An offline Mac receives deletion on its next successful
sync. This does not erase prior backups, SSD snapshots or other applications'
copies.

### Disk space and Trash

Open **Settings → Data and backups → Disk space and Trash…**. The largest items appear first. Click a row to preview. The content sizes exclude overhead and are estimates of space you might reclaim.

**Duplicates** groups exact copies in this Mac’s history. Preview a group and choose **Merge**. After confirmation, Lenta keeps the most recently used card or the protected copies. Favorites, pins, renamed cards, cards in regular collections and the last 50 deliveries per sender are protected. Other copies remain in local Trash for seven days. Deletions sync across devices.

You can set a limit directly in **Data and backups**. The optional 5, 10 or 20 GB limit removes least recently used regular cards on this Mac first. Favorites, pinned cards and cards in regular collections are protected. The default is unlimited.

Manual deletion from the shelf keeps an encrypted copy on this Mac for seven days. Right-click **History → Trash**. Restoring a card creates a new entry. Temporary history, automatic cleanup and **Delete permanently** bypass Trash. Deletions sync, but other Macs receive no Trash copy. Old backups remain unchanged.

## 10. Connect Google Drive and another Mac

When macOS marks a clipboard item as coming from another device, Lenta skips recording it on the receiving Mac. You can still paste it. Update both Macs to keep their histories separate. Existing entries stay intact.

Google Drive sync is optional. The official release supports direct Google sign-in.

1. Open **Settings → Sync**. Give your Mac a recognizable name directly on the page.
2. Choose **Sign in with Google**.
3. Select your Google account in the browser, authorize access and return to Lenta. Use the same account on each Mac.

![Sync settings with Google sign-in](media/en/sync.png)

When you update Lenta, an existing connection with valid authorization continues working. If sign-in is unavailable in a local build, [download the official release](https://github.com/tsenilov/lenta/releases/latest). Local history stays available offline.

Choose **Send to Mac** on a card, then select a connected device. The recipient sees the card in **Inbox** after sync. Their clipboard is unchanged. Right-click a card and choose **Remove from Inbox on this Mac** to dismiss it locally. History and other devices stay unchanged. Sending the card again brings it back to Inbox. All Macs with access to synced history can still read them. Each sender keeps its most recent 50 deliveries.

Local features work without Google. To sync, name the Mac and connect the same
Google account on each device. On first enrollment, keep the new Mac and at least
one already connected Mac online together. Compare and approve pairing codes on both Macs for both hidden storage and manually selected folders.
**History** is this Mac's history; favorites are shared; other Macs appear as
separate histories.

### Shared settings across all Macs

This switch under **Settings → Sync** is on by default. Connect the Mac with your preferred settings first and let it sync. When you sign in on another Mac, Lenta applies the shared profile after the Macs exchange keys. The first Mac creates the profile if none exists. Older settings backups remain available for manual restore.

Turn the switch off on any Mac to keep its current settings and customize it independently. History and collections continue to sync. You can also switch sharing off before signing in. Turning it back on loads the Drive profile first.

- Shared preferences include the theme, language, shelf and sidebar dimensions, hot corner, shortcuts, collection sorting, wheel tuning and app exclusions. Language changes take effect after restart.
- Joining combines the clipboard exclusion lists to preserve existing protections. Newly excluded apps are excluded on the other Macs after sync.
- Each Mac keeps its own name, login item, recording and pause state, system permissions, wheel and text recognition activation, retention period, manual card order and backup schedules.

### Sync status and folder

The sidebar uses a clock for waiting, circular arrows for syncing, and a triangle for errors. The number beside the up arrow shows how many changes are waiting to upload. A checkmark appears when the exchange finishes. If Lenta reports incomplete sign-out, check the connection after restarting. Your local history and favorites stay on the Mac.

Open **Protected sync** to manage device access. Choose **Create protected group** on the first Mac only. On each additional Mac, choose **Join group** and enter the group code from the first Mac. Use the same Google account and Drive folder. Wait for the first Mac to sync before joining. Creating or joining a group stops the previous sync on that Mac. The group shares each Mac’s new items after it joins. Previously saved history stays on that Mac. **Waiting for another Mac** means another device needs to join the group and confirm pairing. After revoking access, Lenta shows which remaining Macs still need to confirm the key change.

The Mac name, folder selection and device storage are available directly on the Sync page. The default is hidden **appDataFolder**, outside My Drive. Choose **Connect and choose a folder…** at first connection or **Sync a specific folder…**
later to select a normal folder. Google grants separate limited folder access;
Lenta checks that it belongs to the same account. Full-Drive access is not requested.

Before moving storage, quit Lenta on the other Macs. Lenta copies and verifies its
files before changing location, preserving originals and refusing conflicting
content. Cancelling can leave copied files in the target. Other Macs need 0.3.0+
and access to the same chosen folder; use the offered join-folder button.

The archive is bound to its Google account. Switching to another
account is blocked; isolated work/personal profiles are not implemented.
After an update, previously connected Macs may need approval in hidden storage. Changing folders requires separate approval. See the [security model](../SECURITY.md).

If authorization expires, Lenta tries refreshing access automatically. When sign-in
is required, use the recovery button in Settings or open Google Drive settings from
the Lenta menu. Select the same account and, when requested, the same folder.
Local history remains available and synchronization resumes after recovery. If Lenta cannot confirm the previous Google account, it stops reconnection to avoid uploading history to another account.

Payload volume is not exact
disk usage; last-seen is not an online-status guarantee. Hiding a Mac does **not**
revoke its keys or erase its data.

Upgrade all Macs before pairing. Older Lenta versions can issue keys automatically. If you use a shared folder, confirm that you trust its members first. Open **Settings → Sync** and compare each Mac’s displayed code with the corresponding pending code on the other Mac. Choose **Allow access to history** for the matching device on both Macs. Leave unfamiliar codes pending. Previously issued keys remain valid.
The polling interval grows from 20 seconds to five minutes while idle.
Waking the Mac or requesting sync triggers an immediate check.

If migration stops because another Mac changed the Drive folder, finish syncing on the other Mac and retry. Lenta keeps the previous storage active until verification succeeds.

### Accessibility and error details

With VoiceOver, cards expose selection state and actions to select or clear selection, paste and open Quick preview. Quick Search results announce their content and source/device, and offer Select and Quick preview actions. Disk space and Trash controls announce the relevant item. Settings sliders announce their current formatted values.

If an error appears on the shelf or in Disk space and Trash, choose **Details** to read the complete message. **Copy** puts the message on the clipboard without adding it to Lenta history. Choose **Close** or press Escape to dismiss the details.

## 11. Settings backup versus full archive

| | Settings backup | Full archive |
|---|---|---|
| Contents | Preferences, shortcuts, exclusions and manual order | Clipboard journal/payloads, favorites, collections, settings snapshot and device metadata |
| Clipboard images/text | Not included | Included |
| Credentials/private keys | Not included | Not included |
| Protection | Password-encrypted local files, encrypted new Drive copies | Separate recovery password; not the local device key |
| Drive retention outside a protected group | Last 7 per Mac | Last 3 complete copies per Mac |
| Restore behavior | Apply settings after confirmation | Merge history/collections; keep current settings and Google connection |

Outside a protected group, each Mac manages its own full archives on Drive. After verifying a new backup,
Lenta keeps it and the two most recent previous backups from that Mac.
If a backup’s file list is unreadable, cleanup pauses for that Mac only.
The restore list still shows readable archives from all your Macs.

**In a protected group**, choose **On this Mac…** for a full local archive.
A protected Drive archive includes only items created on the Mac that made the
backup after it joined the group. It excludes earlier history and items from
other devices. Recovery requires both the password and a Mac that already has
access to that backup. Save a full local archive before retiring your last
authorized Mac. Lenta does not automatically delete protected Drive archives
or protected settings backups. The limits of three and seven do not apply.

Use **Data and backups** to save a password-encrypted local file, save settings to Drive or restore a copy.
Daily settings backups require opt-in. Previously saved choices are preserved.
Older Drive JSON copies are unencrypted. Only restore trusted files.
After import, enable mouse controls separately. Retention changes apply after restart.

For a new full archive, enter and confirm a separate password of at least
12 characters and at most 1024 UTF-8 bytes. Keep it safe. To restore, choose
a local or Drive backup, enter the password once and confirm the merge.
This Mac keeps its settings. New archives retain deletion markers without deleted payloads.

If history changes during preparation, restore stops and asks you to pause
recording and retry. A pending recovery error may require restarting Lenta;
preserve the data directories. Do not replace them manually while a restore is
pending. Automatic Drive archives are off until configured. When enabled, Lenta
backs up during sync once at least 24 hours have passed since the previous
successful backup. Lenta must be running and connected to Drive. Forgetting the
saved backup password disables automatic copies without deleting history or
existing archives.

## 12. Optional searchable OCR and mouse controls

Enable **Find text inside images** in Privacy. Deleted cards leave the index even while recognition is disabled. Recognition is local, one worker at a time;
low-power mode pauses it. The derived index is encrypted locally and not synced.
Disabling stops new recognition; the separate delete-index action clears saved
recognized text without deleting the original cards. A large index has limits;
check the displayed status rather than expecting every image immediately.

If the encrypted journal cannot open, the temporary session keeps newly recognized text in memory. The saved search index stays on disk until the journal opens again.

In Mouse settings, the main switch is under **Scrolling**. **Scroll Wheel Settings** contains reverse and smooth scrolling, the tuning sliders (enabled when smooth scrolling is on) and Defaults. App exclusions have their own section.
On macOS 27.3 or later, wheel control uses the same grant as automatic paste. A per-app grant allows Lenta to reverse the wheel and smooth successive steps in the authorized foreground app. A system-wide grant allows additional smoothing frames for known recipients. If macOS denies wheel control, system scrolling continues. Use **Precise** for native wheel steps, an app profile for a different behavior, or the menu bar command to switch temporarily.
**Defaults** turns on reverse and smooth scrolling and sets the minimum step to **33.6 pt**, speed to **2.70×** and smoothness to **4.35**. It leaves the main switch and exclusions unchanged. The previous complete default tuple is upgraded automatically. Custom
values are preserved. Smoothness is now shown as a tuning value instead of
milliseconds. When macOS allows additional wheel events, Lenta generates scrolling frames independently of its interface thread. Small pointer movements within the same window preserve momentum.
The newer response/speed/minimum-step controls require acceptance on a physical
mouse. Trackpad gestures, continuous events and Ctrl/Command-wheel pass through;
some mouse drivers also emit continuous events and will be skipped. Avoid running
several wheel-modifying utilities together. Reset defaults or disable the feature
if scrolling is wrong; ordinary clipboard history is independent of it.

## 13. Permissions and updates

In General settings, click **Check permission** to view the access status. On macOS 27.3 and later, Lenta shows both the overall grant and the status for the current destination. On older versions, restart if macOS only recognizes the grant in a new process. The older permission reset is a recovery action. Lenta cannot grant itself system permission.

**Settings → Updates** shows the installed version. Choose **Check for updates** here or **Check** in the sidebar. Public GitHub Releases checks require no account or token. If there is a new version, review the notes and choose **Update**. Sparkle verifies the downloaded archive signature before installation. Lenta then restarts.

Checks run at launch and every six hours by default. Opening Updates can trigger a check if at least five minutes have passed since the last attempt. Turn off **Check automatically** to check only on request.

The default [source build](../CONTRIBUTING.md#build-the-app) uses an ad hoc signature and the same update channel. Installing an update replaces your app with the published build. To preserve your changes, rebuild from your source. Keep macOS protections enabled and stop if signature verification fails. See [Security](../SECURITY.md).

![Checking for updates](media/en/updates.png)

## 14. When something goes wrong

| Symptom | What to do |
|---|---|
| Card copies but does not paste | Check access for the target app in General settings, focus it, release shortcut keys or press ⌘V manually |
| A feature is missing | Compare the version in Settings → Updates with `Config/Version.json` in the source you built |
| Google sign-in is unavailable in a local build | [Download the official release](https://github.com/tsenilov/lenta/releases/latest). Local history is available offline. |
| Google 401 | Use the recovery button in Settings or Google Drive settings. Sign in to the same bound account and folder; local history is preserved |
| Google 403 | Status alone does not reveal the reason. Record app version and the visible message; do not assume reconnecting solves it |
| permission/scope denial | Recheck folder access; reselect the same folder or renew the requested consent as directed |
| rate/storage/API/Workspace restriction | Follow the specific remedy; a rate limit needs time, storage needs available capacity, and Workspace policy needs its administrator. Report persistent API errors to the maintainer |
| Restore says the history changed | Pause recording and retry after sync finishes |
| No picture from an HTML copy | The source may have supplied URLs without image bytes; Lenta does not fetch them automatically |

Never include real clipboard archives, recovery passwords, OAuth configuration or
tokens in a bug report. Provide a synthetic example and the app/macOS versions.

## 15. Interface language

Open Settings → General → Interface language. Choose System default or one of
the 22 supported locale options, then restart Lenta with the offered button.
The application and Edit menus follow the selected language. See [the full language list](LOCALIZATION.md).

Language follows shared settings when enabled. Clipboard content, device/collection names,
manual ordering and sync identities do not change. Dates and wheel-tuning values
use the selected locale. Unsupported system languages fall back to English.
Native system dialogs may follow macOS's own language.
