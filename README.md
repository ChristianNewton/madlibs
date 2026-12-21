# CCV Christmas Mad Libs

The singing part of the Christmas Campus pre-service mad libs: Deck the Halls, Frosty the Snowman, and You're a Mean One, Mr. Grinch. Songs come from the `Christmas Campus Pre-service` ProPresenter playlist.

ProPresenter still runs the prompt slides as normal. This app takes over once it's time to sing.

## The pages

| Page | Who | What it does |
| --- | --- | --- |
| `/` | Worship leader (phone) | Type the crowd's answers as ProPresenter shows each prompt. Below, see the full lyrics with answers filled in. The line on screen is highlighted. |
| `/operator` | Singing computer | Control screen: Back / Blank / Next, previews of the current and next slide, and the answers table with **Manual entry**. |
| `/screen` | Singing computer | The clean output to send to the main screen (full screen or over NDI). |
| `/prop` | Anywhere | Operator view for running from ProPresenter Website slides: shows which answers are in, lets you type or fix any answer (it goes straight to the slides and phones), and previews every lyric slide. |
| `/slide?song=frosty&n=1` | ProPresenter | One lyric line with live answers, for a Website object on a ProPresenter slide. Optional: run the lyrics from ProPresenter instead of the singing computer. |

## Running it on the day

1. On the singing computer, open `/operator` and click **Open output window**. Put that window on the output display and double-click it to go full screen. To send it over NDI, see below.
2. The worship leader opens `/` on their phone and picks the song.
3. ProPresenter runs the prompts. The worship leader types each answer, and it appears on the operator page within about a second.
4. When it's time to sing, switch to the singing computer's feed. Advance with **→**, **Space**, **Page Down** or a clicker. **←** goes back, **B** blanks the screen, and **1**, **2** and **3** pick the song. Keys work in both the operator and output windows.

### If something drops

- **The worship leader's answers don't arrive:** type them in the operator's **Manual entry** column. A manual entry always wins over the worship leader's answer.
- **The internet drops on the singing computer:** the output keeps running. The operator and output windows talk to each other directly on that computer, so advancing and manual entry still work. The last answers received are saved there too. After the first load, the pages even reload offline.

## Sending the output over NDI

### The easy way: the Mad Libs NDI app

`mac/` holds a small Mac app that is the whole singing computer in one window: the operator page, plus the output sent straight out over NDI. You don't need a second display, an output window or Scan Converter.

1. Install the free [NDI Tools for Mac](https://ndi.video/tools/), which provides the NDI runtime the app uses.
2. Build the app in Terminal (needs Xcode or the Command Line Tools: `xcode-select --install`):
   ```bash
   mac/build.sh
   ```
   That builds **Mad Libs NDI** and installs it in Applications (if it's open, it's quit and reopened from there). Open it from Applications, Launchpad or Spotlight. To open it the first time, right-click it and choose **Open**, since it isn't signed by Apple. Allow it to find devices on the local network when asked.
3. Open it. The window is the normal operator page. Run the songs exactly as before (buttons, arrow keys or a clicker while the window is in front).
4. The feed is called **Mad Libs Lyrics** (1920×1080, 60 fps). Add it to ProPresenter as a **Live Video** input, as in step 5 below. The bar along the bottom of the app shows a live preview of exactly what's going out and how many receivers are connected.
5. Fades are drawn by the app itself: it takes an exact picture of each slide and blends from one to the next at a steady 60 fps, so transitions stay smooth whatever else the Mac is doing. No Screen Recording permission is needed (if an older copy of the app is listed under Screen & System Audio Recording, you can remove it). The preview shows every frame as it goes out, fades included.
6. To key the lyrics over something else (such as ProPresenter's own background), tick **Transparent background** under the preview. The feed then carries an alpha channel: only the lyrics and their shadow show, and everything else is see-through. In ProPresenter, make sure the Live Video input keeps alpha. The preview shows the see-through parts as a checkerboard.

Good to know:

- It runs even if the app is behind other windows or minimized, and keeps working if the internet drops. Answers typed into **Manual entry** go out on the feed as usual.
- It loads the pages from the live site. With no internet when it opens, it uses the last copy it loaded (or the copy built into it).
- **Open output window** still works too, if you also want the output on an HDMI screen.
- To use another room: `defaults write local.ccv-madlibs.ndi room myroom`, then reopen the app (`defaults delete local.ccv-madlibs.ndi room` to go back). `ndiName` renames the feed the same way.
- The build is for Apple silicon Macs. It builds for Intel too only if the build tools on that Mac can.

### The other way: a second display and Scan Converter

A browser can't send NDI by itself. This setup uses a second display plus **NDI Scan Converter** (part of the free [NDI Tools for Mac](https://ndi.video/tools/)).

1. Give the singing computer a second display at 1920×1080: a real monitor, or an HDMI dummy plug if nobody needs to see it. Set the resolution in **System Settings → Displays**.
2. Open `/operator` on the main display and click **Open output window**. Drag that window onto the second display, then double-click it to go full screen.
3. Allow Scan Converter in **System Settings → Privacy & Security → Screen & System Audio Recording**, then reopen it.
4. In Scan Converter's menu bar icon, choose the **Mad Libs Output** window as the source, not Desktop (on a Mac with more than one display, Desktop can't pick one screen). Turn on **Auto Refresh** and mute audio.
5. In ProPresenter (which goes to the switcher), add the singing computer's NDI feed as a **Live Video** input. Then, after each song's last prompt slide in the playlist, add a slide that plays that live video full screen. The ProPresenter operator just presses next to hand over to the singing feed, and next again to come back.

Things to avoid:

- **Don't use a browser tab, a minimized window, or a window hidden behind others.** Browsers stop drawing (or slow down) pages nobody can see, so the feed can freeze.
- **Keep the mouse off the output display.** Moving the mouse over the output briefly shows a keyboard hint. Advance from the operator window or a clicker.

If the second display is a real monitor near the switcher, you can skip NDI and send its HDMI straight in.

## Running the lyrics from ProPresenter instead (optional, being tried out)

Each lyric line has its own page that fills in by itself, so ProPresenter can show the lyrics with no singing computer or NDI. Everything above still works; this is just another way.

1. On `/operator`, pick the song and open **ProPresenter Website slides** at the bottom of the right-hand column. It lists every lyric line with a **Copy** button.
2. In ProPresenter, after the song's prompt slides, make one slide per lyric line. On each, add a **Website** object that fills the slide and paste that line's link.
3. Leave **Include the mad libs background** off to see ProPresenter's own background through the text, or tick it to get the mad libs background in the page.
4. The ProPresenter operator just keeps pressing next. Each slide shows the worship leaders' answers as they come in.
5. Keep **`/prop`** (the **ProPresenter view** button on the operator page) open on any computer. It shows which answers are still missing, and anything typed there goes straight to the slides. Manual entry on `/operator` only stays on that computer, so it doesn't reach Website slides.

Before relying on it, test it on the real setup: check how quickly the slide appears when triggered, that it reaches the switcher, and that the Bodoni font shows (it's built into macOS). Manual entry on the singing computer doesn't reach these slides, so keep plain lyric slides or the singing computer as a backup in case the internet drops. If a song's lyrics are edited, recopy its links, since the line numbers may move. A wrong link shows a red message on the slide, so it's obvious while setting up.

## Make it a Mac app

For NDI, use the Mad Libs NDI app above. Without NDI: on the singing computer, open `/operator` in Safari, then choose **File → Add to Dock**. It opens in its own window with no browser toolbar. Its **Open output window** button still works.

## More than one room

Add `?room=name` to every link (for example `/?room=kids` and `/operator?room=kids`) to run separate games at the same time.

## Deploying on Vercel

1. In Vercel, **Add New → Project** and import this GitHub repo. No build settings are needed. `vercel.json` serves the `public` folder, and `api/state.js` runs as a function.
2. In the project, open **Storage** and connect an **Upstash for Redis** database. An existing one used by another project works fine. This app only uses keys that start with `madlibs:`. Answers expire after 2 days; edited songs are kept until you go back to the originals. Connecting it adds the `KV_REST_API_URL` and `KV_REST_API_TOKEN` environment variables. You can also copy those two values (or `UPSTASH_REDIS_REST_URL` / `UPSTASH_REDIS_REST_TOKEN`) from the other project's environment variables. Redeploy.

   Pages ask the server for updates only as often as they need to. Every second while anything is going on (a phone connected, someone typing or pressing keys, or a change in the last 2 minutes); every 15 seconds once it's quiet; not at all while a page is hidden (a locked phone, a background tab). Pages open in the same browser, like the Mac app's two pages, share one connection. Each check is one Redis command. The indicator next to **Online** on the operator and ProPresenter pages (and the status line in the Mac app) shows which mode it's in and how many checks were made in the last hour. A service uses roughly 4,000–7,000 commands an hour; an app left open and idle uses about 250 an hour.
3. Optional: add an environment variable `LEADER_PIN`. Each page then asks for the PIN once before it can send anything.
4. To edit songs from the operator page, add an environment variable `EDIT_PIN` set to a PIN only you know, then redeploy. Without it, song editing is switched off.

Without Redis, the worship leader page shows a warning, and answers may not reach the singing computer.

## Editing the songs

On the singing computer, open `/operator` and press **Edit songs**. It asks for the `EDIT_PIN` the first time you save. You can change titles, prompts and lyrics, add, delete and reorder songs, and see a preview with the prompts filled in. In the lyrics, `[1]` is where the answer to prompt 1 goes, and `/` breaks the line on the slide. **Save for everyone** sends the songs to the server. The worship leaders' phones and the output window then reload with them: phones once nothing is being typed, the output window only on a blank or first slide. Answers for a song whose prompts changed are cleared, since they no longer line up. **Go back to the original songs** returns to `public/songs.js`. Remember to match the prompt slides in ProPresenter.

The original songs are in `public/songs.js`. Each song has `prompts` (in the same order as the ProPresenter prompt slides) and `lyrics`. In a lyric, `{0}` is the answer to the first prompt, `{1}` the second, and so on. Use `\n` for a line break.
