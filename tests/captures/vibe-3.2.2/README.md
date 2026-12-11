# Captures - Vibe 3.2.2

Captured live from `vibe` 3.2.0/3.2.2 (`vibe --version` reports `vibe 3.2.2`) in a 100x32 tmux pane, on 2026-12-11.

* `update-prompt.pane` - the pre-TUI update offer at startup, as it appears when the update cache holds a newer version than the installed one. The selection starts on "Update now"; the plain capture carries no styling, so both chips read identically here.
* `update-prompt.ansi` - the same frame with escapes (`tmux capture-pane -p -e`). The selected chip is the one carrying a background SGR (`ESC[48;5;7m`), which is what `update-prompt-continue.ansi` shows moved onto "Continue with current version" after one `Right`.
* `update-prompt-continue.pane` - the same dialog after one `Right`: still identical in plain text, selection now on "Continue with current version".
* `after-continue.pane` - after `Enter` on the safe choice: the dialog is gone and the ordinary composer is up. The installed version was unchanged (`vibe 3.2.2`) because Continue never upgrades.
* `frozen-turn.pane` - a live turn running a long tool call: the busy row `⣠ Running command… (25s Esc/Ctrl+C to interrupt)` with the clock and context counters below it. This is the frame the pane-staleness backbone never flags: it repaints on every poll.
* `update-in-progress.pane` - the dialog's upgrade frame, DERIVED from `update-prompt.pane` rather than captured: the options and help rows are replaced by the centered `Updating mistral-vibe…` label the dialog renders while an upgrade runs (`cli-rust/src/update_prompt/view.rs`). One test uses it to prove that a confirm which took the risky path is reported as a started upgrade, never as a recovery; no live run was allowed to start an upgrade.
* `after-interrupt.pane` - the same pane after one `Escape`: the turn was cancelled, the composer is empty (`>`), and nothing was repolluted into it.

To reproduce the update offer, point `[update_cache] latest_version` in `$VIBE_HOME/cache.toml` at a version above the installed one, drop `dismissed_version`, and start `vibe`; restore the file afterwards, because choosing Continue records the offer as dismissed.
