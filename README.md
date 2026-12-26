# carddrop
A lightweight, native macOS utility for importing, organising and verifying photos and videos from memory cards.

In `CarddropCore`, `ImportPlanner.plan()` lists files ready to copy and sets still being checked.
Run `hashFiles` on the plan’s `filesToHash` in a separate task. Pass each result to the planner
with `record(_:for:)` and call `plan()` again to update the preview.
