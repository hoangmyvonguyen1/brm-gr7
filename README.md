# BRM GR7 — Simulated Feed Experiment

Website prototype for a 2×2 experiment:

| Group | Information Gap | Message Appeal |
|---|---|---|
| G1 | Low | Hedonic |
| G2 | High | Hedonic |
| G3 | Low | Utilitarian |
| G4 | High | Utilitarian |

## Important status

This branch contains the 2×2 feed experiment, server-side block randomization, a 10-second active-playback gate, the 27-item questionnaire, isolated Preview test data, and an admin dashboard. A successful Vercel build is not by itself proof that the live Supabase flow or every target browser has passed acceptance testing. Run the staging checklist below before recruiting participants. The Production completion screen intentionally remains a simple BRM – GR 7 thank-you screen.

## Supabase setup

1. Open the Supabase project SQL Editor.
2. For a **new database only**, apply the canonical migrations in this exact order:
   - `supabase/migrations/202612160001_randomized_blocks_and_viewing.sql`
   - `supabase/migrations/202612160002_store_survey_answers.sql`
   - `supabase/migrations/202612160003_condition_codes_and_minimum_exposure.sql`
   - `supabase/migrations/202612170001_preview_test_and_admin_dashboard.sql`
   - `supabase/migrations/202612170002_fix_ambiguous_test_assignment.sql`

   Do not rerun migrations against the existing research database just because this README changed. Two older scripts with the same `202612160003` version were archived because they are superseded and must not be applied after the canonical migration.
3. The project URL and publishable key are already configured in `index.html` and `admin.html`; use only the public publishable key in browser code. **Never put a service-role/secret key in frontend code.**
4. `assign_experiment_participant` allocates randomly shuffled blocks of 8 or 12, with equal G1–G4 slots per block. A transaction-scoped advisory lock serializes allocation. An existing Production token returns its original participant assignment and session.
5. `save_experiment_session` stores the session and 27 survey answers, requires the 10-second exposure flag for completed sessions, and refuses to overwrite completed sessions. The current browser payload intentionally matches this schema; it does not send separate playback-duration fields.
6. Preview uses separate assignment/session tables and RPCs. Do not mix Preview and Production records.

## Stimulus files

Upload the approved video files at these exact paths:

- `media/organic/organic-1.mp4` through `media/organic/organic-5.mp4`
- `media/ads/G1.mp4`
- `media/ads/G2.mp4`
- `media/ads/G3.mp4`
- `media/ads/G4.mp4`

The first three organic videos play in the same order for every condition. The five organic slots currently use the same paths for all participants.

The four ad stimulus paths and formats are defined directly in `index.html`. Verify each uploaded ad is playable and has the intended common duration on desktop and mobile before recruitment. Use browser-compatible MP4/H.264 where possible.

## Voluntary Viewing measurement

- The experimental ad preserves audio by default. If browser autoplay with audio is blocked, the participant must tap to start; the 10-second counter starts only after actual playback begins. Change `AD_MUTED` only if the approved protocol explicitly requires muted ads. Organic clips are muted.
- Feed scrolling is locked during the mandatory period.
- Mandatory exposure is 10 seconds of accumulated `video.currentTime` progress while the video is playing and the page is visible.
- Buffering and paused playback are excluded; the video pauses and the session is interrupted when the tab becomes hidden.
- Skip unlocks only after 10 seconds of active playback. The ad does not auto-skip.
- Voluntary Viewing accumulates only the playback-progress portion after the 10-second threshold.
- Seeking and playback-rate changes are blocked/reset; native controls are not exposed.
- A participant who leaves before the 10-second threshold has an incomplete exposure and a null Voluntary Viewing value, not zero.
- After Skip unlocks, tapping Skip, swiping past the ad, or choosing to continue to the questionnaire is recorded as an active skip. If the tab is hidden or the page is closed before the ad ends, the session is marked incomplete; any observed partial time is retained but should not be treated as a valid completed DV.

The player samples actual media-time progress rather than wall-clock time. Browser-based measures are still client-reported and should be validated in a supervised pilot across target devices/browsers.

## Data export

Participants see only the thank-you screen after Production submission; the Admin dashboard is the researcher export surface. Admin supports separate Production/Test tabs and exports `ID, Gap, Appeal, D1–D5` plus the 22 construct items. Older 22-answer records are kept aligned with blank demographic columns. Do not expose a public endpoint that downloads all participant records.

## Acceptance test checklist

Run these tests in a staging project with test IDs before the main experiment:

1. Allocate enough test IDs to complete multiple blocks; verify each block contains equal G1/G2/G3/G4 counts and block size is 8 or 12.
2. Refresh and reopen the same Participant ID; verify group and session ID do not change.
3. Submit two new Participant IDs concurrently; verify distinct slots and no duplicate assignment.
4. Confirm Skip is hidden and impossible before 10 seconds of actual playback.
5. Confirm Skip appears after 10 seconds of active playback, not after 10 seconds of wall-clock time.
6. Pause and buffer the video; verify the mandatory countdown and voluntary timer stop.
7. Hide the browser tab; verify playback pauses and the attempt is marked interrupted.
8. Verify immediate skip gives approximately 0 seconds voluntary viewing; skip after 16 seconds gives approximately 6 seconds; full 40-second playback gives approximately 30 seconds.
9. Exit before 10 seconds; verify the attempt remains incomplete and is not counted among valid completed responses.
10. Complete a valid session, then retry the same Participant ID; verify the completed session is not overwritten.
11. Verify all four ad files have identical duration and the three pre-ad organic clips are identical and in the same order across groups.
12. Export `experiment_sessions` from Supabase and verify each row's assigned group and factor values match the assignment.

## Local preview

Open `index.html` with a local web server after configuring Supabase and adding the media files. A simple static-file server is preferable to opening the file directly because video and browser API behavior can vary with the `file://` origin.
