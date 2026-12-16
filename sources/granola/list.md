Call Granola search_meetings with updated_after="{{UPDATED_AFTER}}", attended_only=true.
Follow next_cursor until done. Ignore upcoming meetings that have not started.
A meeting that is STILL IN PROGRESS (its end time has not passed, or its summary is
obviously partial) must NOT be filed yet. Instead print one line:
    HOLD_FROM <its meeting_at converted to UTC as YYYY-MM-DDTHH:MM:SSZ>
so the next run looks at it again. Do not create or merge anything for it.
For each meeting, its SOURCE ID is the not_... id.
