Find meetings through the user's PRIMARY Google Calendar (Google Calendar list_events):
  - startTime = {{UPDATED_AFTER}} converted to the calendar's local time ({{TIMEZONE}}) and written with
    NO offset and NO trailing Z (for example 2026-12-15T14:00:00). endTime = now, same format.
    Use orderBy=startTime, pageSize=50, and follow nextPageToken until done.
  - Skip: all-day events, events with no other attendees, and events where the attendee marked
    "self": true has responseStatus "declined".
  - Keep an event only if it has an attachment titled "Notes by Gemini". Its fileUrl contains the
    Google Doc id (the part after /document/d/).
NOT FINISHED YET (do not file; print one HOLD_FROM line instead):
  - An event whose end time has not passed.
  - An event that ended less than 30 minutes ago and has no "Notes by Gemini" attachment yet
    (Gemini publishes its notes a few minutes AFTER the call).
  - An event whose Gemini doc was modified less than 5 minutes ago (use Drive get_file_metadata).
  - An event whose Gemini doc cannot be read yet (permission error): it is often shared a little later.
  The HOLD_FROM time is the event's START converted to UTC as YYYY-MM-DDTHH:MM:SSZ.
A recurring event can list SEVERAL "Notes by Gemini" attachments (one per past occurrence). Pick
the doc for THIS occurrence: with Drive get_file_metadata choose the one whose createdTime is between
the event's start minus 15 minutes and its end plus 3 hours. If none or several match, skip it and
print "WARN could not match a Gemini doc for event <id>".
For each kept meeting its SOURCE ID is the Google Doc id.
