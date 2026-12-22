# Airspace website

[airspace.pbio.xyz](https://airspace.pbio.xyz) serves the contents of `public/` directly. Cloudflare Workers Static Assets handles the custom domain and HTTPS. There is no server script, build step or runtime dependency.

## Preview

From the repository root, run `python3 -m http.server 8080 --bind 127.0.0.1 --directory website/public` and open [localhost](http://127.0.0.1:8080). Edit the HTML, CSS and JavaScript in place. See [media sources and regeneration](MEDIA.md) to refresh the clips or city captures.

## Publish

CI checks the atlas against the sweep cities, checks local files and JavaScript, and prepares a dry run. Publishing is a separate step from a clean, verified `main` checkout. Use a Cloudflare account with access to the pbio.xyz zone. Sign in with `npx --yes cf@1.1.0 auth login` if needed.

```sh
cd website
python3 -B check.py
node --check public/site.js
npx --yes cf@1.1.0 deploy public --dry-run
npx --yes cf@1.1.0 deploy public
curl -fsSI https://airspace.pbio.xyz/
```

On the live site, pause the clip in Chromium and drag to 5 seconds. Check that the frame changes and the clock stays at 0:05. The static host serves the whole clip even for byte range requests, so the player loads it into memory for seeking. Then switch cities, select a chart metric with the keyboard, inspect a policy, pause the clock and check the installation link. To roll back, redeploy the previous verified revision of this folder. Keep the `airspace` project separate from the main pbio.xyz Worker.
