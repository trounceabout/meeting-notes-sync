Plain English instructions for FINDING meetings. Write them like you would brief a careful assistant.
Placeholders you may use: {{UPDATED_AFTER}} (UTC time of the last successful run), {{TIMEZONE}}, {{USER_FIRST}}.

Cover these points:
  1. Which tool to call, and with what filters, to get meetings changed since {{UPDATED_AFTER}}
     (and how to follow pages of results).
  2. Which meetings to ignore (future ones, ones the user did not attend, ...).
  3. How to recognise a meeting that is STILL IN PROGRESS or whose notes are not finished yet. For
     each, print one line:   HOLD_FROM <its start time in UTC as YYYY-MM-DDTHH:MM:SSZ>
     so the next run looks at it again. Do not file it now.
  4. What the meeting's SOURCE ID is (the stable id the note taker gives each meeting).
