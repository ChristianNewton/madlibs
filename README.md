# CCV Christmas Mad Libs

Live mad libs for the Christmas Campus pre-service: Deck the Halls, Frosty the Snowman, and You're a Mean One, Mr. Grinch. The songs come from the `Christmas Campus Pre-service` ProPresenter playlist.

- **`/`** is the leader page (phone or laptop). Step through the slides, type the crowd's answers, and see the filled-in lyrics to sing.
- **`/screen`** is the main screen. Open it on the computer that feeds the projector (or add it as a Web Page in ProPresenter). It follows the leader automatically, with answers shown in orange.

## How to use it

1. Open `/screen` on the main screen and click once to go full screen.
2. Open `/` on the leader's phone and pick a song.
3. Tap **Next**. For each question slide, type the answer the crowd shouts and press Enter (or Next) to move on.
4. After the questions come the lyric slides, with the answers filled in. Keep tapping **Next** while everyone sings.
5. **Blank** clears the screen at any time. Tap any slide in the list to jump straight to it.

Answers are saved, so reloading either page picks up where you left off. **Clear this song's answers** resets a song.

### More than one room

Add `?room=name` to both links (for example `/?room=kids` and `/screen?room=kids`) to run separate games at the same time.

## Deploying on Vercel

1. In Vercel, **Add New → Project** and import this GitHub repo. No build settings are needed; `vercel.json` serves the `public` folder and `api/state.js` runs as a function.
2. In the project, open **Storage** and add **Upstash for Redis** (free tier is plenty). Connect it to the project. It adds the `KV_REST_API_URL` and `KV_REST_API_TOKEN` environment variables. Then redeploy.
3. Optional: add an environment variable `LEADER_PIN` so only people with the PIN can control the screen. The leader page asks for it once.

Without Redis, the leader page shows a warning, and the screen may not follow the leader, because Vercel functions don't share memory.

## Editing the songs

Everything is in `public/songs.js`. Each song has a list of `prompts` (the questions) and `lyrics`. In a lyric, `{0}` is the answer to the first prompt, `{1}` the second, and so on. Use `\n` for a line break.
