# Shared profile links and photo library setup

The tier list and rankings stay private to each visitor's browser. Supabase shares cosplayer name suggestions, Facebook profile URLs, and photos, matched by normalized cosplayer name.

## 1. Create the Supabase project

Create a project at [supabase.com](https://supabase.com/). In the Supabase dashboard, open **SQL Editor**, paste in `supabase-setup.sql`, and run it. If you already set up the photo library, run the updated script again to add voting, shared Facebook profile URLs, and community name suggestions, and to update new photo votes to last 5 minutes. Existing photo and vote data is preserved; already-open votes keep their original expiry.

The script creates a public photo bucket and tables for shared profile URLs, anonymous photo uploads, voting, and the community name directory. Visitors can read shared names and Facebook URLs, but changes go through database functions rather than direct table writes. It does not allow visitors to directly update or delete existing shared photos.

## 2. Add the public project settings

In Supabase, open **Project Settings → API** and copy the Project URL and public API key (the `anon` key or newer `sb_publishable_` key). In `supabase-config.js`, set:

```js
window.COSPLAYER_SUPABASE_CONFIG = {
  url: "https://YOUR-PROJECT.supabase.co",
  anonKey: "YOUR-PUBLIC-ANON-KEY"
};
```

Only use a public key here. Never put an `sb_secret_`/`service_role` key or database password in this file. The public key is visible to visitors; the SQL policies and voting functions control its access.

## 3. Publish the changes

The existing local cosplayer names are copied into the shared directory when each visitor loads the updated page. Newly added, imported, or renamed cosplayers are also registered, and the suggestion list refreshes periodically. Names in the shared directory are not removed when someone removes them from their private ranking. Older names saved only in another visitor's browser become available after that visitor loads the updated page. Names in shared photo and Facebook tables are backfilled when you run the SQL setup.

Existing local Facebook URLs are copied into the shared table when the page loads, if no shared URL exists yet for that name. After that, editing a profile URL updates the shared value, which takes precedence over older local copies on other devices.

Commit and push `index.html`, `supabase-config.js`, `supabase-setup.sql`, and the Pages workflow, then wait for GitHub Pages to redeploy.

When someone adds a direct image URL or uploads a profile photo, the site resizes it and adds it to the shared library. A later visitor with the same cosplayer name will see that shared image automatically. Facebook profile-page URLs cannot be scraped for photos; use a direct image URL or upload the photo.

If someone proposes a replacement, every open site gets a 5-minute vote between the current photo and the proposal. Each browser can vote once; clearing its browser data or switching devices can bypass that limit because visitors do not sign in. The proposal replaces the current photo only if it gets more votes. A tie or no votes keeps the current photo.

Uploads, profile URLs, and votes are anonymous and public. Anyone can update shared profile URLs or vote, so the system is intended for testing and can be abused. Review the tables and bucket in Supabase and remove unwanted images, URLs, or proposals manually. Each stored image is limited to 200 KB and JPEG.
