# Supabase setup

The tierlist and rankings stay private to each visitor's browser. Supabase stores community cosplayer names, shared photos and Facebook links, account profiles, ownership requests, mutual connections, notifications, and private messages.

## 1. Run the database setup

Create a Supabase project, open **SQL Editor**, and run the complete `supabase-setup.sql` script. It is safe to run again when this project receives schema updates.

The script configures email/password account profiles, ownership and claim records, notifications, direct messages, photo voting, and the `cosplayer-photos` and `cosplayer-avatars` storage buckets. Account avatars are stored separately and never update a cosplayer's shared photo.

## 2. Configure email authentication

In the Supabase dashboard, open **Authentication → Providers → Email** and enable email/password sign-in. Choose whether email confirmation is required.

Under **Authentication → URL Configuration**, set the **Site URL** to the deployed website and add its URL to the allowed redirect URLs. This lets users confirm their email and return to the site.

If signup reports **email rate limit exceeded**, Supabase has temporarily throttled confirmation emails. Wait before retrying, or configure a custom SMTP provider in the project's Auth settings. Keep SMTP credentials in Supabase settings only—never in this repository.

## 3. Configure the public client key

In **Project Settings → API**, copy the Project URL and public API key (the `anon` key or newer `sb_publishable_` key). Set them in `supabase-config.js`:

```js
window.COSPLAYER_SUPABASE_CONFIG = {
  url: "https://YOUR-PROJECT.supabase.co",
  anonKey: "YOUR-PUBLIC-ANON-KEY"
};
```

Only use a public key here. Never put an `sb_secret_`/`service_role` key or database password in this file. The database policies and functions enforce account permissions.

## 4. Create an account and enable the moderator

Create your account on the website first. To allow it to review ownership claims for older, unowned community entries, run this once in the Supabase SQL Editor, replacing the email with the address used for that account:

```sql
insert into public.cosplayer_moderators (user_id)
select id
from auth.users
where lower(email) = lower('YOUR-ACCOUNT-EMAIL')
on conflict (user_id) do nothing;
```

The query inserts no row if the email does not match an account. Do not make moderator access available to visitors.

## Ownership and shared changes

- **Create New Cosplayer** adds a cosplayer to the current visitor's ranking and publishes a new community name and profile link. Signed-in creators own the new entry immediately and can publish its cropped photo. Signed-out visitors create an unowned public entry; their photo and notes remain only in their local ranking. Run the updated SQL setup to enable this feature.
- When signed in, a newly added community cosplayer is owned by that account. Its owner can rename or remove the shared entry, edit its Facebook URL, and change its shared photo without a vote. Names added through the regular **Add a cosplayer** form while signed out remain local; **Create New Cosplayer** publishes an unowned community entry.
- Other signed-in users can request a transfer from an owner. The current owner reviews that request.
- Older entries without an owner require moderator approval to claim. Releasing ownership returns an entry to the unowned state.
- Removing an owned community entry deletes its shared name, Facebook link, photo records, proposals, votes, and related notifications. Any copy in another visitor's private ranking remains in that visitor's browser.
- A non-owner's proposed photo change starts a five-minute vote. One vote is allowed per signed-in account; ties and no votes keep the current photo. The owner and proposer receive a notification when the vote starts or ends.
- Owners can lock or unlock community photo proposals and votes from their community-entry controls; owners can still replace their own photo. Moderators can skip an active face-off to end it early using the current vote leader. Ties and no votes keep the current photo.
- Account profile pictures are independent of cosplayer photos. Public profiles support profile search and in-site private messages.
- Each completed account profile has a downloadable QR code. When another signed-in member scans it, both accounts are connected immediately and appear in each other's mutuals list. Scanning while signed out keeps the connection link through sign-in.

Community names and public profiles can be viewed by visitors. Use the account screens to manage claims, transfers, messages, and notifications. Supabase Auth remains the authority for account sign-in; do not share passwords or private project keys.

## Publish

Commit and push the website, `qrcode-generator.js` and its `qrcode-generator.LICENSE`, `supabase-config.js`, `supabase-setup.sql`, and service-worker changes to the branch configured for GitHub Pages. Wait for the Pages deployment to finish, then open the deployed URL and test account signup, sign-in, profile saving, QR mutual connections, ownership, and shared photo behavior.
