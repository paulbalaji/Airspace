# Airspace website

Cloudflare Workers Static Assets serves [airspace.pbio.xyz](https://airspace.pbio.xyz/) directly from `public/`. No build or server script is required.

## Preview

From the repo root run `python3 -m http.server 8080 --bind 127.0.0.1 --directory website/public` and open [localhost](http://127.0.0.1:8080). See [media sources and regeneration](MEDIA.md) for viewer captures, clips and fonts.

## Refresh the city study

Run the [ten-city sweep](../README.md#optimise-dispatch-across-all-ten-cities) from the repo root or [save progress after each seed](../docs/paired.md#resume-an-interrupted-sweep). Run `python3 -B website/atlas.py < cities.csv` to regenerate `public/atlas.js`. Check both demand levels and winds when switching cities.

Use the [CPU comparison](../docs/throughput.md#check-a-cpu-change-across-workloads) to check speed across fresh workloads. Keep the published atlas on its fixed inputs so dispatch results stay comparable.

## Refresh the noon comparison

Run the [London recording and network matrix commands](../README.md#record-a-day-and-replay-it-later) from the repo root. Then run `python3 -B website/replay.py < matrix.csv` to regenerate `public/dispatch.js`. Check **Dispatch** and **After returns** in each wind. Both plots compare SJF and Rate with FCFS. The table also shows Split, HRRN and LLV.

## Publish

CI checks the [install commands](../README.md#run-locally), city list, files and JavaScript, then runs a dry deployment. Publish manually from a clean, verified `main`. Sign in with `npx --yes cf@1.1.0 auth login` if needed. The `airspace` project is separate from the main pbio.xyz Worker.

```sh
cd website
python3 -B check.py
node --check public/atlas.js
node --check public/dispatch.js
node --check public/site.js
npx --yes cf@1.1.0 deploy public --dry-run
npx --yes cf@1.1.0 deploy public
curl -fsSI https://airspace.pbio.xyz/
```

Check that the root response sets `Speculation-Rules: "/speculation.json"`. The empty rule set stops Cloudflare from prefetching city screenshots as pages in WebKit.

On the [live site](https://airspace.pbio.xyz/), check city switching, keyboard selection, the clock and installation link. In Chromium, pause and drag to 0:05. The frame and clock should hold there. The host ignores byte ranges so the player loads the whole clip for seeking.

To roll back, redeploy the previous verified version of this folder.
