# NYANSATEK Accounts

General ledger and accounts: double-entry journal, chart of accounts, general ledger, trial balance and financial statements.
Served at https://webstar-7.github.io/accounts/ and sold through https://nyansatek.systems/product-accounts.html (GH₵500/month, GH₵5,000/year).

- **Live edition** (default): owners sign in with their email, staff with a username the owner creates in Settings › Users.
  Data lives in the shared business-apps backend in the nyansatek-misc Supabase project (`public.biz_*`), and a copy is kept on the device so the app works offline.
- **Demo** (`#demo`): the original sample business, stored only in the browser. This is what the Template Apps tile in Resources opens.

Files: `index.html` (the app), `cloud.js` (sign-in, sync and offline layer shared by all the business apps), `sw.js` (offline start-up),
`supabase/` (the backend migration and the `biz-staff` edge function, both already applied to nyansatek-misc).
