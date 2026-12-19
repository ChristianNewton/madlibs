# CCV Christmas Mad Libs

The singing part of the Christmas Campus pre-service mad libs: Deck the Halls, Frosty the Snowman, and You're a Mean One, Mr. Grinch. Songs come from the `Christmas Campus Pre-service` ProPresenter playlist.

ProPresenter still runs the prompt slides as normal. This app takes over once it's time to sing.

## The three pages

| Page | Who | What it does |
| --- | --- | --- |
| `/` | Worship leader (phone) | Type the crowd's answers as ProPresenter shows each prompt. Below, see the full lyrics with answers filled in. The line on screen is highlighted. |
| `/operator` | Singing computer | Control screen: Back / Blank / Next, previews of the current and next slide, and the answers table with **Manual entry**. |
| `/screen` | Singing computer | The clean output to send to the main screen (full screen or over NDI). |

## Running it on the day

1. On the singing computer, open `/operator` and click **Open output window**. Put that window on the output display and double-click it to go full screen. To send it over NDI, see below.
2. The worship leader opens `/` on their phone and picks the song.
3. ProPresenter runs the prompts. The worship leader types each answer, and it appears on the operator page within about a second.
4. When it's time to sing, switch to the singing computer's feed. Advance with **→**, **Space**, **Page Down** or a clicker. **←** goes back, **B** blanks the screen, and **1**, **2** and **3** pick the song. Keys work in both the operator and output windows.

### If something drops

- **The worship leader's answers don't arrive:** type them in the operator's **Manual entry** column. A manual entry always wins over the worship leader's answer.
- **The internet drops on the singing computer:** the output keeps running. The operator and output windows talk to each other directly on that computer, so advancing and manual entry still work. The last answers received are saved there too. After the first load, the pages even reload offline.

## Sending the output over NDI

A browser can't send NDI by itself, so use OBS (free) to capture the output window:

1. Install [OBS Studio](https://obsproject.com) and the [DistroAV](https://github.com/DistroAV/DistroAV) plugin (formerly obs-ndi). DistroAV also needs the NDI runtime, and its installer explains how to get it.
2. In OBS, set **Settings → Video** to 1920×1080.
3. Add a **macOS Screen Capture** source, set its method to **Window Capture**, and choose the "Mad Libs Output" window. Resize it to fill the canvas.
4. Turn on **Tools → DistroAV NDI Settings → Main Output**.
5. In ProPresenter or your switcher, add the NDI source from the singing computer.

Make the output window big (or full screen) before capturing it, so the text stays sharp. Keep using the operator window to advance the slides.

## Make it a Mac app

On the singing computer, open `/operator` in Safari, then choose **File → Add to Dock**. It opens in its own window with no browser toolbar. Its **Open output window** button still works.

## More than one room

Add `?room=name` to every link (for example `/?room=kids` and `/operator?room=kids`) to run separate games at the same time.

## Deploying on Vercel

1. In Vercel, **Add New → Project** and import this GitHub repo. No build settings are needed. `vercel.json` serves the `public` folder, and `api/state.js` runs as a function.
2. In the project, open **Storage** and connect an **Upstash for Redis** database. An existing one used by another project works fine. This app only uses keys that start with `madlibs:`, and they expire after 2 days. Connecting it adds the `KV_REST_API_URL` and `KV_REST_API_TOKEN` environment variables. You can also copy those two values (or `UPSTASH_REDIS_REST_URL` / `UPSTASH_REDIS_REST_TOKEN`) from the other project's environment variables. Redeploy.

   Each open page polls about once a second, at one Redis command per poll. That's roughly 10,000 commands an hour with all three pages open, so close the pages when the service is done.
3. Optional: add an environment variable `LEADER_PIN`. Each page then asks for the PIN once before it can send anything.

Without Redis, the worship leader page shows a warning, and answers may not reach the singing computer.

## Editing the songs

Everything is in `public/songs.js`. Each song has `prompts` (in the same order as the ProPresenter prompt slides) and `lyrics`. In a lyric, `{0}` is the answer to the first prompt, `{1}` the second, and so on. Use `\n` for a line break.
