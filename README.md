# DIGITAL IQ 2026 — Treasure Hunt

A mobile-friendly, website-controlled **physical campus treasure hunt** for Computer Literacy Day. Teams solve riddles on the website, travel to the real campus location, find the physical code placed there for their team, and submit that code to unlock the next checkpoint.

The repository starts with a Canteen checkpoint. Add at least four more campus locations before generating five-level routes.

## Stack

- React + TypeScript + Vite
- Supabase Auth for administrators
- Supabase Postgres + Row Level Security + security-definer RPCs for game state
- No Supabase service-role key is used in the browser

## Run locally

Requirements: Node.js 18+ (Node 20 LTS recommended).

```bash
npm install
cp .env.example .env.local
```

Open `.env.local` and add the project's public client credentials:

```env
VITE_SUPABASE_URL=https://YOUR_PROJECT.supabase.co
VITE_SUPABASE_PUBLISHABLE_KEY=YOUR_SUPABASE_ANON_OR_PUBLISHABLE_KEY
```

Find these values in your Supabase project under **Project Settings → API** (the project URL and publishable key). These are browser-safe public values. **Never paste the service-role/secret key into `.env`, the frontend, GitHub, or Cloudflare Pages.**

Start the development server:

```bash
npm run dev
```

Create a production build:

```bash
npm run build
npm run preview
```

## Supabase setup — do this once

1. Create a Supabase project.
2. Open **SQL Editor → New query**.
3. Copy the complete contents of `supabase/schema.sql` from this repository and run it.
4. In **Authentication → Users**, create an administrator user with an email and password. Do not add a public admin-signup page.
5. Promote that account by running the following query in Supabase SQL Editor (replace the email):

   ```sql
   insert into public.admin_users (user_id)
   select id from auth.users
   where email = 'your-admin-email@example.com'
   on conflict (user_id) do nothing;
   ```

6. Add the project URL and publishable key to `.env.local`, then restart `npm run dev`.

The SQL creates the tables, RLS policies, Registration-ID login/session functions, level timer functions, randomized route generator, admin functions, and public leaderboard function.

## Event setup workflow

1. **Import registered students.** In Admin → Teams & import, upload the student CSV exported from the Computer Literacy Day registration portal. It must use these headers:

   `registration_id, full_name, mobile, department, year`

   Each CSV row represents one student. Registration ID, full name and mobile are required; department and year may be blank. Re-importing the same Registration ID updates that student's details without removing an existing team assignment. The importer accepts standard UTF-8 CSV files, including Excel UTF-8 BOM exports, and rejects incomplete rows or duplicate Registration IDs.

2. **Create two-member teams.** Search the imported roster, choose exactly two different unassigned students, optionally enter a team name, and select **Create two-member team**. The default team name is the two students' names. A student can belong to only one Treasure Hunt team.

3. **Student login.** Either member can enter their own existing Computer Literacy Day Registration ID on the student page. Both IDs open the same team session; no separate team code or generated access code is created.

2. **Add campus checkpoints.** In Admin → Checkpoints, add at least five active locations. The SQL seeds **Canteen** as the starting point. Keep Canteen marked as Start. Add places such as Library, Computer Lab, Department Area, Auditorium, or other safe campus locations.

3. **Generate routes.** In Admin → Overview or Checkpoints, select Generate routes. Each eligible team receives a five-level route with Canteen first and the remaining locations shuffled. The downloaded route/code CSV includes the team, level, location, clue, and a unique physical code for that team at that location.

4. **Prepare physical code slips.** Print or write the generated codes and place each code at the matching location for the matching team. Since codes are team-specific, label slips clearly (for example, team name + code). Do not publish the downloaded code sheet or put answer codes in the clue text.

5. **Enable the game.** In Admin → Game controls, enable Treasure Hunt when the organisers are ready. Teams sign in with the Registration ID imported from the registration list; they can start only after the game is enabled.

6. **Monitor the event.** Admin → Overview and Teams show each team's status, current level, total elapsed time, and per-level duration. The student roster shows imported students and whether they have been assigned to a team. Admin → Leaderboard shows the full roster and level timings. The student-facing leaderboard shows only completed, non-disqualified teams, ordered by lowest total time.

## Game behaviour

- Canteen is Level 01 for every team; later checkpoints are randomized per team.
- Each student signs in with their own existing Registration ID; either of the two member IDs opens the shared team session. No separate team login code is generated. Every generated team/checkpoint has its own physical answer code.
- The student browser stores only an opaque session token. The database stores a hash of that token. The Registration ID is checked server-side against the imported team roster.
- Starting the hunt is one-time. Refreshing, closing the browser, or signing back in restores the server-side current checkpoint.
- Previous checkpoints are not replayable: submissions are validated only against the team's current level on the server.
- Each level's timer begins when the previous level is accepted. The database stores the duration for that level; team total time runs from first Start to final completion.
- Disabling the game blocks new starts and answer submissions without deleting saved progress.
- The public leaderboard can be hidden from the Admin settings.

## Deploy to Cloudflare Workers Builds

This repo is configured as a Vite single-page app served with Cloudflare Workers Static Assets. The Wrangler configuration is in `wrangler.jsonc` and points to `./dist`, with SPA fallback enabled.

1. In Cloudflare, open **Workers & Pages → Create application → Workers** and connect the GitHub repository `Femex8086/treasurehunt`.
2. Select the `main` production branch.
3. Set the build command to `npm run build`.
4. Set the deploy command to `npx wrangler deploy`.
5. Add these values under **Build variables and secrets** (they must be available during the Vite build because Vite embeds them into the frontend bundle):

   ```env
   VITE_SUPABASE_URL=https://YOUR_PROJECT_REF.supabase.co
   VITE_SUPABASE_PUBLISHABLE_KEY=sb_publishable_YOUR_PUBLIC_KEY
   ```

6. Save and deploy. If Cloudflare asks to configure or update the project, review the proposed change. This repo already includes `wrangler.jsonc`, so the Worker deploy configuration should use the committed file.
7. The Worker deployment will provide a `workers.dev` URL. Open that URL after the deployment succeeds.

For this Vite client, the Supabase URL and publishable key are build-time public configuration. Do not put a Supabase service-role or secret key in build variables or the browser bundle.

Cloudflare Workers build variables are distinct from Worker runtime variables. This project reads `VITE_*` values while Vite builds; adding them only as runtime Worker variables will not configure the frontend.


## Important notes before event day

- Test the full flow with at least two test teams before importing the final registration list.
- Generate routes only after checkpoints are final. Generating routes again replaces routes for teams that have **not started**; teams already started keep their current route.
- Keep route/code CSV files private. The route export contains the physical codes that students must discover. Since Registration ID is used as the team login credential, share it only with that team.
- Place code slips only in safe, permitted campus areas. Do not use electrical rooms, rooftops, restricted areas, or locations that require students to climb or disturb classes.
- The current session lifetime is 24 hours. Change the interval in the `team_login` SQL function if your event needs a longer window.
- The route generator randomizes routes per team. With a limited number of campus checkpoints, two teams can occasionally receive the same order by chance; each team still receives different physical codes.

## Current scope

This repository implements the Treasure Hunt module only. It does not add extra programmes to the Computer Literacy Day event.
