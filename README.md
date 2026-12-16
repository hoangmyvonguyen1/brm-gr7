# BRM GR7 — Simulated Feed Experiment

Website prototype for a 2×2 experiment:

| Group | Information Gap | Message Appeal |
|---|---|---|
| G1 | Low | Hedonic |
| G2 | High | Hedonic |
| G3 | Low | Utilitarian |
| G4 | High | Utilitarian |

## Important status

This branch implements the server-side assignment and playback-based measurement workflow, but it is **not ready for participant recruitment** until the Supabase migrations are applied, the public project settings are configured, and all approved video stimuli are uploaded and tested. The questionnaire items in `index.html` remain draft placeholders and must be replaced with the approved scale.

## Supabase setup

1. Open the Supabase project SQL Editor.
2. Run these migration files in filename order:
   - `supabase/migrations/202612160001_randomized_blocks_and_viewing.sql`
   - `supabase/migrations/202612160002_store_survey_answers.sql`
3. In `index.html`, replace:
   - `REPLACE_WITH_SUPABASE_PROJECT_URL` with the project URL.
   - `REPLACE_WITH_SUPABASE_ANON_OR_PUBLISHABLE_KEY` with the project's anon/publishable key.
4. Only use the public anon/publishable key in the browser. **Never put the service_role/secret key in frontend code.**
5. The database function `assign_experiment_participant` allocates participants using randomly shuffled blocks of 8 or 12, with equal numbers of G1–G4 per block. A transaction-scoped advisory lock serializes allocation. An existing Participant ID always returns its original assignment and session.
6. `save_experiment_session` stores the session and survey answers, rejects completed records with missing/invalid playback metrics, and refuses to overwrite completed sessions. Direct table access is denied to anon/authenticated roles; browser writes go through the database function.

## Stimulus files

Upload the approved video files at these exact paths:

- `media/organic/organic-1.mp4` through `media/organic/organic-5.mp4`
- `media/ads/G1.mp4`
- `media/ads/G2.mp4`
- `media/ads/G3.mp4`
- `media/ads/G4.mp4`

The first three organic videos play in the same order for every condition. The five organic slots currently use the same paths for all participants.

All four experimental ads are configured to be exactly **40 seconds**. The player marks a duration mismatch as a playback error; change `EXPECTED_AD_DURATION_SECONDS` only if the approved stimuli are all another identical duration. Use MP4/H.264 for broad browser compatibility.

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

Each participant can export their own session CSV from the completion screen. For the full study dataset, use Supabase Table Editor to export `experiment_sessions` as CSV. The `session_events` table contains event logs. Do not expose a public endpoint that downloads all participant records.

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
9. Exit before 10 seconds; verify `experiment_status=incomplete`, `ad_end_reason=interrupted`, and `voluntary_viewing_seconds=NULL`.
10. Complete a valid session, then retry the same Participant ID; verify the completed session is not overwritten.
11. Verify all four ad files have identical duration and the three pre-ad organic clips are identical and in the same order across groups.
12. Export `experiment_sessions` from Supabase and verify each row's assigned group and factor values match the assignment.

## Local preview

Open `index.html` with a local web server after configuring Supabase and adding the media files. A simple static-file server is preferable to opening the file directly because video and browser API behavior can vary with the `file://` origin.
